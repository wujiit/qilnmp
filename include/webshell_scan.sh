#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 按需 Webshell 与近期篡改 PHP 文件只读快扫模块
#          仅在手动触发时运行（零常驻后台消耗），只做风险提示不自动删改业务代码

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}

QILNMP_webshell_scan_json() {
  local scope="${1:-all}"
  local days="${2:-7}"
  [ -z "${scope}" ] && scope="all"

  if [ "${scope}" != "all" ]; then
    if [[ ! "${scope}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
      echo "${CFAILURE}Error: invalid scan domain: ${scope}${CEND}" >&2
      return 1
    fi
  fi

  if [[ ! "${days}" =~ ^[0-9]+$ ]] || [ "${days}" -lt 1 ] || [ "${days}" -gt 90 ]; then
    echo "${CFAILURE}Error: scan days must be between 1 and 90: ${days}${CEND}" >&2
    return 1
  fi

  command -v python3 >/dev/null 2>&1 || {
    echo "${CFAILURE}Error: python3 is required for webshell scan.${CEND}" >&2
    return 1
  }

  local site_rows=""
  if [ "${scope}" == "all" ]; then
    if type QILNMP_tamper_get_domains >/dev/null 2>&1; then
      local domains=() d webroot
      mapfile -t domains < <(QILNMP_tamper_get_domains)
      for d in "${domains[@]}"; do
        webroot=$(QILNMP_tamper_get_webroot "${d}")
        [ -n "${webroot}" ] && site_rows="${site_rows}${d}|${webroot}"$'\n'
      done
    fi
  else
    local webroot
    webroot=$(QILNMP_tamper_get_webroot "${scope}")
    [ -n "${webroot}" ] && site_rows="${scope}|${webroot}"$'\n'
  fi

  S_SCOPE="${scope}" \
  S_DAYS="${days}" \
  S_PROTECT_DIRS="${QILNMP_TAMPER_PROTECT_DIRS:-wp-content/uploads,uploads,upload,attachment,attachments,static,data/attachment,runtime}" \
  S_SITE_ROWS="${site_rows}" \
  python3 - << 'PYEOF'
import datetime
import hashlib
import json
import os
import re
import time

started = time.monotonic()
scope = os.environ.get("S_SCOPE", "all")
days = max(1, min(90, int(os.environ.get("S_DAYS", "7") or "7")))
cutoff_ts = time.time() - days * 86400

protect_dirs = [
    d.strip("/").replace("\\", "/").lower()
    for d in os.environ.get("S_PROTECT_DIRS", "").split(",")
    if d.strip("/")
]

site_targets = []
for raw_line in os.environ.get("S_SITE_ROWS", "").splitlines():
    if "|" not in raw_line:
        continue
    dom, wroot = raw_line.split("|", 1)
    dom = dom.strip()
    wroot = wroot.strip()
    if dom and wroot and os.path.isdir(wroot):
        site_targets.append((dom, wroot))

PHP_EXTS = (".php", ".php5", ".php7", ".phtml", ".phar")
SKIP_DIRS = {".git", ".svn", ".hg", "node_modules"}
MAX_FILES = 5000
MAX_READ_BYTES = 262144
MAX_FINDINGS = 150

HIGH_PATTERNS = [
    (
        "eval/assert 包裹解码或用户输入执行",
        re.compile(
            r"\b(?:eval|assert)\s*\(\s*(?:@?\s*)?(?:base64_decode|gzinflate|gzuncompress|str_rot13|rawurldecode|\$_(?:GET|POST|REQUEST|COOKIE))",
            re.I,
        ),
    ),
    (
        "preg_replace /e 动态代码执行特征",
        re.compile(
            r"\bpreg_replace\s*\(\s*['\"][^'\"]*\/[a-z]*e[a-z]*['\"][^;]*(?:\$_(?:GET|POST|REQUEST|COOKIE)|base64_decode|gzinflate)",
            re.I,
        ),
    ),
    (
        "系统命令函数直接传入用户输入",
        re.compile(
            r"\b(?:system|exec|shell_exec|passthru|proc_open|popen)\s*\(\s*\$_(?:GET|POST|REQUEST|COOKIE)\b",
            re.I,
        ),
    ),
    (
        "超全局数组直接作为函数调用 (可变函数后门)",
        re.compile(
            r"\$_(?:GET|POST|REQUEST|COOKIE)\s*\[[^\]]+\]\s*\(",
            re.I,
        ),
    ),
    (
        "call_user_func 直接回调用户输入",
        re.compile(
            r"\bcall_user_func(?:_array)?\s*\(\s*\$_(?:GET|POST|REQUEST|COOKIE)\b",
            re.I,
        ),
    ),
    (
        "create_function 注入执行特征",
        re.compile(
            r"\bcreate_function\s*\([^)]*(?:\$_(?:GET|POST|REQUEST|COOKIE)|base64_decode|gzinflate)",
            re.I,
        ),
    ),
]

WARN_PATTERNS = [
    (
        "变量直传 eval / assert (需人工确认是否正常逻辑)",
        re.compile(r"\b(?:eval|assert)\s*\(\s*\$[A-Za-z_][A-Za-z0-9_]{0,32}\s*[\),;]", re.I),
    ),
    (
        "超长 Base64 编码混淆载荷",
        re.compile(r"\bbase64_decode\s*\(\s*['\"][A-Za-z0-9+/=]{200,}['\"]\s*\)", re.I),
    ),
    (
        "高危系统命令调用 (需确认是否合理业务调用)",
        re.compile(r"\b(?:shell_exec|passthru|proc_open)\s*\(", re.I),
    ),
]


def is_in_protected_upload_dir(rel_posix: str) -> bool:
    rel_l = rel_posix.lower().lstrip("/")
    for pdir in protect_dirs:
        if rel_l == pdir or rel_l.startswith(pdir + "/"):
            return True
    return False


def file_sha256_prefix(fpath: str) -> str:
    h = hashlib.sha256()
    try:
        with open(fpath, "rb") as fp:
            h.update(fp.read(MAX_READ_BYTES))
        return h.hexdigest()[:16]
    except OSError:
        return ""


findings = []
seen_roots = set()
scanned_files = 0
recent_php_count = 0
file_limit_reached = False
findings_truncated = False

for dom, wroot in site_targets:
    real_root = os.path.realpath(wroot)
    if real_root in seen_roots:
        continue
    seen_roots.add(real_root)

    for cur_dir, dirnames, filenames in os.walk(real_root, followlinks=False):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        rel_dir = os.path.relpath(cur_dir, real_root).replace("\\", "/")
        if rel_dir == ".":
            rel_dir = ""

        for fname in sorted(filenames):
            if not fname.lower().endswith(PHP_EXTS):
                continue
            scanned_files += 1
            if scanned_files > MAX_FILES:
                file_limit_reached = True
                break

            fpath = os.path.join(cur_dir, fname)
            rel_file = f"{rel_dir}/{fname}" if rel_dir else fname
            try:
                st = os.stat(fpath, follow_symlinks=False)
            except OSError:
                continue

            mtime_str = datetime.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S")
            in_upload = is_in_protected_upload_dir(rel_dir)
            is_recent = st.st_mtime >= cutoff_ts
            if is_recent:
                recent_php_count += 1

            hit_level = ""
            hit_reason = ""
            snippet = ""

            if in_upload:
                hit_level = "high"
                hit_reason = "上传/静态隔离目录中存在可执行 PHP 脚本文件"
            elif fname.startswith(".") and is_recent:
                hit_level = "warn"
                hit_reason = "近期出现的隐藏文件名 PHP 脚本"

            if is_recent or in_upload:
                try:
                    with open(fpath, "rb") as fp:
                        raw_bytes = fp.read(MAX_READ_BYTES)
                    text = raw_bytes.decode("utf-8", errors="replace")
                except OSError:
                    text = ""

                if text:
                    matched_high = None
                    for desc, rx in HIGH_PATTERNS:
                        m = rx.search(text)
                        if m:
                            matched_high = (desc, m.group(0))
                            break
                    if matched_high:
                        hit_level = "high"
                        hit_reason = f"{hit_reason}；{matched_high[0]}" if hit_reason else matched_high[0]
                        snippet = matched_high[1][:140]
                    elif not hit_level:
                        for desc, rx in WARN_PATTERNS:
                            m = rx.search(text)
                            if m:
                                hit_level = "warn"
                                hit_reason = desc
                                snippet = m.group(0)[:140]
                                break

            if hit_level:
                if len(findings) >= MAX_FINDINGS:
                    findings_truncated = True
                    continue
                findings.append({
                    "domain": dom,
                    "path": fpath,
                    "rel_path": rel_file,
                    "level": hit_level,
                    "reason": hit_reason,
                    "mtime": mtime_str,
                    "size_bytes": st.st_size,
                    "sha256_prefix": file_sha256_prefix(fpath),
                    "snippet": snippet,
                })
        if file_limit_reached:
            break
    if file_limit_reached:
        break

order = {"high": 0, "warn": 1}
findings.sort(key=lambda x: (order.get(x["level"], 9), x["mtime"]), reverse=False)
high_cnt = sum(1 for x in findings if x["level"] == "high")
warn_cnt = sum(1 for x in findings if x["level"] == "warn")
duration_ms = int((time.monotonic() - started) * 1000)

print(json.dumps({
    "scope": scope,
    "days": days,
    "scanned_at": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
    "duration_ms": duration_ms,
    "sites_count": len(seen_roots),
    "scanned_files": min(scanned_files, MAX_FILES),
    "recent_php_count": recent_php_count,
    "high_count": high_cnt,
    "warn_count": warn_cnt,
    "file_limit_reached": file_limit_reached,
    "findings_truncated": findings_truncated,
    "findings": findings,
}, ensure_ascii=False))
PYEOF
}

QILNMP_webshell_scan_text() {
  local scope="${1:-all}"
  local days="${2:-7}"
  local raw_json
  raw_json=$(QILNMP_webshell_scan_json "${scope}" "${days}") || return 1

  python3 - "${raw_json}" << 'PYEOF'
import json, sys

d = json.loads(sys.argv[1])
print("=======================================================================")
print(f"  QILNMP 按需 Webshell / 近期 PHP 快扫 (范围: {d['scope']}, 近 {d['days']} 天)")
print(f"  扫描目录: {d['sites_count']} 个 | PHP 文件: {d['scanned_files']} 个 | 耗时: {d['duration_ms']} ms")
print(f"  结果统计: 高风险 {d['high_count']} 处 | 疑似需核查 {d['warn_count']} 处 (仅只读报告，未改动文件)")
print("=======================================================================")
for item in d.get("findings", []):
    tag = "[HIGH]" if item["level"] == "high" else "[WARN]"
    print(f"{tag} [{item['domain']}] {item['path']} ({item['mtime']})")
    print(f"      原因: {item['reason']}")
if not d.get("findings"):
    print("未发现高风险上传目录 PHP 脚本或可疑后门特征。")
PYEOF
}
