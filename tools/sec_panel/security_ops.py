#!/usr/bin/env python3
"""Safe subprocess bridge to security.sh, log reader, and brute-force guard."""

import collections
import configparser
import datetime
import glob
import gzip
import io
import ipaddress
import json
import os
import re
import shutil
import sqlite3
import subprocess
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

from validators import parse_shell_kv_file

_ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
_SCRIPT_403_RE = re.compile(r"\.(?:php|php5|phps|phtml|sh|py|pl)(?:\?|\s|$)", re.IGNORECASE)


def strip_ansi(text: str) -> str:
    return _ANSI_RE.sub("", text or "").strip()


class SecurityCliError(RuntimeError):
    """Raised when security.sh returns a non-zero exit code."""


class AuthGuard:
    """In-memory rate limiter, IP lockout, and Fail2ban auth log writer."""

    def __init__(self, auth_log_path: str, max_fails: int = 5, window_sec: int = 300, lock_sec: int = 900):
        self.auth_log_path = auth_log_path
        self.max_fails = max_fails
        self.window_sec = window_sec
        self.lock_sec = lock_sec
        self._lock = threading.Lock()
        self._fails: Dict[str, List[float]] = {}
        self._locked_until: Dict[str, float] = {}
        self._probe_hits: Dict[str, List[float]] = {}
        self._last_prune: float = 0.0

    def _prune_locked(self, now: float) -> None:
        if (now - self._last_prune) < 60.0 and max(len(self._fails), len(self._locked_until), len(self._probe_hits)) < 512:
            return
        self._last_prune = now
        self._locked_until = {k: v for k, v in self._locked_until.items() if v > now}
        self._fails = {k: [t for t in v if now - t <= self.window_sec] for k, v in self._fails.items()}
        self._fails = {k: v for k, v in self._fails.items() if v}
        self._probe_hits = {k: [t for t in v if now - t <= 60.0] for k, v in self._probe_hits.items()}
        self._probe_hits = {k: v for k, v in self._probe_hits.items() if v}

    def is_locked(self, ip: str) -> Tuple[bool, int]:
        now = time.time()
        with self._lock:
            self._prune_locked(now)
            until = self._locked_until.get(ip, 0.0)
            if until > now:
                return True, int(until - now)
            if ip in self._locked_until:
                del self._locked_until[ip]
            return False, 0

    def record_auth_failure(self, ip: str, reason: str = "bad_credentials") -> Tuple[bool, int]:
        now = time.time()
        self._write_log("AUTH_FAIL", ip, reason)
        with self._lock:
            self._prune_locked(now)
            hits = [t for t in self._fails.get(ip, []) if now - t <= self.window_sec]
            hits.append(now)
            self._fails[ip] = hits
            count = len(hits)
            if count >= self.max_fails:
                self._locked_until[ip] = now + self.lock_sec
                return True, count
            return False, count

    def record_auth_success(self, ip: str) -> None:
        with self._lock:
            self._fails.pop(ip, None)
            self._locked_until.pop(ip, None)
            self._probe_hits.pop(ip, None)

    def record_probe(self, ip: str, path: str) -> None:
        """Log suspicious non-entry probing while ignoring benign browser defaults."""
        if path in ("/favicon.ico", "/robots.txt", "/apple-touch-icon.png"):
            return
        # Ignore stale browser tab static asset fetches after an entry path reset
        if re.match(r"^/qsec_[^/]+/static/", path):
            return
        now = time.time()
        should_log = False
        with self._lock:
            self._prune_locked(now)
            hits = [t for t in self._probe_hits.get(ip, []) if now - t <= 60]
            hits.append(now)
            self._probe_hits[ip] = hits
            if len(hits) >= 2 or path.startswith(("/admin", "/login", "/wp-login", "/.env", "/qsec_")):
                should_log = True
        if should_log:
            self._write_log("PROBE_FAIL", ip, "invalid_entry")

    def _write_log(self, tag: str, ip: str, reason: str) -> None:
        if not self.auth_log_path:
            return
        safe_ip = re.sub(r"[^0-9A-Fa-f:.]", "", ip or "unknown")
        safe_reason = re.sub(r"[^A-Za-z0-9_.-]", "", reason or "unknown")
        ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        line = f"{ts} [{tag}] ip={safe_ip} reason={safe_reason}\n"
        try:
            parent = os.path.dirname(self.auth_log_path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            fd = os.open(self.auth_log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            try:
                os.write(fd, line.encode("utf-8"))
            finally:
                os.close(fd)
        except OSError:
            pass


class SecurityOps:
    """Thread-safe wrapper around QILNMP security.sh and local log files."""

    def __init__(self, qilnmp_dir: str, panel_conf_path: str):
        self.qilnmp_dir = qilnmp_dir
        self.panel_conf_path = panel_conf_path
        self.script_path = os.path.join(qilnmp_dir, "security.sh")
        self._mutate_lock = threading.Lock()
        self._sec_stats_lock = threading.Lock()
        self._sec_stats_cache: Optional[Tuple[Tuple[Any, ...], float, Dict[str, Any]]] = None
        cache_dir = os.path.dirname(panel_conf_path) or "/etc/qilnmp-security"
        self.ip_lookup = IpLookupService(cache_path=os.path.join(cache_dir, "ip_lookup_cache.json"))

    def _run_cli(self, args: List[str], timeout: int = 60, extra_env: Optional[Dict[str, str]] = None) -> str:
        cmd = ["bash", self.script_path] + args
        env = os.environ.copy()
        env["PATH"] = "/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
        if extra_env:
            env.update(extra_env)
        try:
            proc = subprocess.run(
                cmd,
                cwd=self.qilnmp_dir,
                env=env,
                capture_output=True,
                text=True,
                timeout=timeout,
                shell=False,
            )
        except subprocess.TimeoutExpired as exc:
            raise SecurityCliError(f"命令执行超时 ({timeout}s)") from exc
        except OSError as exc:
            raise SecurityCliError(f"无法执行安全脚本: {exc}") from exc

        combined = strip_ansi((proc.stdout or "") + "\n" + (proc.stderr or ""))
        if proc.returncode != 0:
            raise SecurityCliError(combined or f"命令执行失败 (退出码 {proc.returncode})")
        return strip_ansi(proc.stdout or "")

    def get_status_json(self) -> Dict[str, Any]:
        out = self._run_cli(["--status-json"], timeout=30)
        try:
            payload = json.loads(out)
        except json.JSONDecodeError as exc:
            raise SecurityCliError(f"状态 JSON 解析失败: {exc}") from exc
        if isinstance(payload, dict):
            try:
                payload["resources"] = self.get_server_resources()
            except Exception:
                payload["resources"] = {"supported": False}
            waf_log_p = str((payload.get("waf") or {}).get("log_path") or "").strip()
            waf_paths = [waf_log_p + ".1", waf_log_p] if waf_log_p else None
            try:
                payload["security_stats"] = self.get_security_stats(waf_log_paths=waf_paths)
            except Exception:
                payload["security_stats"] = {"stub_status": {"available": False}}
        return payload

    def get_server_resources(
        self,
        proc_root: str = "/proc",
        disk_path: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Read lightweight host memory, load, disk, and Nginx/Fail2ban RSS on demand."""
        res: Dict[str, Any] = {
            "supported": False,
            "collected_at": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            "cpu_cores": os.cpu_count() or 1,
            "load": {"l1": 0.0, "l5": 0.0, "l15": 0.0},
            "uptime_sec": 0,
            "memory": {
                "total_bytes": 0,
                "used_bytes": 0,
                "avail_bytes": 0,
                "used_pct": 0.0,
                "swap_total_bytes": 0,
                "swap_used_bytes": 0,
            },
            "disk": {
                "path": "",
                "total_bytes": 0,
                "used_bytes": 0,
                "avail_bytes": 0,
                "used_pct": 0.0,
            },
            "processes": {
                "nginx": {"count": 0, "rss_bytes": 0},
                "php_fpm": {"count": 0, "rss_bytes": 0},
                "mysql": {"count": 0, "rss_bytes": 0},
                "fail2ban": {"count": 0, "rss_bytes": 0},
            },
        }

        meminfo_path = os.path.join(proc_root, "meminfo")
        if os.path.isfile(meminfo_path):
            mem_kv: Dict[str, int] = {}
            try:
                with open(meminfo_path, "r", encoding="utf-8", errors="replace") as fp:
                    for line in fp:
                        m = re.match(r"^([A-Za-z0-9_()]+):\s+(\d+)\s+kB", line)
                        if m:
                            mem_kv[m.group(1)] = int(m.group(2))
            except OSError:
                mem_kv = {}

            total_kb = mem_kv.get("MemTotal", 0)
            if total_kb > 0:
                res["supported"] = True
                if "MemAvailable" in mem_kv:
                    avail_kb = mem_kv["MemAvailable"]
                else:
                    avail_kb = mem_kv.get("MemFree", 0) + mem_kv.get("Buffers", 0) + mem_kv.get("Cached", 0)
                avail_kb = min(avail_kb, total_kb)
                used_kb = max(0, total_kb - avail_kb)
                swap_total_kb = mem_kv.get("SwapTotal", 0)
                swap_free_kb = min(mem_kv.get("SwapFree", 0), swap_total_kb)
                res["memory"] = {
                    "total_bytes": total_kb * 1024,
                    "used_bytes": used_kb * 1024,
                    "avail_bytes": avail_kb * 1024,
                    "used_pct": round(used_kb * 100.0 / total_kb, 1),
                    "swap_total_bytes": swap_total_kb * 1024,
                    "swap_used_bytes": max(0, swap_total_kb - swap_free_kb) * 1024,
                }

        loadavg_path = os.path.join(proc_root, "loadavg")
        if os.path.isfile(loadavg_path):
            try:
                with open(loadavg_path, "r", encoding="utf-8", errors="replace") as fp:
                    parts = fp.read().strip().split()
                if len(parts) >= 3:
                    res["load"] = {
                        "l1": round(float(parts[0]), 2),
                        "l5": round(float(parts[1]), 2),
                        "l15": round(float(parts[2]), 2),
                    }
                    res["supported"] = True
            except (OSError, ValueError):
                pass

        uptime_path = os.path.join(proc_root, "uptime")
        if os.path.isfile(uptime_path):
            try:
                with open(uptime_path, "r", encoding="utf-8", errors="replace") as fp:
                    parts = fp.read().strip().split()
                if parts:
                    res["uptime_sec"] = max(0, int(float(parts[0])))
            except (OSError, ValueError):
                pass

        if hasattr(os, "statvfs"):
            wdir = self._wwwlogs_dir()
            candidates = [disk_path] if disk_path else [wdir, "/data", "/"]
            chosen_path = ""
            st = None
            for cand in candidates:
                if not cand:
                    continue
                try:
                    if os.path.exists(cand):
                        st = os.statvfs(cand)
                        chosen_path = cand
                        break
                except OSError:
                    continue
            if st is not None:
                frsize = st.f_frsize or st.f_bsize or 4096
                total_b = st.f_blocks * frsize
                avail_b = st.f_bavail * frsize
                used_b = max(0, (st.f_blocks - st.f_bfree) * frsize)
                denom = used_b + avail_b
                res["disk"] = {
                    "path": chosen_path,
                    "total_bytes": total_b,
                    "used_bytes": used_b,
                    "avail_bytes": avail_b,
                    "used_pct": round(used_b * 100.0 / denom, 1) if denom > 0 else 0.0,
                }
                res["supported"] = True

        if os.path.isdir(proc_root):
            proc_stats = {
                "nginx": {"count": 0, "rss_bytes": 0},
                "php_fpm": {"count": 0, "rss_bytes": 0},
                "mysql": {"count": 0, "rss_bytes": 0},
                "fail2ban": {"count": 0, "rss_bytes": 0},
            }
            try:
                pids = [d for d in os.listdir(proc_root) if d.isdigit()]
            except OSError:
                pids = []
            for pid in pids:
                pdir = os.path.join(proc_root, pid)
                comm_path = os.path.join(pdir, "comm")
                try:
                    with open(comm_path, "r", encoding="utf-8", errors="replace") as fp:
                        comm = fp.read(64).strip()
                except OSError:
                    continue

                proc_kind = ""
                if comm == "nginx":
                    proc_kind = "nginx"
                elif comm.startswith("php-fpm"):
                    proc_kind = "php_fpm"
                elif comm in ("mysqld", "mariadbd"):
                    proc_kind = "mysql"
                elif comm == "fail2ban-server":
                    proc_kind = "fail2ban"
                elif comm.startswith("python"):
                    try:
                        with open(os.path.join(pdir, "cmdline"), "rb") as fp:
                            cmd_raw = fp.read(512)
                        if b"fail2ban-server" in cmd_raw:
                            proc_kind = "fail2ban"
                    except OSError:
                        pass

                if not proc_kind:
                    continue

                rss_bytes = 0
                try:
                    with open(os.path.join(pdir, "status"), "r", encoding="utf-8", errors="replace") as fp:
                        for line in fp:
                            if line.startswith("VmRSS:"):
                                m_rss = re.search(r"(\d+)\s+kB", line)
                                if m_rss:
                                    rss_bytes = int(m_rss.group(1)) * 1024
                                break
                except OSError:
                    pass

                proc_stats[proc_kind]["count"] += 1
                proc_stats[proc_kind]["rss_bytes"] += rss_bytes

            res["processes"] = proc_stats

        return res

    def toggle_cc(self, action: str) -> str:
        flag = "--cc-enable" if action == "enable" else "--cc-disable"
        timeout = 180 if action == "enable" else 60
        with self._mutate_lock:
            return self._run_cli([flag], timeout=timeout)

    def update_cc_settings(self, settings: Dict[str, Any]) -> str:
        args = ["--cc-set"]
        mapping = [
            ("rate", "--cc-rate"),
            ("burst", "--cc-burst"),
            ("conn", "--cc-conn"),
            ("findtime", "--cc-findtime"),
            ("maxretry", "--cc-maxretry"),
            ("bantime", "--cc-bantime"),
            ("logpath", "--cc-logpath"),
            ("ignoreip", "--cc-ignoreip"),
            ("sensitive_paths", "--cc-sensitive-paths"),
            ("sensitive_rate", "--cc-sensitive-rate"),
            ("sensitive_burst", "--cc-sensitive-burst"),
        ]
        for key, flag in mapping:
            if key in settings:
                args.extend([flag, str(settings[key])])
        env = {}
        if "ban_mode" in settings:
            env["QILNMP_SECURITY_BAN_MODE"] = str(settings["ban_mode"])
        with self._mutate_lock:
            return self._run_cli(args, timeout=180, extra_env=env or None)

    def ban_ip(self, ip: str) -> str:
        with self._mutate_lock:
            return self._run_cli(["--ban-ip", ip], timeout=30)

    def unban_ip(self, ip: str) -> str:
        with self._mutate_lock:
            return self._run_cli(["--unban-ip", ip], timeout=30)

    def whitelist(self, action: str, target: str) -> str:
        flag = "--whitelist-add" if action == "add" else "--whitelist-del"
        with self._mutate_lock:
            return self._run_cli([flag, target], timeout=60)

    def ban_cidr(self, cidr: str, note: str = "") -> str:
        args = ["--cidr-ban", cidr]
        if note:
            args.extend(["--cidr-note", note])
        with self._mutate_lock:
            return self._run_cli(args, timeout=60)

    def unban_cidr(self, cidr: str) -> str:
        with self._mutate_lock:
            return self._run_cli(["--cidr-unban", cidr], timeout=60)

    def sync_cidr_bans(self) -> str:
        with self._mutate_lock:
            return self._run_cli(["--cidr-sync"], timeout=60)

    def set_stealth_mode(self, enabled: bool) -> str:
        action = "on" if enabled else "off"
        with self._mutate_lock:
            return self._run_cli(["--stealth", action], timeout=60)

    def set_sshd_f2b(self, enabled: bool) -> str:
        action = "on" if enabled else "off"
        with self._mutate_lock:
            return self._run_cli(["--sshd-f2b", action], timeout=90)

    def build_config_export_tar_bytes(self, sec_root: Optional[str] = None) -> bytes:
        """Build an in-memory .tar.gz archive of security rules excluding panel secrets/sessions."""
        root_dir = sec_root or os.path.dirname(self.panel_conf_path) or "/etc/qilnmp-security"
        if not os.path.isdir(root_dir):
            raise SecurityCliError(f"未找到安全配置目录: {root_dir}")
        exclude_prefixes = ("panel.", "panel_", "backups", "waf_backups", "tamper_backups", "ip_lookup_cache")
        buf = io.BytesIO()
        count = 0
        with tarfile.open(fileobj=buf, mode="w:gz") as tar:
            for cur, dirs, files in os.walk(root_dir):
                rel_cur = os.path.relpath(cur, root_dir)
                dirs[:] = sorted(d for d in dirs if not d.startswith(exclude_prefixes))
                for fn in sorted(files):
                    if fn.startswith(exclude_prefixes):
                        continue
                    full = os.path.join(cur, fn)
                    if not os.path.isfile(full):
                        continue
                    arc = fn if rel_cur == "." else os.path.join(rel_cur, fn)
                    tar.add(full, arcname=arc)
                    count += 1
        if count == 0:
            raise SecurityCliError("当前尚未保存任何可导出的安全规则配置")
        return buf.getvalue()

    def set_tamper_dirs(self, dirs_csv: str) -> str:
        with self._mutate_lock:
            return self._run_cli(["--tamper-dirs", dirs_csv], timeout=60)

    def tamper_action(self, domain: str, action: str, minutes: int = 15) -> str:
        with self._mutate_lock:
            if action == "lock":
                return self._run_cli(["--tamper-lock", domain], timeout=60)
            if action == "unlock":
                return self._run_cli(["--tamper-unlock", domain, str(minutes)], timeout=60)
            if action == "disable":
                return self._run_cli(["--tamper-disable", domain], timeout=60)
            raise SecurityCliError(f"未知防篡改操作: {action}")

    def set_realip(self, scope: str, provider: str, header: str = "", ips: str = "") -> str:
        args = ["--realip-global", provider] if scope == "global" else ["--realip-site", scope, provider]
        if header:
            args.extend(["--realip-header", header])
        if ips:
            args.extend(["--realip-ips", ips])
        with self._mutate_lock:
            return self._run_cli(args, timeout=60)

    def save_custom_rule(self, rule: Dict[str, Any]) -> str:
        args = [
            "--rule-save",
            "--rule-id", rule["id"],
            "--rule-name", rule["name"],
            "--rule-enabled", rule["enabled"],
            "--rule-logpath", rule["logpath"],
            "--rule-paths", rule["paths"],
            "--rule-method", rule["method"],
            "--rule-status", rule["status"],
            "--rule-findtime", str(rule["findtime"]),
            "--rule-maxretry", str(rule["maxretry"]),
            "--rule-bantime", str(rule["bantime"]),
            "--rule-ignore-bots", rule["ignore_bots"],
            "--rule-ban-mode", rule["ban_mode"],
            "--rule-referer-mode", str(rule.get("referer_mode") or "any"),
            "--rule-referer", str(rule.get("referer_patterns") or ""),
            "--rule-ua", str(rule.get("ua_patterns") or ""),
            "--rule-exclude-paths", str(rule.get("exclude_paths") or ""),
        ]
        with self._mutate_lock:
            return self._run_cli(args, timeout=180)

    def toggle_custom_rule(self, rule_id: str, enabled: bool) -> str:
        flag = "--rule-enable" if enabled else "--rule-disable"
        with self._mutate_lock:
            return self._run_cli([flag, rule_id], timeout=120)

    def delete_custom_rule(self, rule_id: str) -> str:
        with self._mutate_lock:
            return self._run_cli(["--rule-delete", rule_id], timeout=60)

    def toggle_waf(self, action: str) -> str:
        flag = "--waf-enable" if action == "enable" else "--waf-disable"
        with self._mutate_lock:
            return self._run_cli([flag], timeout=120)

    def run_audit(self) -> Dict[str, Any]:
        out = self._run_cli(["--audit-json"], timeout=45)
        try:
            return json.loads(out)
        except json.JSONDecodeError as exc:
            raise SecurityCliError(f"基线体检 JSON 解析失败: {exc}") from exc

    def run_webshell_scan(self, scope: str = "all", days: int = 7) -> Dict[str, Any]:
        out = self._run_cli(["--scan-webshell-json", scope, "--scan-days", str(days)], timeout=90)
        try:
            return json.loads(out)
        except json.JSONDecodeError as exc:
            raise SecurityCliError(f"Webshell 快扫 JSON 解析失败: {exc}") from exc

    def set_cdn_only(self, domain: str, enabled: bool) -> str:
        action = "on" if enabled else "off"
        with self._mutate_lock:
            return self._run_cli(["--cdn-only", domain, action], timeout=90)

    def get_f2b_jail_detail(self, raw_jail: str, f2b_root: Optional[str] = None) -> Dict[str, Any]:
        """Inspect full Fail2ban jail configuration, live stats, and filter failregex/ignoreregex."""
        jail_name = (raw_jail or "").strip()
        if not re.match(r"^[A-Za-z0-9_.-]{1,64}$", jail_name):
            raise SecurityCliError(f"非法的 Fail2ban 规则名: {raw_jail}")

        root = f2b_root or "/etc/fail2ban"
        cp = configparser.ConfigParser(interpolation=None, strict=False)
        conf_order: List[str] = []
        base_conf = os.path.join(root, "jail.conf")
        if os.path.isfile(base_conf):
            conf_order.append(base_conf)
        jail_d = os.path.join(root, "jail.d")
        if os.path.isdir(jail_d):
            conf_order.extend(sorted(glob.glob(os.path.join(jail_d, "*.conf"))))
            conf_order.extend(sorted(glob.glob(os.path.join(jail_d, "*.local"))))
        local_conf = os.path.join(root, "jail.local")
        if os.path.isfile(local_conf):
            conf_order.append(local_conf)

        jail_snippets: List[str] = []
        source_files: List[str] = []
        for cf in conf_order:
            sub_cp = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                with open(cf, "r", encoding="utf-8", errors="replace") as fp:
                    sub_cp.read_file(fp, source=cf)
                with open(cf, "r", encoding="utf-8", errors="replace") as fp:
                    cp.read_file(fp, source=cf)
            except (configparser.Error, OSError):
                continue
            if sub_cp.has_section(jail_name):
                source_files.append(cf)
                snippet = _extract_ini_section_text(cf, jail_name)
                if snippet:
                    jail_snippets.append(f"# 文件: {cf}\n{snippet}")

        sect = cp[jail_name] if cp.has_section(jail_name) else cp.defaults()
        raw_filter = (sect.get("filter", jail_name) or jail_name).strip()
        if "%(" in raw_filter:
            raw_filter = jail_name
        filter_base = raw_filter.split("[", 1)[0].strip() or jail_name

        # Read filter failregex / ignoreregex from filter.d/*.conf & *.local
        filter_files: List[str] = []
        filter_snippets: List[str] = []
        f_cp = configparser.ConfigParser(interpolation=None, strict=False)
        filter_dir = os.path.join(root, "filter.d")
        for ext in (".conf", ".local"):
            ff = os.path.join(filter_dir, f"{filter_base}{ext}")
            if os.path.isfile(ff):
                filter_files.append(ff)
                try:
                    with open(ff, "r", encoding="utf-8", errors="replace") as fp:
                        ftext_full = fp.read()
                    f_cp.read_string(ftext_full, source=ff)
                    ftext = ftext_full.strip()
                    if ftext:
                        filter_snippets.append(f"# 文件: {ff}\n{ftext}")
                except (configparser.Error, OSError):
                    pass

        failregex_val = ""
        ignoreregex_val = ""
        if f_cp.has_section("Definition"):
            failregex_val = (f_cp["Definition"].get("failregex", "") or "").strip()
            ignoreregex_val = (f_cp["Definition"].get("ignoreregex", "") or "").strip()

        live_stats: Dict[str, Any] = {
            "active": False,
            "currently_failed": None,
            "total_failed": None,
            "currently_banned": None,
            "total_banned": None,
            "file_list": [],
            "banned_ips": [],
        }
        if f2b_root is None:
            cli = "/usr/local/bin/fail2ban-client" if os.path.isfile("/usr/local/bin/fail2ban-client") else "fail2ban-client"
            try:
                proc = subprocess.run([cli, "status", jail_name], capture_output=True, text=True, timeout=4, shell=False)
                if proc.returncode == 0:
                    live_stats["active"] = True
                    txt = proc.stdout or ""
                    for key, pat in (
                        ("currently_failed", r"Currently failed:\s*(\d+)"),
                        ("total_failed", r"Total failed:\s*(\d+)"),
                        ("currently_banned", r"Currently banned:\s*(\d+)"),
                        ("total_banned", r"Total banned:\s*(\d+)"),
                    ):
                        m_num = re.search(pat, txt)
                        if m_num:
                            live_stats[key] = int(m_num.group(1))
                    m_fl = re.search(r"File list:\s*(.+)", txt)
                    if m_fl:
                        live_stats["file_list"] = [x.strip() for x in m_fl.group(1).split() if x.strip()]
                    m_bl = re.search(r"Banned IP list:\s*(.+)", txt)
                    if m_bl:
                        live_stats["banned_ips"] = [x.strip() for x in m_bl.group(1).split() if x.strip()]
            except (OSError, subprocess.SubprocessError):
                pass

        return {
            "jail": jail_name,
            "source_files": source_files,
            "filter": raw_filter,
            "filter_files": filter_files,
            "enabled_cfg": (sect.get("enabled", "") or "").strip(),
            "port": (sect.get("port", "") or "").strip(),
            "logpath": " ".join(re.split(r"[\r\n]+", sect.get("logpath", "") or "")).strip(),
            "findtime": (sect.get("findtime", "") or "").strip(),
            "maxretry": (sect.get("maxretry", "") or "").strip(),
            "bantime": (sect.get("bantime", "") or "").strip(),
            "banaction": (sect.get("banaction", "") or "").strip(),
            "action": (sect.get("action", "") or "").strip(),
            "failregex": failregex_val,
            "ignoreregex": ignoreregex_val,
            "jail_raw": "\n\n".join(jail_snippets),
            "filter_raw": "\n\n".join(filter_snippets),
            "live": live_stats,
        }

    def update_waf_settings(self, settings: Dict[str, Any]) -> str:
        args = [
            "--waf-set",
            "--waf-mode", str(settings["mode"]),
            "--waf-probes", str(settings["probes"]),
            "--waf-scanners", str(settings["scanners"]),
            "--waf-injection", str(settings["injection"]),
            "--waf-headers", str(settings["headers"]),
            "--waf-empty-ua", str(settings["block_empty_ua"]),
            "--waf-xmlrpc", str(settings["xmlrpc"]),
            "--waf-wp-enum", str(settings["wp_enum"]),
            "--waf-custom-uas", str(settings["custom_uas"]),
            "--waf-custom-referers", str(settings["custom_referers"]),
            "--waf-exclude-paths", str(settings["exclude_paths"]),
            "--waf-exempt-sites", str(settings["exempt_sites"]),
            "--waf-f2b", str(settings["f2b_enabled"]),
            "--waf-findtime", str(settings["findtime"]),
            "--waf-maxretry", str(settings["maxretry"]),
            "--waf-bantime", str(settings["bantime"]),
            "--waf-ban-mode", str(settings["ban_mode"]),
        ]
        with self._mutate_lock:
            return self._run_cli(args, timeout=120)

    def schedule_delayed_cli(self, args: List[str], delay_sec: float = 0.8) -> None:
        """Run a panel lifecycle command slightly after HTTP response flushes."""
        delay = max(0.2, float(delay_sec))
        systemd_run = shutil.which("systemd-run")
        if systemd_run and os.path.isdir("/run/systemd/system"):
            unit_name = f"qilnmp-sec-panel-op-{int(time.time() * 1000)}-{os.getpid()}"
            cmd = [
                systemd_run,
                "--quiet",
                "--no-block",
                f"--unit={unit_name}",
                "--setenv=PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin",
                "/bin/bash",
                "-c",
                'sleep "$1"; cd "$2" || exit 1; shift 2; exec "$@"',
                "_",
                f"{delay:.2f}",
                self.qilnmp_dir,
                "bash",
                self.script_path,
            ] + list(args)
            try:
                proc = subprocess.run(
                    cmd,
                    cwd=self.qilnmp_dir,
                    capture_output=True,
                    text=True,
                    timeout=10,
                    shell=False,
                )
                if proc.returncode == 0:
                    return
            except Exception:
                pass

        def _worker() -> None:
            try:
                with self._mutate_lock:
                    self._run_cli(args, timeout=60)
            except Exception:
                pass

        t = threading.Timer(delay, _worker)
        t.daemon = False
        t.start()

    def update_panel_conf_fields(self, updates: Dict[str, str]) -> Dict[str, str]:
        """Atomically update fields inside panel.conf with mode 600."""
        with self._mutate_lock:
            conf = parse_shell_kv_file(self.panel_conf_path)
            conf.update(updates)
            ordered_keys = [
                "PANEL_INSTALLED",
                "PANEL_ENABLED",
                "PANEL_BIND",
                "PANEL_PORT",
                "PANEL_ENTRY_PATH",
                "PANEL_USER",
                "PANEL_PASS_HASH",
                "PANEL_CERT",
                "PANEL_KEY",
                "PANEL_AUTH_LOG",
                "PANEL_SESSION_TTL",
                "PANEL_QILNMP_DIR",
            ]
            lines = ["# Managed by QILNMP security.sh. Do not share credentials."]
            for k in ordered_keys:
                if k in conf:
                    lines.append(f"{k}='{conf[k]}'")
            for k, v in conf.items():
                if k not in ordered_keys:
                    lines.append(f"{k}='{v}'")
            tmp_path = f"{self.panel_conf_path}.tmp.{os.getpid()}"
            fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as fp:
                    fp.write("\n".join(lines) + "\n")
                os.replace(tmp_path, self.panel_conf_path)
            except Exception:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
                raise
            return conf

    def _wwwlogs_dir(self) -> str:
        opts = parse_shell_kv_file(os.path.join(self.qilnmp_dir, "options.conf"))
        return opts.get("wwwlogs_dir") or "/data/wwwlogs"

    def read_logs(self, log_type: str, query: str = "", limit: int = 100) -> Dict[str, Any]:
        limit = max(1, min(limit, 300))
        q_lower = (query or "").strip().lower()
        panel_conf = parse_shell_kv_file(self.panel_conf_path)
        auth_log = panel_conf.get("PANEL_AUTH_LOG") or "/var/log/qilnmp_panel_auth.log"

        lines: List[str] = []
        source_desc = ""

        if log_type == "ban":
            source_desc = "/var/log/fail2ban.log"
            lines = _tail_matching_lines([source_desc], lambda ln: ("Ban" in ln or "Unban" in ln), q_lower, limit)
        elif log_type == "audit":
            source_desc = "/var/log/qilnmp_security.log"
            lines = _tail_matching_lines([source_desc], lambda _ln: True, q_lower, limit)
        elif log_type == "403":
            wdir = self._wwwlogs_dir()
            source_desc = os.path.join(wdir, "*nginx.log")
            paths = sorted(glob.glob(source_desc))
            lines = _tail_matching_lines(
                paths,
                lambda ln: (" 403 " in ln and bool(_SCRIPT_403_RE.search(ln))),
                q_lower,
                limit,
                prefix_filename=True,
            )
        elif log_type == "panel_auth":
            source_desc = auth_log
            lines = _tail_matching_lines([source_desc], lambda _ln: True, q_lower, limit)
        elif log_type == "waf":
            wdir = self._wwwlogs_dir()
            source_desc = os.path.join(wdir, "qilnmp_waf.log")
            lines = _tail_matching_lines([source_desc], lambda _ln: True, q_lower, limit)
        else:
            raise SecurityCliError(f"不支持的日志类型: {log_type}")

        return {
            "type": log_type,
            "source": source_desc,
            "count": len(lines),
            "lines": lines,
        }

    def get_ip_ban_detail(
        self,
        raw_ip: str,
        hint_jails: Optional[List[str]] = None,
        f2b_log_paths: Optional[List[str]] = None,
        jail_dirs: Optional[List[str]] = None,
        f2b_db_path: Optional[str] = None,
        wwwlogs_dir: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Inspect Fail2ban DB/history, jail rule config, and Nginx/auth request evidence for an IP."""
        norm_ip = str(ipaddress.ip_address(raw_ip.strip()))
        ip_rx = re.compile(rf"(?<![0-9A-Fa-f:.]){re.escape(norm_ip)}(?![0-9A-Fa-f:.])")

        involved_jails: List[str] = []
        for hj in (hint_jails or []):
            clean_j = re.sub(r"[^A-Za-z0-9_.-]", "", (hj or "").strip())
            if clean_j and clean_j not in involved_jails:
                involved_jails.append(clean_j)

        # 1. Fail2ban SQLite DB (authoritative for old & restored bans, stores timeofban, bantime, failures & matches)
        resolved_db = f2b_db_path if f2b_db_path is not None else _resolve_fail2ban_dbfile()
        db_info = _query_fail2ban_db_ip(resolved_db, norm_ip) if resolved_db else {}
        db_records: List[Dict[str, Any]] = db_info.get("records") or []
        db_matches: List[Dict[str, str]] = db_info.get("db_matches") or []
        for j in (db_info.get("jails") or []):
            if j not in involved_jails:
                involved_jails.append(j)
        latest_ban_time = db_info.get("latest_ban_time") or ""
        expire_time = db_info.get("latest_expire_time") or ""

        # 2. Fail2ban logs (active + rotated + .gz) & audit log
        f2b_files = _discover_fail2ban_logs(f2b_log_paths)
        f2b_events: List[Dict[str, str]] = []
        log_ban_time = ""

        f2b_iso_rx = re.compile(
            r"^(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})(?:[.,]\d+)?\s+\S+\s+\[\d+\]:\s+\w+\s+\[([^\]]+)\]\s+(Found|Ban|Unban|Restore Ban)\s+([^\s]+)"
        )
        f2b_sys_rx = re.compile(
            r"^([A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+.*?fail2ban\S*\s+\w+\s+\[([^\]]+)\]\s+(Found|Ban|Unban|Restore Ban)\s+([^\s]+)"
        )
        for fp_path in f2b_files:
            cap_bytes = 6291456 if fp_path == "/var/log/fail2ban.log" else 3145728
            for ln in _read_log_lines_auto(fp_path, max_bytes=cap_bytes):
                if not ip_rx.search(ln):
                    continue
                s_ln = ln.strip()
                m = f2b_iso_rx.match(s_ln) or f2b_sys_rx.match(s_ln)
                if m and _norm_ip(m.group(4)) == norm_ip:
                    ts, jail, act = m.group(1).replace("T", " "), m.group(2), m.group(3)
                    f2b_events.append({"time": ts, "jail": jail, "action": act, "raw": s_ln})
                    if jail not in involved_jails:
                        involved_jails.append(jail)
                    if act in ("Ban", "Restore Ban"):
                        log_ban_time = ts

        if not latest_ban_time and log_ban_time:
            latest_ban_time = log_ban_time

        # Live fail2ban-client fallback if DB/logs had gaps (e.g. dbfile = None or logrotate purged old files)
        if f2b_log_paths is None and f2b_db_path is None and (not latest_ban_time or not involved_jails):
            cli_jails, cli_times, cli_latest = _query_fail2ban_cli_ban_info(norm_ip, involved_jails)
            for cj in cli_jails:
                if cj not in involved_jails:
                    involved_jails.append(cj)
            if not latest_ban_time and cli_latest:
                latest_ban_time = cli_latest
            for cj, cinfo in cli_times.items():
                if not any(r.get("jail") == cj for r in db_records):
                    db_records.append(cinfo)
                if not expire_time and cinfo.get("expire_time"):
                    expire_time = cinfo["expire_time"]

        panel_conf = parse_shell_kv_file(self.panel_conf_path)
        auth_log = panel_conf.get("PANEL_AUTH_LOG") or "/var/log/qilnmp_panel_auth.log"
        audit_events: List[str] = []
        for ln in _read_tail_lines("/var/log/qilnmp_security.log", max_bytes=524288):
            if ip_rx.search(ln):
                audit_events.append(ln.strip())
                m_ts = re.match(r"^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]\s*手动封禁 IP:", ln.strip())
                if m_ts and (not latest_ban_time or m_ts.group(1) > latest_ban_time):
                    latest_ban_time = m_ts.group(1)

        # 3. Read jail rule settings & logpaths
        jail_meta = _load_fail2ban_jail_meta(
            jail_dirs=jail_dirs or ["/etc/fail2ban/jail.local", "/etc/fail2ban/jail.d"],
            target_jails=involved_jails,
        )

        # 4. Collect candidate log files from involved jails + wwwlogs + rotated .1 + panel auth log
        wdir = wwwlogs_dir if wwwlogs_dir is not None else self._wwwlogs_dir()
        candidate_patterns: List[str] = []
        for jinfo in jail_meta.values():
            lp = jinfo.get("logpath") or ""
            for tok in re.split(r"[\s,]+", lp):
                if tok.strip():
                    candidate_patterns.append(tok.strip())
        if wdir:
            candidate_patterns.append(os.path.join(wdir, "qilnmp_waf.log"))
            candidate_patterns.append(os.path.join(wdir, "*nginx.log"))
            candidate_patterns.append(os.path.join(wdir, "*.log"))
            candidate_patterns.append(os.path.join(wdir, "*.log.1"))
        candidate_patterns.append(auth_log)

        base_files: List[str] = []
        seen_files = set()
        for pat in candidate_patterns:
            matched_paths = sorted(glob.glob(pat)) if any(ch in pat for ch in "*?[") else [pat]
            for p in matched_paths:
                real = os.path.realpath(p)
                if real not in seen_files and os.path.isfile(real):
                    seen_files.add(real)
                    base_files.append(real)
                if len(base_files) >= 35:
                    break

        candidate_files = list(base_files)
        for bf in base_files:
            if len(candidate_files) >= 55:
                break
            rot1 = bf + ".1"
            if os.path.isfile(rot1):
                real_r1 = os.path.realpath(rot1)
                if real_r1 not in seen_files:
                    seen_files.add(real_r1)
                    candidate_files.append(real_r1)

        # 5. Parse evidence from DB snapshot matches & log files (deduplicated)
        nginx_rx = re.compile(
            r'^(\S+)\s+\S+\s+(?:\S+\s+)?\[([^\]]+)\]\s+"([A-Z]+)\s+([^"\s]+)(?:\s+[^"]*)?"\s+(\d{3})\s*(.*)'
        )
        error_rx = re.compile(
            r'^(\d{4}/\d{2}/\d{2}\s+\d{2}:\d{2}:\d{2})\s+\[\w+\]\s+.*?client:\s*([^\s,]+)(?:.*?request:\s*"([A-Z]+)\s+([^"\s]+))?'
        )
        matched_requests: List[Dict[str, str]] = []
        seen_req_keys = set()
        path_counter: collections.Counter = collections.Counter()
        status_counter: collections.Counter = collections.Counter()
        waf_rule_counter: collections.Counter = collections.Counter()
        panel_auth_hits: List[str] = []

        def ingest_line(raw_line: str, src_label: str, bucket: List[Dict[str, str]]) -> bool:
            s_ln = raw_line.strip()
            if not s_ln:
                return False
            m_ngx = nginx_rx.match(s_ln)
            if m_ngx and _norm_ip(m_ngx.group(1)) == norm_ip:
                tail = m_ngx.group(6) or ""
                m_waf_rule = re.search(r'waf_rule="([^"]+)"', tail)
                m_waf_ua = re.search(r'ua="([^"]*)"', tail)
                m_std_ua = re.match(r'^\S+\s+"[^"]*"\s+"([^"]*)"', tail)
                ua_str = (m_waf_ua.group(1) if m_waf_ua else (m_std_ua.group(1) if m_std_ua else ""))[:120]
                req_time, method, uri, status_code = (
                    m_ngx.group(2),
                    m_ngx.group(3),
                    m_ngx.group(4)[:180],
                    m_ngx.group(5),
                )
                sig = (req_time, method, uri, status_code)
                if sig in seen_req_keys:
                    return False
                seen_req_keys.add(sig)
                if m_waf_rule:
                    waf_rule_counter[m_waf_rule.group(1)] += 1
                bucket.append({
                    "source": f"{src_label} ({m_waf_rule.group(1)})" if m_waf_rule else src_label,
                    "time": req_time,
                    "method": method,
                    "path": uri,
                    "status": status_code,
                    "ua": ua_str,
                })
                path_counter[f"{method} {uri.split('?', 1)[0]}"] += 1
                status_counter[status_code] += 1
                return True
            m_err = error_rx.match(s_ln)
            if m_err and _norm_ip(m_err.group(2)) == norm_ip:
                req_time = m_err.group(1)
                method = m_err.group(3) or "ERR"
                uri = (m_err.group(4) or s_ln)[:180]
                sig = (req_time, method, uri, "ERR")
                if sig in seen_req_keys:
                    return False
                seen_req_keys.add(sig)
                bucket.append({
                    "source": src_label,
                    "time": req_time,
                    "method": method,
                    "path": uri,
                    "status": "ERR",
                    "ua": "",
                })
                if m_err.group(3) and m_err.group(4):
                    path_counter[f"{m_err.group(3)} {m_err.group(4).split('?', 1)[0]}"] += 1
                return True
            sig = ("-", "-", s_ln[:180], "-")
            if sig in seen_req_keys:
                return False
            seen_req_keys.add(sig)
            bucket.append({
                "source": src_label,
                "time": "-",
                "method": "-",
                "path": s_ln[:220],
                "status": "-",
                "ua": "",
            })
            return True

        log_requests: List[Dict[str, str]] = []
        real_auth_log = os.path.realpath(auth_log) if auth_log else ""
        for log_file in candidate_files:
            base = os.path.basename(log_file)
            is_auth_log = bool(real_auth_log and os.path.realpath(log_file) == real_auth_log)
            max_b = 2097152 if log_file.endswith(".1") else 4194304
            for ln in _read_tail_lines(log_file, max_bytes=max_b):
                if is_auth_log:
                    if ip_rx.search(ln):
                        panel_auth_hits.append(ln.strip())
                    continue
                if not ln.startswith(norm_ip + " ") and not ip_rx.search(ln):
                    continue
                ingest_line(ln, base, log_requests)

        db_requests: List[Dict[str, str]] = []
        db_recovered_count = 0
        for dm in db_matches:
            if ingest_line(dm.get("raw") or "", f"Fail2ban快照 ({dm.get('jail') or 'db'})", db_requests):
                db_recovered_count += 1

        recent_requests = (db_requests[-30:][::-1]) + (log_requests[-60:][::-1])
        recent_f2b = f2b_events[-25:]
        recent_f2b.reverse()

        # 6. Build clear human-readable summary reasons
        db_by_jail = {rec.get("jail"): rec for rec in db_records if rec.get("jail")}
        reasons: List[str] = []
        for j in involved_jails:
            meta = jail_meta.get(j) or {}
            dbrec = db_by_jail.get(j) or {}
            ft, mr = meta.get("findtime"), meta.get("maxretry")
            bt = dbrec.get("bantime") if dbrec.get("bantime") not in (None, "") else meta.get("bantime")
            bt_label = "永久" if str(bt) == "-1" else (f"{bt} 秒" if bt not in (None, "") else "默认时长")
            extras: List[str] = []
            if dbrec.get("ban_time"):
                extras.append(f"封禁于 {dbrec['ban_time']}")
            if dbrec.get("failures"):
                extras.append(f"累计失败/命中 {dbrec['failures']} 次")
            if dbrec.get("expire_time"):
                extras.append(f"预计解封 {dbrec['expire_time']}")
            extra_str = f"（{'，'.join(extras)}）" if extras else ""
            if ft and mr:
                reasons.append(f"命中规则 [{j}]：在 {ft} 秒内累计触发 {mr} 次异常，封禁 {bt_label}{extra_str}")
            else:
                reasons.append(f"命中 Fail2ban 规则 [{j}] 自动拉黑（封禁 {bt_label}）{extra_str}")

        if db_recovered_count > 0:
            reasons.append(f"已从 Fail2ban 数据库历史快照中恢复当时触发封禁的 {db_recovered_count} 条原始日志")
        if status_counter.get("429", 0) > 0:
            reasons.append(f"触发 Nginx 访问限速：在记录中存在 {status_counter['429']} 次 HTTP 429 超频拦截")
        if waf_rule_counter:
            waf_labels = {
                "probe": "敏感文件探针",
                "scanner": "扫描器UA",
                "method": "危险HTTP方法",
                "injection": "URL/参数注入特征",
                "empty_ua": "空User-Agent",
                "custom_ua": "自定义拦截UA",
                "referer": "自定义拦截Referer",
                "xmlrpc": "WordPress xmlrpc.php",
                "wp_enum": "WordPress 用户枚举探测",
            }
            w_str = "、".join(f"{waf_labels.get(k, k)}({v}次)" for k, v in waf_rule_counter.most_common())
            reasons.append(f"触发轻量 WAF 规则拦截：{w_str}")
        if status_counter.get("403", 0) > 0:
            reasons.append(f"触发 403 禁访拦截（共 {status_counter['403']} 次，可能访问了隔离木马目录或受限路径）")
        if panel_auth_hits:
            reasons.append(f"触发 Web 安全面板认证/入口探测防护（共 {len(panel_auth_hits)} 条异常日志）")
        if path_counter:
            top_str = "、".join(f"{p} ({c}次)" for p, c in path_counter.most_common(4))
            reasons.append(f"高频触发路径：{top_str}")
        if audit_events and not f2b_events and not db_records:
            reasons.append("管理员在安全面板或命令行手动加入黑名单")
        if not recent_requests and not panel_auth_hits and not audit_events:
            reasons.append("当前 Nginx 日志及 Fail2ban 数据库快照中均未保留该历史封禁的原始请求流水（可能站点日志已被轮转清理，或该规则未开启 matches 保存）")

        return {
            "ip": norm_ip,
            "ban_time": latest_ban_time,
            "expire_time": expire_time,
            "jails": involved_jails,
            "jail_rules": jail_meta,
            "db_records": db_records,
            "summary_reasons": reasons,
            "top_paths": [{"path": p, "count": c} for p, c in path_counter.most_common(8)],
            "status_counts": dict(status_counter),
            "f2b_events": recent_f2b,
            "recent_requests": recent_requests,
            "panel_auth_hits": panel_auth_hits[-20:][::-1],
            "audit_events": audit_events[-10:][::-1],
        }

    def get_traffic_hotspots(
        self,
        log_path: str = "",
        lines_limit: int = 2000,
        wwwlogs_dir: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Analyze tail lines of an Nginx access log on demand to surface Top IPs, URIs, UAs, and statuses."""
        wdir = os.path.realpath(wwwlogs_dir or self._wwwlogs_dir() or "/data/wwwlogs")
        req_path = (log_path or "").strip()

        if req_path:
            if not req_path.endswith(".log") or ".." in req_path:
                raise SecurityCliError("仅允许分析站点的 .log 访问日志")
            real_log = os.path.realpath(req_path)
            if not (real_log.startswith(wdir + os.sep) or real_log.startswith(os.path.realpath("/data/wwwlogs") + os.sep)):
                raise SecurityCliError("日志路径超出网站日志目录允许范围")
            if not os.path.isfile(real_log):
                raise SecurityCliError(f"日志文件不存在: {req_path}")
        else:
            candidates = sorted(
                glob.glob(os.path.join(wdir, "*nginx.log")) or glob.glob(os.path.join(wdir, "*.log")),
                key=lambda p: os.path.getmtime(p) if os.path.isfile(p) else 0,
                reverse=True,
            )
            candidates = [p for p in candidates if os.path.basename(p) != "qilnmp_waf.log"]
            if not candidates:
                raise SecurityCliError("未检测到可分析的 Nginx 站点日志文件")
            real_log = os.path.realpath(candidates[0])

        tail = _read_tail_lines(real_log, max_bytes=2097152)[-lines_limit:]
        comb_rx = re.compile(
            r'^(\S+)\s+\S+\s+\S+\s+\[([^\]]+)\]\s+"([A-Z]+)\s+([^"\s]+)(?:\s+[^"]*)?"\s+(\d{3})\s+(\d+|-)\s+"[^"]*"\s+"([^"]*)"'
        )
        basic_rx = re.compile(
            r'^(\S+)\s+\S+\s+(?:\S+\s+)?\[([^\]]+)\]\s+"([A-Z]+)\s+([^"\s]+)(?:\s+[^"]*)?"\s+(\d{3})\s*(\d+|-)?'
        )

        status_buckets = {"2xx": 0, "3xx": 0, "403": 0, "404": 0, "429": 0, "4xx_other": 0, "5xx": 0}
        ip_counts: collections.Counter = collections.Counter()
        ip_bytes: collections.Counter = collections.Counter()
        ip_errors: collections.Counter = collections.Counter()
        ip_statuses: Dict[str, collections.Counter] = collections.defaultdict(collections.Counter)
        uri_counts: collections.Counter = collections.Counter()
        ua_counts: collections.Counter = collections.Counter()

        parsed = 0
        first_time = ""
        last_time = ""

        for raw_line in tail:
            s_ln = raw_line.strip()
            if not s_ln:
                continue
            m = comb_rx.match(s_ln)
            ua = ""
            if m:
                ip_raw, ts_str, _method, raw_uri, code, size_str, ua = m.groups()
            else:
                m2 = basic_rx.match(s_ln)
                if not m2:
                    continue
                ip_raw, ts_str, _method, raw_uri, code, size_str = m2.groups()

            parsed += 1
            if not first_time:
                first_time = ts_str
            last_time = ts_str

            ip_norm = _norm_ip(ip_raw)
            bytes_sent = int(size_str) if (size_str and size_str.isdigit()) else 0
            ip_counts[ip_norm] += 1
            ip_bytes[ip_norm] += bytes_sent
            ip_statuses[ip_norm][code] += 1

            code_i = int(code)
            if 200 <= code_i < 300:
                status_buckets["2xx"] += 1
            elif 300 <= code_i < 400:
                status_buckets["3xx"] += 1
            elif code == "403":
                status_buckets["403"] += 1
                ip_errors[ip_norm] += 1
            elif code == "404":
                status_buckets["404"] += 1
                ip_errors[ip_norm] += 1
            elif code == "429":
                status_buckets["429"] += 1
                ip_errors[ip_norm] += 1
            elif 400 <= code_i < 500:
                status_buckets["4xx_other"] += 1
                ip_errors[ip_norm] += 1
            elif 500 <= code_i < 600:
                status_buckets["5xx"] += 1
                ip_errors[ip_norm] += 1

            base_uri = (raw_uri.split("?", 1)[0] or "/")[:140]
            uri_counts[base_uri] += 1
            ua_clean = (ua or "(空 UA)").strip()[:120] or "(空 UA)"
            ua_counts[ua_clean] += 1

        top_ips = []
        for ip_addr, cnt in ip_counts.most_common(10):
            top_code = ip_statuses[ip_addr].most_common(1)[0][0] if ip_statuses[ip_addr] else "-"
            top_ips.append({
                "ip": ip_addr,
                "count": cnt,
                "bytes": ip_bytes[ip_addr],
                "error_count": ip_errors[ip_addr],
                "top_status": top_code,
            })

        dynamic_rx = re.compile(r"(?:\.php|/wp-login|/xmlrpc|/wp-json|/api/|/search|/admin)", re.I)
        top_uris = [
            {"uri": uri, "count": cnt, "dynamic": bool(dynamic_rx.search(uri))}
            for uri, cnt in uri_counts.most_common(10)
        ]

        return {
            "log_path": real_log,
            "scanned_lines": len(tail),
            "parsed_requests": parsed,
            "first_time": first_time,
            "last_time": last_time,
            "status_buckets": status_buckets,
            "top_ips": top_ips,
            "top_uris": top_uris,
            "top_uas": [{"ua": ua_s, "count": cnt} for ua_s, cnt in ua_counts.most_common(8)],
        }

    def get_security_stats(
        self,
        waf_log_paths: Optional[List[str]] = None,
        f2b_log_paths: Optional[List[str]] = None,
        stub_status_url: str = "http://127.0.0.1/nginx_status",
        now_dt: Optional[datetime.datetime] = None,
    ) -> Dict[str, Any]:
        """Collect lightweight attack counts, 24h WAF/Fail2ban trend, and Nginx stub_status counters."""
        stub: Dict[str, Any] = {
            "available": False,
            "active": 0,
            "requests": 0,
            "reading": 0,
            "writing": 0,
            "waiting": 0,
        }
        if stub_status_url:
            try:
                req = urllib.request.Request(stub_status_url, headers={"User-Agent": "QILNMP-Panel/1.0"})
                with urllib.request.urlopen(req, timeout=0.5) as resp:
                    if resp.status == 200:
                        body = resp.read(2048).decode("utf-8", errors="replace")
                        m_act = re.search(r"Active connections:\s*(\d+)", body)
                        m_req = re.search(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s*$", body, re.M)
                        m_rw = re.search(r"Reading:\s*(\d+)\s+Writing:\s*(\d+)\s+Waiting:\s*(\d+)", body)
                        if m_act and m_req:
                            stub = {
                                "available": True,
                                "active": int(m_act.group(1)),
                                "requests": int(m_req.group(3)),
                                "reading": int(m_rw.group(1)) if m_rw else 0,
                                "writing": int(m_rw.group(2)) if m_rw else 0,
                                "waiting": int(m_rw.group(3)) if m_rw else 0,
                            }
            except Exception:
                # 兼容 Nginx 444 断连 (RemoteDisconnected/HTTPException) 或本地 stub_status 未开启
                pass

        now = now_dt or datetime.datetime.now()
        cur_hour = now.replace(minute=0, second=0, microsecond=0)
        slot_keys = [(cur_hour - datetime.timedelta(hours=23 - idx)).strftime("%Y-%m-%d %H") for idx in range(24)]
        slot_index = {k: i for i, k in enumerate(slot_keys)}
        labels = [k[-2:] + ":00" for k in slot_keys]

        waf_series = [0] * 24
        f2b_series = [0] * 24
        today_str = now.strftime("%Y-%m-%d")
        yest_str = (now - datetime.timedelta(days=1)).strftime("%Y-%m-%d")

        today_waf_blocks = 0
        today_waf_observes = 0
        yest_waf_blocks = 0
        today_f2b_bans = 0
        yest_f2b_bans = 0

        if waf_log_paths is None:
            wdir = self._wwwlogs_dir() or "/data/wwwlogs"
            waf_files = [os.path.join(wdir, "qilnmp_waf.log.1"), os.path.join(wdir, "qilnmp_waf.log")]
        else:
            waf_files = list(waf_log_paths)

        if f2b_log_paths is None:
            f2b_files = _discover_plain_fail2ban_logs()
        else:
            f2b_files = list(f2b_log_paths)

        log_sig: List[Tuple[str, int, int]] = []
        for fp_p in waf_files + f2b_files:
            if fp_p and os.path.isfile(fp_p):
                try:
                    st_f = os.stat(fp_p)
                    log_sig.append((fp_p, int(st_f.st_size), int(getattr(st_f, "st_mtime_ns", int(st_f.st_mtime)))))
                except OSError:
                    pass

        cache_key = (tuple(waf_files), tuple(f2b_files), cur_hour.strftime("%Y-%m-%d %H"), tuple(log_sig))
        mono_now = time.monotonic()
        with self._sec_stats_lock:
            cached = self._sec_stats_cache
            if cached and cached[0] == cache_key and (mono_now - cached[1]) < 3.0 and now_dt is None:
                res_copy = dict(cached[2])
                res_copy["stub_status"] = stub
                return res_copy

        months = {
            "Jan": "01", "Feb": "02", "Mar": "03", "Apr": "04",
            "May": "05", "Jun": "06", "Jul": "07", "Aug": "08",
            "Sep": "09", "Oct": "10", "Nov": "11", "Dec": "12",
        }
        waf_ts_rx = re.compile(r"\[(\d{2})/([A-Za-z]{3})/(\d{4}):(\d{2}):\d{2}:\d{2}")
        for wf in waf_files:
            if not wf or not os.path.isfile(wf):
                continue
            for ln in _read_tail_lines(wf, max_bytes=2097152):
                m_t = waf_ts_rx.search(ln)
                if not m_t:
                    continue
                dd, mon_s, yyyy, hh = m_t.groups()
                mm = months.get(mon_s)
                if not mm:
                    continue
                day_key = f"{yyyy}-{mm}-{dd}"
                hr_key = f"{day_key} {hh}"
                is_observe = 'waf_mode="observe"' in ln
                if hr_key in slot_index:
                    waf_series[slot_index[hr_key]] += 1
                if day_key == today_str:
                    if is_observe:
                        today_waf_observes += 1
                    else:
                        today_waf_blocks += 1
                elif day_key == yest_str and not is_observe:
                    yest_waf_blocks += 1

        for ff in f2b_files:
            if not ff or not os.path.isfile(ff):
                continue
            for day_key, hh in _scan_fail2ban_bans_since(ff, yest_str):
                hr_key = f"{day_key} {hh}"
                if hr_key in slot_index:
                    f2b_series[slot_index[hr_key]] += 1
                if day_key == today_str:
                    today_f2b_bans += 1
                elif day_key == yest_str:
                    yest_f2b_bans += 1

        result_payload = {
            "stub_status": stub,
            "today_waf_blocks": today_waf_blocks,
            "today_waf_observes": today_waf_observes,
            "today_f2b_bans": today_f2b_bans,
            "today_total": today_waf_blocks + today_f2b_bans,
            "yesterday_total": yest_waf_blocks + yest_f2b_bans,
            "trend_24h": {
                "labels": labels,
                "waf_hits": waf_series,
                "f2b_bans": f2b_series,
                "total_waf_24h": sum(waf_series),
                "total_f2b_24h": sum(f2b_series),
            },
        }
        if now_dt is None:
            with self._sec_stats_lock:
                self._sec_stats_cache = (cache_key, time.monotonic(), result_payload)
        return result_payload


def _norm_ip(raw_ip: str) -> str:
    s = (raw_ip or "").strip()
    try:
        return str(ipaddress.ip_address(s))
    except ValueError:
        return s


def _resolve_fail2ban_dbfile(conf_paths: Optional[List[str]] = None) -> str:
    cp = configparser.ConfigParser(interpolation=None, strict=False)
    for cfg in (conf_paths or ["/etc/fail2ban/fail2ban.conf", "/etc/fail2ban/fail2ban.local"]):
        if os.path.isfile(cfg):
            try:
                cp.read(cfg, encoding="utf-8")
            except (configparser.Error, OSError):
                pass
    if cp.has_section("Definition"):
        db = cp["Definition"].get("dbfile", "").strip()
        if db.lower() == "none":
            return ""
        if db:
            return db
    return "/var/lib/fail2ban/fail2ban.sqlite3"


def _query_fail2ban_db_ip(db_path: str, norm_ip: str) -> Dict[str, Any]:
    """Read Fail2ban SQLite DB for original timeofban, bantime, failures, and stored matches."""
    if not db_path or not os.path.isfile(db_path):
        return {}
    records: List[Dict[str, Any]] = []
    db_matches: List[Dict[str, str]] = []
    jails: List[str] = []
    latest_ts = -1.0
    latest_ban_time = ""
    latest_expire_time = ""

    conn = None
    try:
        try:
            conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
        except sqlite3.Error:
            conn = sqlite3.connect(db_path, timeout=1.0)
        cur = conn.cursor()
        tables = {r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        tbl = "bips" if "bips" in tables else ("bans" if "bans" in tables else "")
        if not tbl:
            return {}
        cols = [r[1] for r in cur.execute(f"PRAGMA table_info({tbl})").fetchall()]
        has_bantime = "bantime" in cols
        has_data = "data" in cols
        sel_cols = ["jail", "ip", "timeofban"]
        if has_bantime:
            sel_cols.append("bantime")
        if has_data:
            sel_cols.append("data")

        rows = cur.execute(
            f"SELECT {', '.join(sel_cols)} FROM {tbl} WHERE ip = ? ORDER BY timeofban ASC",
            (norm_ip,),
        ).fetchall()
        if not rows and ":" in norm_ip:
            # Fallback scan if an IPv6 address was stored in non-canonical text form
            rows = cur.execute(f"SELECT {', '.join(sel_cols)} FROM {tbl} ORDER BY timeofban ASC").fetchall()
        for row in rows:
            jail_val = str(row[0] or "").strip()
            row_ip = _norm_ip(str(row[1] or ""))
            if row_ip != norm_ip:
                continue
            ts_raw = row[2]
            bt_val = row[3] if has_bantime else None
            data_raw = row[4] if (has_bantime and has_data) else (row[3] if (not has_bantime and has_data) else None)

            ban_str = ""
            expire_str = ""
            ts_float = 0.0
            if ts_raw is not None:
                try:
                    ts_float = float(ts_raw)
                    ban_str = datetime.datetime.fromtimestamp(ts_float).strftime("%Y-%m-%d %H:%M:%S")
                except (TypeError, ValueError, OSError):
                    ts_float = 0.0
            if bt_val is not None:
                try:
                    bt_int = int(bt_val)
                    if bt_int == -1:
                        expire_str = "永久封禁"
                    elif bt_int > 0 and ts_float > 0:
                        expire_str = datetime.datetime.fromtimestamp(ts_float + bt_int).strftime("%Y-%m-%d %H:%M:%S")
                except (TypeError, ValueError, OSError):
                    pass

            failures = None
            matches: List[str] = []
            if data_raw:
                try:
                    parsed = json.loads(data_raw) if isinstance(data_raw, (str, bytes)) else {}
                    if isinstance(parsed, dict):
                        if parsed.get("failures") is not None:
                            failures = parsed.get("failures")
                        raw_matches = parsed.get("matches") or []
                        if isinstance(raw_matches, list):
                            for item in raw_matches:
                                if isinstance(item, str) and item.strip():
                                    matches.append(item.strip())
                                    db_matches.append({"jail": jail_val, "raw": item.strip()})
                except (json.JSONDecodeError, TypeError):
                    pass

            if jail_val and jail_val not in jails:
                jails.append(jail_val)
            records.append({
                "jail": jail_val,
                "ban_time": ban_str,
                "bantime": bt_val,
                "expire_time": expire_str,
                "failures": failures,
                "matches_count": len(matches),
            })
            if ts_float >= latest_ts and ban_str:
                latest_ts = ts_float
                latest_ban_time = ban_str
                latest_expire_time = expire_str
    except sqlite3.Error:
        return {}
    finally:
        if conn is not None:
            try:
                conn.close()
            except sqlite3.Error:
                pass

    return {
        "jails": jails,
        "records": records,
        "db_matches": db_matches,
        "latest_ban_time": latest_ban_time,
        "latest_expire_time": latest_expire_time,
    }


def _query_fail2ban_cli_ban_info(norm_ip: str, candidate_jails: List[str]) -> Tuple[List[str], Dict[str, Dict[str, Any]], str]:
    """Query live fail2ban-client banip --with-time as fallback when DB/logs have no timestamp."""
    cli = "/usr/local/bin/fail2ban-client" if os.path.isfile("/usr/local/bin/fail2ban-client") else "fail2ban-client"
    found_jails: List[str] = []
    per_jail: Dict[str, Dict[str, Any]] = {}
    latest_time = ""

    jails_to_check = list(candidate_jails)
    if not jails_to_check:
        try:
            proc = subprocess.run([cli, "status"], capture_output=True, text=True, timeout=3, shell=False)
            if proc.returncode == 0:
                m_jl = re.search(r"Jail list:\s*(.+)", proc.stdout or "")
                if m_jl:
                    jails_to_check = [x.strip() for x in re.split(r"[,\s]+", m_jl.group(1)) if x.strip()]
        except (OSError, subprocess.SubprocessError):
            return [], {}, ""

    line_rx = re.compile(r"^([^\s]+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})(?:\s+\+\s+(-?\d+)\s+=\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}))?")
    for j in jails_to_check[:15]:
        try:
            proc = subprocess.run([cli, "get", j, "banip", "--with-time"], capture_output=True, text=True, timeout=3, shell=False)
            if proc.returncode != 0:
                continue
            for ln in (proc.stdout or "").splitlines():
                m = line_rx.match(ln.strip())
                if not m or _norm_ip(m.group(1)) != norm_ip:
                    continue
                ban_str = m.group(2)
                bt_str = m.group(3)
                exp_str = "永久封禁" if bt_str == "-1" else (m.group(4) or "")
                if j not in found_jails:
                    found_jails.append(j)
                per_jail[j] = {
                    "jail": j,
                    "ban_time": ban_str,
                    "bantime": int(bt_str) if bt_str else None,
                    "expire_time": exp_str,
                    "failures": None,
                    "matches_count": 0,
                }
                if ban_str > latest_time:
                    latest_time = ban_str
        except (OSError, subprocess.SubprocessError, ValueError):
            continue

    return found_jails, per_jail, latest_time


def _discover_fail2ban_logs(f2b_log_paths: Optional[List[str]] = None) -> List[str]:
    if f2b_log_paths is not None:
        return [p for p in f2b_log_paths if p and os.path.isfile(p)]
    base = "/var/log/fail2ban.log"
    found = [p for p in glob.glob(base + "*") if os.path.isfile(p)]
    def sort_key(p: str) -> Tuple[int, float, str]:
        if p == base:
            return (2, 0.0, p)
        try:
            return (1, os.path.getmtime(p), p)
        except OSError:
            return (0, 0.0, p)
    ordered = sorted(found, key=sort_key)
    archives = [p for p in ordered if p != base][-7:]
    if os.path.isfile(base):
        archives.append(base)
    return archives


def _read_log_lines_auto(path: str, max_bytes: int = 3145728) -> List[str]:
    if not path or not os.path.isfile(path):
        return []
    if path.endswith(".gz"):
        try:
            # Stream compressed chunks and keep only the newest trailing ~max_bytes lines
            tail_chunks: collections.deque = collections.deque()
            total_len = 0
            with gzip.open(path, "rb") as fp:
                while True:
                    chunk = fp.read(65536)
                    if not chunk:
                        break
                    tail_chunks.append(chunk)
                    total_len += len(chunk)
                    while total_len - len(tail_chunks[0]) > max_bytes:
                        total_len -= len(tail_chunks[0])
                        tail_chunks.popleft()
            raw = b"".join(tail_chunks)
            if len(raw) > max_bytes:
                raw = raw[-max_bytes:]
                nl_pos = raw.find(b"\n")
                if nl_pos != -1:
                    raw = raw[nl_pos + 1:]
            return raw.decode("utf-8", errors="replace").splitlines()
        except OSError:
            return []
    return _read_tail_lines(path, max_bytes=max_bytes)


_F2B_DAY_LINE_RE = re.compile(rb"^(\d{4}-\d{2}-\d{2})\b")
_F2B_BAN_BYTES_RE = re.compile(rb"^(\d{4}-\d{2}-\d{2})\s+(\d{2}):\d{2}:\d{2}.*?NOTICE\s+\[[^\]]+\]\s+Ban\s+\S+")


def _discover_plain_fail2ban_logs(base_path: str = "/var/log/fail2ban.log") -> List[str]:
    """Return most recent plain rotated Fail2ban log (supporting .1 and dateext) + active log."""
    rotated: List[Tuple[float, str]] = []
    for candidate in glob.glob(base_path + "*"):
        if candidate == base_path or candidate.endswith((".gz", ".xz", ".bz2", ".zst")):
            continue
        if os.path.isfile(candidate):
            try:
                rotated.append((os.path.getmtime(candidate), candidate))
            except OSError:
                pass
    rotated.sort(key=lambda item: item[0], reverse=True)
    paths: List[str] = []
    if rotated:
        paths.append(rotated[0][1])
    if os.path.isfile(base_path):
        paths.append(base_path)
    return paths


def _scan_fail2ban_bans_since(
    path: str,
    min_day: str,
    max_scan_bytes: int = 67108864,
    max_seconds: float = 1.5,
) -> List[Tuple[str, str]]:
    """Binary-seek near min_day and stream-match Ban lines with strict memory & time bounds."""
    if not path or not os.path.isfile(path) or not min_day:
        return []
    min_day_b = min_day.encode("ascii", errors="ignore")
    results: List[Tuple[str, str]] = []
    started = time.monotonic()

    try:
        with open(path, "rb") as fp:
            fp.seek(0, os.SEEK_END)
            file_sz = fp.tell()
            if file_sz <= 0:
                return []

            start_offset = 0
            if file_sz > 2097152:
                lo, hi = 0, file_sz
                for _ in range(22):
                    if hi - lo <= 65536:
                        break
                    mid = (lo + hi) // 2
                    fp.seek(mid, os.SEEK_SET)
                    if mid > 0:
                        fp.readline()
                    found_day = None
                    for _step in range(32):
                        raw = fp.readline()
                        if not raw:
                            break
                        m_d = _F2B_DAY_LINE_RE.match(raw)
                        if m_d:
                            found_day = m_d.group(1)
                            break
                    if found_day is None:
                        hi = mid
                    elif found_day < min_day_b:
                        lo = fp.tell()
                    else:
                        hi = mid
                start_offset = max(0, lo - 65536)

            if file_sz - start_offset > max_scan_bytes:
                start_offset = max(0, file_sz - max_scan_bytes)

            fp.seek(start_offset, os.SEEK_SET)
            if start_offset > 0:
                fp.readline()

            for idx, raw_ln in enumerate(fp):
                if (idx & 4095) == 4095 and (time.monotonic() - started) > max_seconds:
                    break
                if b" Ban " not in raw_ln:
                    continue
                m_f = _F2B_BAN_BYTES_RE.match(raw_ln)
                if m_f:
                    results.append((m_f.group(1).decode("ascii"), m_f.group(2).decode("ascii")))
    except OSError:
        return results
    return results


def _read_tail_lines(path: str, max_bytes: int = 1048576) -> List[str]:
    if not path or not os.path.isfile(path):
        return []
    try:
        with open(path, "rb") as fp:
            fp.seek(0, os.SEEK_END)
            sz = fp.tell()
            offset = max(0, sz - max_bytes)
            fp.seek(offset, os.SEEK_SET)
            raw = fp.read()
    except OSError:
        return []
    lines = raw.decode("utf-8", errors="replace").splitlines()
    if offset > 0 and lines:
        lines = lines[1:]
    return lines


def _load_fail2ban_jail_meta(jail_dirs: List[str], target_jails: List[str]) -> Dict[str, Dict[str, str]]:
    """Read findtime/maxretry/bantime/logpath for involved Fail2ban jails."""
    meta: Dict[str, Dict[str, str]] = {}
    conf_files: List[str] = []
    for item in jail_dirs:
        if os.path.isfile(item):
            conf_files.append(item)
        elif os.path.isdir(item):
            conf_files.extend(sorted(glob.glob(os.path.join(item, "*.conf"))))
            conf_files.extend(sorted(glob.glob(os.path.join(item, "*.local"))))

    cp = configparser.ConfigParser(interpolation=None, strict=False)
    for cf in conf_files:
        try:
            cp.read(cf, encoding="utf-8")
        except (configparser.Error, OSError):
            continue

    wanted = set(target_jails) if target_jails else set(cp.sections())
    for sec in wanted:
        if sec not in cp:
            continue
        sect = cp[sec]
        meta[sec] = {
            "findtime": sect.get("findtime", ""),
            "maxretry": sect.get("maxretry", ""),
            "bantime": sect.get("bantime", ""),
            "filter": sect.get("filter", sec),
            "logpath": sect.get("logpath", ""),
        }
    return meta


def _extract_ini_section_text(path: str, section_name: str) -> str:
    """Extract raw lines belonging to [section_name] from an INI file."""
    if not path or not os.path.isfile(path):
        return ""
    try:
        lines = open(path, "r", encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return ""
    target_hdr = f"[{section_name}]"
    collecting = False
    out: List[str] = []
    for ln in lines:
        s = ln.strip()
        if s.startswith("[") and s.endswith("]"):
            if s == target_hdr:
                collecting = True
                out.append(ln)
                continue
            elif collecting:
                break
        elif collecting:
            out.append(ln)
    while out and not out[-1].strip():
        out.pop()
    return "\n".join(out)


class IpLookupService:
    """On-demand public IP geolocation lookup with 24h cache and multi-provider fallback."""

    def __init__(self, cache_path: str, ttl_sec: int = 86400, max_entries: int = 1500):
        self.cache_path = cache_path
        self.ttl_sec = ttl_sec
        self.max_entries = max_entries
        self._lock = threading.Lock()
        self._cache: Dict[str, Dict[str, Any]] = self._load_cache()

    def _load_cache(self) -> Dict[str, Dict[str, Any]]:
        if not self.cache_path or not os.path.isfile(self.cache_path):
            return {}
        try:
            with open(self.cache_path, "r", encoding="utf-8") as fp:
                raw = json.load(fp)
            if isinstance(raw, dict):
                now = time.time()
                return {
                    k: v for k, v in raw.items()
                    if isinstance(v, dict) and (now - float(v.get("ts", 0))) < self.ttl_sec
                }
        except (OSError, ValueError, TypeError):
            pass
        return {}

    def _save_cache_locked(self) -> None:
        if not self.cache_path:
            return
        try:
            parent = os.path.dirname(self.cache_path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            if len(self._cache) > self.max_entries:
                ordered = sorted(self._cache.items(), key=lambda kv: float(kv[1].get("ts", 0)), reverse=True)
                self._cache = dict(ordered[: self.max_entries])
            tmp_path = f"{self.cache_path}.tmp.{os.getpid()}"
            fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as fp:
                    json.dump(self._cache, fp, ensure_ascii=False)
                os.replace(tmp_path, self.cache_path)
            except Exception:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
        except OSError:
            pass

    def lookup(self, raw_ip: str) -> Dict[str, Any]:
        addr = ipaddress.ip_address(raw_ip.strip())
        norm_ip = str(addr)
        if not addr.is_global:
            return {
                "ip": norm_ip,
                "summary": "内网 / 保留地址",
                "provider": "local",
                "cached": False,
            }

        now = time.time()
        with self._lock:
            hit = self._cache.get(norm_ip)
            if hit and (now - float(hit.get("ts", 0))) < self.ttl_sec:
                return {
                    "ip": norm_ip,
                    "summary": str(hit.get("summary") or ""),
                    "provider": str(hit.get("provider") or "cache"),
                    "cached": True,
                }

        res = self._query_providers(norm_ip)
        with self._lock:
            self._cache[norm_ip] = {
                "summary": res["summary"],
                "provider": res["provider"],
                "ts": time.time(),
            }
            self._save_cache_locked()
        return {
            "ip": norm_ip,
            "summary": res["summary"],
            "provider": res["provider"],
            "cached": False,
        }

    def _query_providers(self, ip_str: str) -> Dict[str, str]:
        last_err = ""
        for fn in (self._fetch_ip_api, self._fetch_ipwho_is):
            try:
                return fn(ip_str)
            except Exception as exc:
                last_err = str(exc)
        raise SecurityCliError(f"公共 IP 查询失败（可能超时或已达免费频率上限）: {last_err}")

    def _http_get_json(self, url: str, timeout: float = 3.5) -> Dict[str, Any]:
        req = urllib.request.Request(url, headers={"User-Agent": "QILNMP-Security-Panel/1.0"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if resp.status != 200:
                raise RuntimeError(f"HTTP {resp.status}")
            raw = resp.read(32768)
        data = json.loads(raw.decode("utf-8", errors="replace"))
        if not isinstance(data, dict):
            raise RuntimeError("Invalid JSON payload")
        return data

    def _fetch_ip_api(self, ip_str: str) -> Dict[str, str]:
        quoted = urllib.parse.quote(ip_str, safe=":")
        url = (
            f"http://ip-api.com/json/{quoted}"
            "?lang=zh-CN&fields=status,message,country,regionName,city,isp,org,as"
        )
        data = self._http_get_json(url)
        if data.get("status") != "success":
            raise RuntimeError(str(data.get("message") or "ip-api failed"))
        summary = _format_geo_summary(
            country=str(data.get("country") or ""),
            region=str(data.get("regionName") or ""),
            city=str(data.get("city") or ""),
            isp=str(data.get("isp") or ""),
            org=str(data.get("org") or ""),
            asn=str(data.get("as") or ""),
        )
        return {"summary": summary, "provider": "ip-api.com"}

    def _fetch_ipwho_is(self, ip_str: str) -> Dict[str, str]:
        quoted = urllib.parse.quote(ip_str, safe=":")
        url = f"https://ipwho.is/{quoted}"
        data = self._http_get_json(url)
        if data.get("success") is not True:
            raise RuntimeError(str(data.get("message") or "ipwho.is failed"))
        conn = data.get("connection") if isinstance(data.get("connection"), dict) else {}
        asn_num = conn.get("asn")
        asn_str = f"AS{asn_num}" if asn_num else ""
        summary = _format_geo_summary(
            country=str(data.get("country") or ""),
            region=str(data.get("region") or ""),
            city=str(data.get("city") or ""),
            isp=str(conn.get("isp") or ""),
            org=str(conn.get("org") or ""),
            asn=asn_str,
        )
        return {"summary": summary, "provider": "ipwho.is"}


def _format_geo_summary(country: str, region: str, city: str, isp: str, org: str, asn: str) -> str:
    loc_parts: List[str] = []
    for part in (country, region, city):
        p = part.strip()
        if p and p not in loc_parts:
            loc_parts.append(p)
    net_parts: List[str] = []
    for part in (isp, org):
        p = part.strip()
        if p and p not in net_parts:
            net_parts.append(p)
    loc_str = " · ".join(loc_parts) if loc_parts else "未知地区"
    net_str = " / ".join(net_parts)
    if asn:
        asn_short = asn.strip().split()[0]
        if asn_short and asn_short not in net_str:
            net_str = f"{net_str} ({asn_short})" if net_str else asn_short
    return f"{loc_str} | {net_str}" if net_str else loc_str


_TAIL_TS_RE = re.compile(r"\[(\d{2})/([A-Za-z]{3})/(\d{4}):(\d{2}):(\d{2}):(\d{2})")
_TAIL_MONTHS = {
    "Jan": "01", "Feb": "02", "Mar": "03", "Apr": "04",
    "May": "05", "Jun": "06", "Jul": "07", "Aug": "08",
    "Sep": "09", "Oct": "10", "Nov": "11", "Dec": "12",
}


def _tail_matching_lines(
    paths: List[str],
    predicate,
    query_lower: str,
    limit: int,
    prefix_filename: bool = False,
    max_bytes_per_file: int = 524288,
) -> List[str]:
    """Read up to the last max_bytes_per_file from each file without loading huge logs into memory."""
    valid_paths = [p for p in paths if p and os.path.isfile(p)]
    if len(valid_paths) <= 1:
        collected: collections.deque = collections.deque(maxlen=limit)
        for path in valid_paths:
            try:
                with open(path, "rb") as fp:
                    fp.seek(0, os.SEEK_END)
                    size = fp.tell()
                    offset = max(0, size - max_bytes_per_file)
                    fp.seek(offset, os.SEEK_SET)
                    raw = fp.read()
            except OSError:
                continue
            text = raw.decode("utf-8", errors="replace")
            raw_lines = text.splitlines()
            if offset > 0 and raw_lines:
                raw_lines = raw_lines[1:]
            base = os.path.basename(path)
            for ln in raw_lines:
                if not predicate(ln):
                    continue
                entry = f"[{base}] {ln}" if prefix_filename else ln
                if query_lower and query_lower not in entry.lower():
                    continue
                collected.append(entry)
        return list(reversed(collected))

    merged: List[Tuple[str, int, int, str]] = []
    for f_idx, path in enumerate(valid_paths):
        try:
            with open(path, "rb") as fp:
                fp.seek(0, os.SEEK_END)
                size = fp.tell()
                offset = max(0, size - max_bytes_per_file)
                fp.seek(offset, os.SEEK_SET)
                raw = fp.read()
        except OSError:
            continue
        text = raw.decode("utf-8", errors="replace")
        raw_lines = text.splitlines()
        if offset > 0 and raw_lines:
            raw_lines = raw_lines[1:]
        base = os.path.basename(path)
        per_file: collections.deque = collections.deque(maxlen=limit)
        for l_idx, ln in enumerate(raw_lines):
            if not predicate(ln):
                continue
            entry = f"[{base}] {ln}" if prefix_filename else ln
            if query_lower and query_lower not in entry.lower():
                continue
            m_ts = _TAIL_TS_RE.search(ln)
            ts_key = ""
            if m_ts:
                dd, mon_s, yyyy, hh, mi, ss = m_ts.groups()
                mm = _TAIL_MONTHS.get(mon_s, "00")
                ts_key = f"{yyyy}-{mm}-{dd} {hh}:{mi}:{ss}"
            per_file.append((ts_key, f_idx, l_idx, entry))
        merged.extend(per_file)
    merged.sort(key=lambda item: (item[0], item[1], item[2]), reverse=True)
    return [item[3] for item in merged[:limit]]
