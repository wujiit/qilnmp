#!/usr/bin/env python3
"""Lightweight HTTPS Web Panel server for QILNMP Security Center."""

import argparse
import datetime
import hmac
import html
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import mimetypes
import os
import secrets
import signal
import socket
import ssl
import sys
import threading
import time
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple

_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
if _THIS_DIR not in sys.path:
    sys.path.insert(0, _THIS_DIR)

from security_ops import AuthGuard, SecurityCliError, SecurityOps  # noqa: E402
from validators import (  # noqa: E402
    ValidationError,
    generate_entry_path,
    hash_pbkdf2_password,
    parse_shell_kv_file,
    validate_ban_cidr,
    validate_ban_mode,
    validate_bantime,
    validate_cidr_note,
    validate_custom_rule,
    validate_domain,
    validate_int_range,
    validate_ignoreip_list,
    validate_ip,
    validate_ip_or_cidr,
    validate_logpath,
    validate_password_strength,
    validate_rate,
    validate_realip_params,
    validate_rule_id,
    validate_sensitive_paths,
    validate_tamper_dirs,
    validate_waf_settings,
    verify_pbkdf2_password,
)

_MAX_BODY_BYTES = 65536


class SessionStore:
    """Thread-safe session & CSRF token store with lightweight disk persistence."""

    def __init__(self, ttl_sec: int = 900, store_path: str = ""):
        self.ttl_sec = max(60, ttl_sec)
        self.store_path = store_path
        self._lock = threading.Lock()
        self._last_flush = 0.0
        self._sessions: Dict[str, Dict[str, Any]] = self._load()

    def _load(self) -> Dict[str, Dict[str, Any]]:
        if not self.store_path or not os.path.isfile(self.store_path):
            return {}
        try:
            with open(self.store_path, "r", encoding="utf-8") as fp:
                raw = json.load(fp)
            if not isinstance(raw, dict):
                return {}
            now = time.time()
            return {
                k: v for k, v in raw.items()
                if isinstance(k, str)
                and isinstance(v, dict)
                and float(v.get("expires_at", 0)) > now
                and v.get("user")
                and v.get("csrf")
            }
        except (OSError, ValueError, TypeError):
            return {}

    def _save_locked(self, force: bool = True) -> None:
        if not self.store_path:
            return
        now = time.time()
        if not force and (now - self._last_flush) < 45:
            return
        try:
            parent = os.path.dirname(self.store_path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            tmp_path = f"{self.store_path}.tmp.{os.getpid()}"
            fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as fp:
                    json.dump(self._sessions, fp, ensure_ascii=False)
                os.replace(tmp_path, self.store_path)
                self._last_flush = now
            except Exception:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
        except OSError:
            pass

    def create(self, user: str, client_ip: str) -> Tuple[str, str]:
        sid = secrets.token_urlsafe(32)
        csrf = secrets.token_urlsafe(24)
        now = time.time()
        with self._lock:
            self._prune_locked(now)
            self._sessions[sid] = {
                "user": user,
                "ip": client_ip,
                "csrf": csrf,
                "expires_at": now + self.ttl_sec,
            }
            self._save_locked(force=True)
        return sid, csrf

    def get(self, sid: str, client_ip: str) -> Optional[Dict[str, Any]]:
        if not sid:
            return None
        now = time.time()
        with self._lock:
            sess = self._sessions.get(sid)
            if not sess:
                return None
            if float(sess.get("expires_at", 0)) <= now:
                del self._sessions[sid]
                self._save_locked(force=True)
                return None
            if client_ip and sess.get("ip") != client_ip:
                # Allow dual-stack IPv4/IPv6 or carrier NAT/VPN shifts without dropping valid HttpOnly+CSRF session
                sess["ip"] = client_ip
            sess["expires_at"] = now + self.ttl_sec
            self._save_locked(force=False)
            return dict(sess)

    def has_active_ip(self, client_ip: str) -> bool:
        now = time.time()
        with self._lock:
            self._prune_locked(now)
            return any(s.get("ip") == client_ip for s in self._sessions.values())

    def delete(self, sid: str) -> None:
        if not sid:
            return
        with self._lock:
            if sid in self._sessions:
                del self._sessions[sid]
                self._save_locked(force=True)

    def clear_all(self) -> None:
        with self._lock:
            self._sessions.clear()
            self._save_locked(force=True)

    def _prune_locked(self, now: float) -> None:
        expired = [k for k, v in self._sessions.items() if float(v.get("expires_at", 0)) <= now]
        for k in expired:
            del self._sessions[k]


class PanelRuntime:
    """Shared runtime state for request handlers."""

    def __init__(self, conf_path: str, static_dir: str, use_tls: bool = True):
        self.conf_path = conf_path
        self.static_dir = os.path.realpath(static_dir)
        self.use_tls = use_tls
        self._lock = threading.RLock()
        self._conf_mtime = 0.0
        self.conf: Dict[str, str] = {}
        self._reload_conf_locked(force=True)

        qilnmp_dir = self.conf.get("PANEL_QILNMP_DIR") or os.path.abspath(os.path.join(_THIS_DIR, "..", ".."))
        auth_log = self.conf.get("PANEL_AUTH_LOG") or "/var/log/qilnmp_panel_auth.log"
        ttl = int(self.conf.get("PANEL_SESSION_TTL") or "900")
        sess_path = os.path.join(os.path.dirname(conf_path) or "/etc/qilnmp-security", "panel_sessions.json")

        self.ops = SecurityOps(qilnmp_dir=qilnmp_dir, panel_conf_path=conf_path)
        self.auth_guard = AuthGuard(auth_log_path=auth_log)
        self.sessions = SessionStore(ttl_sec=ttl, store_path=sess_path)

    def _reload_conf_locked(self, force: bool = False) -> None:
        if not os.path.isfile(self.conf_path):
            if force:
                raise FileNotFoundError(f"Panel config not found: {self.conf_path}")
            return
        mtime = os.stat(self.conf_path).st_mtime
        if force or mtime != self._conf_mtime:
            self.conf = parse_shell_kv_file(self.conf_path)
            self._conf_mtime = mtime

    def get_conf(self) -> Dict[str, str]:
        with self._lock:
            self._reload_conf_locked()
            return dict(self.conf)

    def update_conf_in_memory(self, new_conf: Dict[str, str]) -> None:
        with self._lock:
            self.conf = dict(new_conf)
            if os.path.isfile(self.conf_path):
                self._conf_mtime = os.stat(self.conf_path).st_mtime


class SecurityPanelHandler(BaseHTTPRequestHandler):
    """HTTP(S) request handler implementing stealth entry and strict API validation."""

    protocol_version = "HTTP/1.1"

    @property
    def rt(self) -> PanelRuntime:
        return self.server.runtime  # type: ignore[attr-defined]

    def version_string(self) -> str:
        return ""

    def setup(self) -> None:
        if isinstance(self.request, ssl.SSLSocket):
            # Run TLS handshake inside the worker thread with a tight timeout so stalled scans never block accept().
            self.request.settimeout(5.0)
            self.request.do_handshake()
        super().setup()
        self.connection.settimeout(30.0)

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress verbose per-request stdout logs to keep journal clean.
        return

    def send_response(self, code: int, message: Optional[str] = None) -> None:
        self.send_response_only(code, message)
        self.send_header("Date", self.date_time_string())

    def _client_ip(self) -> str:
        return self.client_address[0] if self.client_address else "unknown"

    def _send_silent_404(self) -> None:
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def _send_common_security_headers(self, is_api: bool = True) -> None:
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; img-src 'self' data:; frame-ancestors 'none'",
        )
        if is_api:
            self.send_header("Cache-Control", "no-store")
        else:
            self.send_header("Cache-Control", "no-cache, must-revalidate")

    def _send_json(
        self,
        status_code: int,
        code: int,
        msg: str,
        data: Any = None,
        extra_headers: Optional[List[Tuple[str, str]]] = None,
    ) -> None:
        body = json.dumps({"code": code, "msg": msg, "data": data}, ensure_ascii=False).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self._send_common_security_headers(is_api=True)
        if extra_headers:
            for k, v in extra_headers:
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self) -> Dict[str, Any]:
        ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
        if ctype != "application/json":
            raise ValidationError("请求头 Content-Type 必须为 application/json")
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            raise ValidationError("非法的 Content-Length")
        if length < 0 or length > _MAX_BODY_BYTES:
            raise ValidationError("请求体大小超出限制")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise ValidationError("请求体不是合法的 JSON")
        if not isinstance(parsed, dict):
            raise ValidationError("JSON 顶层必须是对象")
        return parsed

    def _get_sid_from_cookie(self) -> str:
        raw_cookie = self.headers.get("Cookie")
        if not raw_cookie:
            return ""
        for part in raw_cookie.split(";"):
            if "=" not in part:
                continue
            k, v = part.split("=", 1)
            if k.strip() == "qsec_sid":
                return v.strip().strip('"')
        return ""

    def _cookie_header(self, sid: str, entry_path: str, clear: bool = False) -> Tuple[str, str]:
        secure_flag = "; Secure" if self.rt.use_tls else ""
        if clear:
            return ("Set-Cookie", f"qsec_sid=; Path={entry_path}; Max-Age=0; HttpOnly{secure_flag}; SameSite=Strict")
        return ("Set-Cookie", f"qsec_sid={sid}; Path={entry_path}; HttpOnly{secure_flag}; SameSite=Strict")

    def _resolve_subpath(self, entry_path: str) -> Optional[Tuple[str, str]]:
        """Validate secret entry path prefix. Returns (subpath, query_string) or None."""
        parsed = urllib.parse.urlsplit(self.path)
        req_path = parsed.path
        if req_path == entry_path:
            return "/", parsed.query
        if req_path.startswith(entry_path + "/"):
            sub = req_path[len(entry_path):]
            return sub or "/", parsed.query
        return None

    def _require_auth(self, check_csrf: bool = False) -> Optional[Dict[str, Any]]:
        client_ip = self._client_ip()
        sid = self._get_sid_from_cookie()
        sess = self.rt.sessions.get(sid, client_ip)
        if not sess:
            self._send_json(401, 401, "未登录或会话已过期")
            return None
        if check_csrf:
            hdr_csrf = self.headers.get("X-CSRF-Token") or ""
            if not hdr_csrf or not hmac.compare_digest(hdr_csrf, sess["csrf"]):
                self._send_json(403, 403, "CSRF 校验失败，请刷新页面重试")
                return None
        sess["sid"] = sid
        return sess

    def _serve_static(self, rel_path: str, entry_path: str = "") -> None:
        clean = rel_path.lstrip("/")
        if not clean:
            clean = "index.html"
        target = os.path.realpath(os.path.join(self.rt.static_dir, clean))
        if target != self.rt.static_dir and not target.startswith(self.rt.static_dir + os.sep):
            self._send_silent_404()
            return
        if not os.path.isfile(target):
            if clean == "index.html":
                msg = b"QILNMP Security Panel API is running. Static UI pending."
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(msg)))
                self._send_common_security_headers(is_api=False)
                self.end_headers()
                self.wfile.write(msg)
                return
            self._send_silent_404()
            return

        ctype, _ = mimetypes.guess_type(target)
        if not ctype:
            ctype = "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
            ctype = f"{ctype}; charset=utf-8"

        with open(target, "rb") as fp:
            data = fp.read()
        if clean == "index.html" and entry_path:
            safe_base = html.escape(entry_path.rstrip("/"), quote=True) + "/"
            text = data.decode("utf-8", errors="replace").replace(
                "<!--QILNMP_BASE-->",
                f'<base href="{safe_base}">',
            )
            data = text.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self._send_common_security_headers(is_api=False)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        conf = self.rt.get_conf()
        entry_path = conf.get("PANEL_ENTRY_PATH") or "/qsec_invalid"
        client_ip = self._client_ip()
        resolved = self._resolve_subpath(entry_path)
        if resolved is None:
            if not self.rt.sessions.has_active_ip(client_ip):
                req_path = urllib.parse.urlsplit(self.path).path
                self.rt.auth_guard.record_probe(client_ip, req_path)
            self._send_silent_404()
            return

        subpath, query_str = resolved
        if subpath == "/" or subpath == "/index.html":
            self._serve_static("index.html", entry_path=entry_path)
            return
        if subpath.startswith("/static/"):
            self._serve_static(subpath[len("/static/"):])
            return
        if subpath == "/api/auth/me":
            sid = self._get_sid_from_cookie()
            sess = self.rt.sessions.get(sid, client_ip)
            if not sess:
                self._send_json(200, 0, "ok", {"authenticated": False, "client_ip": client_ip})
            else:
                self._send_json(
                    200,
                    0,
                    "ok",
                    {
                        "authenticated": True,
                        "user": sess["user"],
                        "csrf_token": sess["csrf"],
                        "client_ip": client_ip,
                    },
                )
            return
        if subpath == "/api/status":
            if not self._require_auth(check_csrf=False):
                return
            try:
                status_data = self.rt.ops.get_status_json()
                status_data["client_ip"] = client_ip
                self._send_json(200, 0, "ok", status_data)
            except SecurityCliError as exc:
                self._send_json(500, 500, str(exc))
            except Exception as exc:
                self._send_json(500, 500, f"状态采集异常: {exc}")
            return
        if subpath == "/api/logs":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            log_type = (params.get("type") or ["ban"])[0]
            q = (params.get("q") or [""])[0]
            try:
                limit = validate_int_range((params.get("limit") or ["100"])[0], 1, 300, "limit")
                data = self.rt.ops.read_logs(log_type=log_type, query=q, limit=limit)
                self._send_json(200, 0, "ok", data)
            except (ValidationError, SecurityCliError) as exc:
                self._send_json(400, 400, str(exc))
            return
        if subpath == "/api/ips/lookup":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            raw_ip = (params.get("ip") or [""])[0]
            try:
                clean_ip = validate_ip(raw_ip, "ip")
                data = self.rt.ops.ip_lookup.lookup(clean_ip)
                self._send_json(200, 0, "ok", data)
            except ValidationError as exc:
                self._send_json(400, 400, str(exc))
            except SecurityCliError as exc:
                self._send_json(502, 502, str(exc))
            return
        if subpath == "/api/ips/detail":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            raw_ip = (params.get("ip") or [""])[0]
            raw_jails = (params.get("jails") or [""])[0]
            hint_jails = [x.strip() for x in raw_jails.split(",") if x.strip()]
            try:
                clean_ip = validate_ip(raw_ip, "ip")
                data = self.rt.ops.get_ip_ban_detail(clean_ip, hint_jails=hint_jails)
                self._send_json(200, 0, "ok", data)
            except ValidationError as exc:
                self._send_json(400, 400, str(exc))
            except SecurityCliError as exc:
                self._send_json(500, 500, str(exc))
            return
        if subpath == "/api/audit":
            if not self._require_auth(check_csrf=False):
                return
            try:
                data = self.rt.ops.run_audit()
                self._send_json(200, 0, "ok", data)
            except SecurityCliError as exc:
                self._send_json(500, 500, str(exc))
            return
        if subpath == "/api/webshell-scan":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            raw_domain = (params.get("domain") or ["all"])[0].strip() or "all"
            try:
                scope = "all" if raw_domain == "all" else validate_domain(raw_domain)
                days = validate_int_range((params.get("days") or ["7"])[0], 1, 90, "days")
                data = self.rt.ops.run_webshell_scan(scope=scope, days=days)
                self._send_json(200, 0, "ok", data)
            except (ValidationError, SecurityCliError) as exc:
                self._send_json(400, 400, str(exc))
            return
        if subpath == "/api/f2b/jail-detail":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            raw_jail = (params.get("jail") or [""])[0]
            try:
                data = self.rt.ops.get_f2b_jail_detail(raw_jail)
                self._send_json(200, 0, "ok", data)
            except SecurityCliError as exc:
                self._send_json(400, 400, str(exc))
            return
        if subpath == "/api/hotspots":
            if not self._require_auth(check_csrf=False):
                return
            params = urllib.parse.parse_qs(query_str)
            raw_log = (params.get("log") or [""])[0].strip()
            try:
                if raw_log:
                    raw_log = validate_logpath(raw_log)
                    if " " in raw_log or "*" in raw_log:
                        raise ValidationError("热点分析仅支持单个具体 .log 文件路径")
                lines_n = validate_int_range((params.get("lines") or ["2000"])[0], 200, 5000, "lines")
                data = self.rt.ops.get_traffic_hotspots(log_path=raw_log, lines_limit=lines_n)
                self._send_json(200, 0, "ok", data)
            except (ValidationError, SecurityCliError) as exc:
                self._send_json(400, 400, str(exc))
            return
        if subpath == "/api/config/export":
            if not self._require_auth(check_csrf=False):
                return
            try:
                blob = self.rt.ops.build_config_export_tar_bytes()
            except SecurityCliError as exc:
                self._send_json(400, 400, str(exc))
                return
            fname = f"qilnmp-security-rules-{datetime.datetime.now().strftime('%Y%m%d-%H%M%S')}.tar.gz"
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self._send_common_security_headers(is_api=True)
            self.send_header("Content-Disposition", f'attachment; filename="{fname}"')
            self.send_header("Content-Length", str(len(blob)))
            self.end_headers()
            self.wfile.write(blob)
            return

        self._send_silent_404()

    def do_POST(self) -> None:
        conf = self.rt.get_conf()
        entry_path = conf.get("PANEL_ENTRY_PATH") or "/qsec_invalid"
        client_ip = self._client_ip()
        resolved = self._resolve_subpath(entry_path)
        if resolved is None:
            if not self.rt.sessions.has_active_ip(client_ip):
                req_path = urllib.parse.urlsplit(self.path).path
                self.rt.auth_guard.record_probe(client_ip, req_path)
            self._send_silent_404()
            return

        subpath, _ = resolved
        if subpath == "/api/login":
            self._handle_login(conf, entry_path, client_ip)
            return

        sess = self._require_auth(check_csrf=True)
        if not sess:
            return

        try:
            body = self._read_json_body()
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return

        if subpath == "/api/logout":
            self.rt.sessions.delete(sess["sid"])
            self._send_json(200, 0, "已安全退出登录", None, [self._cookie_header("", entry_path, clear=True)])
            return
        if subpath == "/api/cc/toggle":
            self._handle_cc_toggle(body)
            return
        if subpath == "/api/cc/settings":
            self._handle_cc_settings(body)
            return
        if subpath == "/api/ips/ban":
            self._handle_ip_ban(body, ban=True)
            return
        if subpath == "/api/ips/unban":
            self._handle_ip_ban(body, ban=False)
            return
        if subpath == "/api/ips/whitelist":
            self._handle_whitelist(body)
            return
        if subpath == "/api/ips/cidr-ban":
            self._handle_cidr_ban(body, ban=True)
            return
        if subpath == "/api/ips/cidr-unban":
            self._handle_cidr_ban(body, ban=False)
            return
        if subpath == "/api/ips/cidr-sync":
            self._handle_cidr_sync()
            return
        if subpath == "/api/tamper/dirs":
            self._handle_tamper_dirs(body)
            return
        if subpath == "/api/tamper/action":
            self._handle_tamper_action(body)
            return
        if subpath == "/api/realip/set":
            self._handle_realip_set(body)
            return
        if subpath == "/api/realip/cdn-only":
            self._handle_realip_cdn_only(body)
            return
        if subpath == "/api/rules/save":
            self._handle_rule_save(body)
            return
        if subpath == "/api/rules/toggle":
            self._handle_rule_toggle(body)
            return
        if subpath == "/api/rules/delete":
            self._handle_rule_delete(body)
            return
        if subpath == "/api/waf/toggle":
            self._handle_waf_toggle(body)
            return
        if subpath == "/api/waf/settings":
            self._handle_waf_settings(body)
            return
        if subpath == "/api/hardening/stealth":
            self._handle_hardening_toggle(body, "stealth")
            return
        if subpath == "/api/hardening/sshd-f2b":
            self._handle_hardening_toggle(body, "sshd_f2b")
            return
        if subpath == "/api/panel/settings":
            self._handle_panel_settings(body, conf, entry_path)
            return

        self._send_silent_404()

    def _handle_login(self, conf: Dict[str, str], entry_path: str, client_ip: str) -> None:
        locked, remain = self.rt.auth_guard.is_locked(client_ip)
        if locked:
            self._send_json(429, 429, f"登录失败次数过多，请在 {remain} 秒后重试")
            return
        try:
            body = self._read_json_body()
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return

        user = str(body.get("username") or "").strip()
        password = str(body.get("password") or "")
        expected_user = conf.get("PANEL_USER") or ""
        expected_hash = conf.get("PANEL_PASS_HASH") or ""

        user_ok = (len(user) <= 64) and bool(expected_user) and hmac.compare_digest(user, expected_user)
        pass_ok = (len(password) <= 256) and verify_pbkdf2_password(password, expected_hash)

        if not (user_ok and pass_ok):
            now_locked, cnt = self.rt.auth_guard.record_auth_failure(client_ip, "bad_credentials")
            time.sleep(min(0.35 * cnt, 1.5))
            if now_locked:
                self._send_json(429, 429, "连续输错 5 次，该 IP 已被临时锁定并触发 Fail2ban 防护")
            else:
                self._send_json(401, 401, f"账号或密码错误（累计失败 {cnt}/5 次）")
            return

        self.rt.auth_guard.record_auth_success(client_ip)
        sid, csrf = self.rt.sessions.create(user, client_ip)
        self._send_json(
            200,
            0,
            "登录成功",
            {
                "user": user,
                "csrf_token": csrf,
                "client_ip": client_ip,
                "session_ttl": self.rt.sessions.ttl_sec,
            },
            [self._cookie_header(sid, entry_path, clear=False)],
        )

    def _handle_cc_toggle(self, body: Dict[str, Any]) -> None:
        action = str(body.get("action") or "").strip()
        if action not in ("enable", "disable"):
            self._send_json(400, 400, "action 仅支持 enable 或 disable")
            return
        try:
            out = self.rt.ops.toggle_cc(action)
            self._send_json(200, 0, out or "操作成功")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_cc_settings(self, body: Dict[str, Any]) -> None:
        try:
            clean: Dict[str, Any] = {}
            if "rate" in body:
                clean["rate"] = validate_rate(body["rate"], "rate")
            if "burst" in body:
                clean["burst"] = validate_int_range(body["burst"], 1, 10000, "burst")
            if "conn" in body:
                clean["conn"] = validate_int_range(body["conn"], 1, 10000, "conn")
            if "findtime" in body:
                clean["findtime"] = validate_int_range(body["findtime"], 5, 86400, "findtime")
            if "maxretry" in body:
                clean["maxretry"] = validate_int_range(body["maxretry"], 1, 10000, "maxretry")
            if "bantime" in body:
                clean["bantime"] = validate_bantime(body["bantime"])
            if "logpath" in body:
                clean["logpath"] = validate_logpath(body["logpath"])
            if "ignoreip" in body:
                clean["ignoreip"] = validate_ignoreip_list(body["ignoreip"])
            if "sensitive_paths" in body:
                clean["sensitive_paths"] = validate_sensitive_paths(body["sensitive_paths"])
            if "sensitive_rate" in body:
                clean["sensitive_rate"] = validate_rate(body["sensitive_rate"], "sensitive_rate")
            if "sensitive_burst" in body:
                clean["sensitive_burst"] = validate_int_range(body["sensitive_burst"], 1, 1000, "sensitive_burst")
            if "ban_mode" in body:
                clean["ban_mode"] = validate_ban_mode(body["ban_mode"])
            if not clean:
                raise ValidationError("未提供任何可修改的配置字段")
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return

        try:
            out = self.rt.ops.update_cc_settings(clean)
            self._send_json(200, 0, out or "配置已保存并生效")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_ip_ban(self, body: Dict[str, Any], ban: bool) -> None:
        try:
            ip = validate_ip(body.get("ip"))
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        if ban:
            client_ip = self._client_ip()
            try:
                norm_client = str(ipaddress.ip_address(client_ip))
            except ValueError:
                norm_client = client_ip
            if ip == norm_client or ipaddress.ip_address(ip).is_loopback:
                self._send_json(400, 400, "为防止将自己锁在门外，不允许在面板中封禁当前登录 IP 或回环地址")
                return
        try:
            out = self.rt.ops.ban_ip(ip) if ban else self.rt.ops.unban_ip(ip)
            self._send_json(200, 0, out or "操作成功")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_whitelist(self, body: Dict[str, Any]) -> None:
        action = str(body.get("action") or "").strip()
        if action not in ("add", "del"):
            self._send_json(400, 400, "action 仅支持 add 或 del")
            return
        try:
            target = validate_ip_or_cidr(body.get("target"), "target")
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.whitelist(action, target)
            self._send_json(200, 0, out or "白名单已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_cidr_ban(self, body: Dict[str, Any], ban: bool) -> None:
        try:
            cidr = validate_ban_cidr(body.get("cidr"))
            note = validate_cidr_note(body.get("note")) if ban else ""
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return

        if ban:
            try:
                client_addr = ipaddress.ip_address(self._client_ip())
                net = ipaddress.ip_network(cidr, strict=False)
                if client_addr.version == net.version and client_addr in net:
                    self._send_json(
                        400,
                        400,
                        f"为防止将自己锁在门外，不允许封禁包含当前登录 IP ({client_addr}) 的网段",
                    )
                    return
            except ValueError:
                pass

        try:
            out = self.rt.ops.ban_cidr(cidr, note) if ban else self.rt.ops.unban_cidr(cidr)
            self._send_json(200, 0, out or "操作成功")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_cidr_sync(self) -> None:
        try:
            out = self.rt.ops.sync_cidr_bans()
            self._send_json(200, 0, out or "网段规则已同步")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_hardening_toggle(self, body: Dict[str, Any], kind: str) -> None:
        enabled = bool(body.get("enabled"))
        try:
            if kind == "stealth":
                out = self.rt.ops.set_stealth_mode(enabled)
            else:
                out = self.rt.ops.set_sshd_f2b(enabled)
            self._send_json(200, 0, out or "配置已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_tamper_dirs(self, body: Dict[str, Any]) -> None:
        try:
            dirs_csv = validate_tamper_dirs(body.get("dirs"))
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.set_tamper_dirs(dirs_csv)
            self._send_json(200, 0, out or "防篡改隔离目录已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_tamper_action(self, body: Dict[str, Any]) -> None:
        action = str(body.get("action") or "").strip()
        if action not in ("lock", "unlock", "disable"):
            self._send_json(400, 400, "action 仅支持 lock、unlock 或 disable")
            return
        try:
            domain = validate_domain(body.get("domain"))
            minutes = 15
            if action == "unlock" and "minutes" in body:
                minutes = validate_int_range(body["minutes"], 1, 1440, "minutes")
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.tamper_action(domain, action, minutes)
            self._send_json(200, 0, out or "防篡改操作成功")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_realip_set(self, body: Dict[str, Any]) -> None:
        try:
            scope, provider, header, ips = validate_realip_params(
                body.get("scope"), body.get("provider"), body.get("header"), body.get("ips")
            )
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.set_realip(scope, provider, header, ips)
            self._send_json(200, 0, out or "CDN 真实 IP 配置已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_realip_cdn_only(self, body: Dict[str, Any]) -> None:
        try:
            domain = validate_domain(body.get("domain"))
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        enabled = bool(body.get("enabled", True))
        try:
            out = self.rt.ops.set_cdn_only(domain, enabled)
            self._send_json(200, 0, out or "CDN 回源锁定状态已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_rule_save(self, body: Dict[str, Any]) -> None:
        try:
            rule = validate_custom_rule(body)
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.save_custom_rule(rule)
            self._send_json(200, 0, out or "自定义规则已保存并生效")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_rule_toggle(self, body: Dict[str, Any]) -> None:
        try:
            rid = validate_rule_id(body.get("id"))
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        enabled = bool(body.get("enabled", True))
        try:
            out = self.rt.ops.toggle_custom_rule(rid, enabled)
            self._send_json(200, 0, out or "规则状态已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_rule_delete(self, body: Dict[str, Any]) -> None:
        try:
            rid = validate_rule_id(body.get("id"))
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.delete_custom_rule(rule_id=rid) if False else self.rt.ops.delete_custom_rule(rid)
            self._send_json(200, 0, out or "规则已删除")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_waf_toggle(self, body: Dict[str, Any]) -> None:
        action = str(body.get("action") or "").strip()
        if action not in ("enable", "disable"):
            self._send_json(400, 400, "action 仅支持 enable 或 disable")
            return
        try:
            out = self.rt.ops.toggle_waf(action)
            self._send_json(200, 0, out or "轻量 WAF 状态已更新")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_waf_settings(self, body: Dict[str, Any]) -> None:
        try:
            clean = validate_waf_settings(body)
        except ValidationError as exc:
            self._send_json(400, 400, str(exc))
            return
        try:
            out = self.rt.ops.update_waf_settings(clean)
            self._send_json(200, 0, out or "轻量 WAF 规则配置已保存并生效")
        except SecurityCliError as exc:
            self._send_json(500, 500, str(exc))

    def _handle_panel_settings(self, body: Dict[str, Any], conf: Dict[str, str], entry_path: str) -> None:
        action = str(body.get("action") or "").strip()
        if action == "password":
            cur_pw = str(body.get("current_password") or "")
            if not verify_pbkdf2_password(cur_pw, conf.get("PANEL_PASS_HASH") or ""):
                self._send_json(400, 400, "当前密码不正确")
                return
            try:
                new_pw = validate_password_strength(str(body.get("new_password") or ""))
            except ValidationError as exc:
                self._send_json(400, 400, str(exc))
                return
            new_hash = hash_pbkdf2_password(new_pw)
            try:
                new_conf = self.rt.ops.update_panel_conf_fields({"PANEL_PASS_HASH": new_hash})
            except OSError as exc:
                self._send_json(500, 500, f"保存面板配置失败: {exc}")
                return
            self.rt.update_conf_in_memory(new_conf)
            self.rt.sessions.clear_all()
            self._send_json(
                200,
                0,
                "面板登录密码已修改，请重新登录",
                {"relogin": True},
                [self._cookie_header("", entry_path, clear=True)],
            )
            return

        if action == "reset_entry":
            new_entry = generate_entry_path()
            try:
                new_conf = self.rt.ops.update_panel_conf_fields({"PANEL_ENTRY_PATH": new_entry})
            except OSError as exc:
                self._send_json(500, 500, f"保存面板配置失败: {exc}")
                return
            self.rt.update_conf_in_memory(new_conf)
            self.rt.sessions.clear_all()
            self._send_json(
                200,
                0,
                "安全入口已重置，请使用新地址重新登录",
                {"new_entry_path": new_entry},
                [self._cookie_header("", entry_path, clear=True)],
            )
            return

        if action == "bind":
            mode = str(body.get("bind") or "").strip()
            if mode not in ("public", "local"):
                self._send_json(400, 400, "bind 仅支持 public 或 local")
                return
            self._send_json(
                200,
                0,
                f"正在切换监听模式为 {'仅本机 127.0.0.1' if mode == 'local' else '公网 0.0.0.0'}，服务将在 1 秒后重启",
                {"restarting": True, "bind": mode},
            )
            self.rt.ops.schedule_delayed_cli(["--panel-bind", mode], delay_sec=0.8)
            return

        if action == "port":
            try:
                new_port = validate_int_range(body.get("port"), 1024, 65535, "port")
            except ValidationError as exc:
                self._send_json(400, 400, str(exc))
                return
            cur_port = int(conf.get("PANEL_PORT") or "0")
            if new_port != cur_port:
                probe_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                try:
                    probe_sock.bind(("0.0.0.0", new_port))
                except OSError:
                    self._send_json(400, 400, f"端口 {new_port} 已被占用，请更换其他端口")
                    return
                finally:
                    probe_sock.close()
            self._send_json(
                200,
                0,
                f"端口即将切换为 {new_port}，请使用新端口访问面板",
                {"restarting": True, "port": new_port},
            )
            self.rt.ops.schedule_delayed_cli(["--panel-port", str(new_port)], delay_sec=0.8)
            return

        if action == "timer":
            try:
                minutes = validate_int_range(body.get("minutes"), 0, 1440, "minutes")
            except ValidationError as exc:
                self._send_json(400, 400, str(exc))
                return
            self._send_json(
                200,
                0,
                "已切换到常驻运行模式" if minutes == 0 else f"已设置 {minutes} 分钟后自动关闭面板",
                {"minutes": minutes},
            )
            self.rt.ops.schedule_delayed_cli(["--panel-enable", str(minutes)], delay_sec=0.8)
            return

        if action == "disable":
            self._send_json(200, 0, "面板即将在 1 秒后关闭，底层安全防护保持运行", {"stopping": True})
            self.rt.ops.schedule_delayed_cli(["--panel-disable"], delay_sec=0.8)
            return

        self._send_json(400, 400, "不支持的面板操作")


class ReusableThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address: Tuple[str, int], handler_cls, runtime: PanelRuntime):
        self.runtime = runtime
        self.ssl_context: Optional[ssl.SSLContext] = None
        super().__init__(server_address, handler_cls)

    def get_request(self) -> Tuple[Any, Any]:
        conn, addr = self.socket.accept()
        conn.settimeout(10.0)
        if self.ssl_context is not None:
            conn = self.ssl_context.wrap_socket(conn, server_side=True, do_handshake_on_connect=False)
        return conn, addr

    def handle_error(self, request: Any, client_address: Any) -> None:
        _exc_type, exc_val, _tb = sys.exc_info()
        if isinstance(exc_val, (ssl.SSLError, TimeoutError, socket.timeout, ConnectionResetError, BrokenPipeError)):
            return
        super().handle_error(request, client_address)


def run_server(conf_path: str, static_dir: str, no_tls: bool = False) -> None:
    rt = PanelRuntime(conf_path=conf_path, static_dir=static_dir, use_tls=not no_tls)
    conf = rt.get_conf()
    bind_addr = conf.get("PANEL_BIND") or "0.0.0.0"
    port = int(conf.get("PANEL_PORT") or "18080")

    httpd = ReusableThreadingHTTPServer((bind_addr, port), SecurityPanelHandler, rt)

    if not no_tls:
        cert_file = conf.get("PANEL_CERT") or ""
        key_file = conf.get("PANEL_KEY") or ""
        if not (cert_file and key_file and os.path.isfile(cert_file) and os.path.isfile(key_file)):
            raise FileNotFoundError("HTTPS 证书或私钥不存在，无法启动安全面板")
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
        httpd.ssl_context = ctx

    def _shutdown_handler(_signum: int, _frame: Any) -> None:
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _shutdown_handler)
    signal.signal(signal.SIGINT, _shutdown_handler)

    try:
        httpd.serve_forever(poll_interval=0.5)
    finally:
        httpd.server_close()


def main() -> None:
    parser = argparse.ArgumentParser(description="QILNMP Security Panel Server")
    parser.add_argument("--config", default="/etc/qilnmp-security/panel.conf", help="Path to panel.conf")
    parser.add_argument("--static-dir", default=os.path.join(_THIS_DIR, "static"), help="Static UI directory")
    parser.add_argument("--no-tls", action="store_true", help="Disable TLS (for local unit tests only)")
    args = parser.parse_args()
    run_server(conf_path=args.config, static_dir=args.static_dir, no_tls=args.no_tls)


if __name__ == "__main__":
    main()
