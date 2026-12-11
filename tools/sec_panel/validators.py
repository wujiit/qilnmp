#!/usr/bin/env python3
"""Strict input validation, config parsing, and password verification for QILNMP Security Panel."""

import hashlib
import hmac
import ipaddress
import os
import re
import secrets
from typing import Any, Dict, List, Optional, Tuple

_RATE_RE = re.compile(r"^[1-9][0-9]*r/[sm]$")
_LOGPATH_RE = re.compile(r"^/[A-Za-z0-9_./*-]+\.log$")
_SENSITIVE_PATH_RE = re.compile(r"^/[A-Za-z0-9_./-]*$")
_TAMPER_DIR_RE = re.compile(r"^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$")
_DOMAIN_RE = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$")
_HEADER_RE = re.compile(r"^[A-Za-z0-9-]+$")
_ENTRY_PATH_RE = re.compile(r"^/qsec_[A-Za-z0-9]{8,32}$")
_RULE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{1,30}$")

_ALLOWED_PROVIDERS = {"cloudflare", "edgeone", "aliyun", "tencent", "custom", "compat", "direct", "off"}
_ALLOWED_BAN_MODES = {"auto", "firewall", "nginx", "both"}
_ALLOWED_RULE_METHODS = {"ALL", "GET", "POST"}
_WAF_PATTERN_RE = re.compile(r"^[A-Za-z0-9_.:/+ -]{2,80}$")


class ValidationError(ValueError):
    """Raised when user-supplied input fails strict whitelist validation."""


def parse_shell_kv_file(path: str) -> Dict[str, str]:
    """Read simple KEY='VALUE' lines from a QILNMP config file without executing shell."""
    result: Dict[str, str] = {}
    if not path or not os.path.isfile(path):
        return result
    with open(path, "r", encoding="utf-8", errors="replace") as fp:
        for raw_line in fp:
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and ((val[0] == "'" and val[-1] == "'") or (val[0] == '"' and val[-1] == '"')):
                val = val[1:-1]
            result[key] = val
    return result


def verify_pbkdf2_password(raw_password: str, stored_hash: str) -> bool:
    """Verify pbkdf2_sha256$<iters>$<salt_hex>$<hash_hex> in constant time."""
    if not raw_password or not stored_hash:
        return False
    parts = stored_hash.split("$")
    if len(parts) != 4 or parts[0] != "pbkdf2_sha256":
        return False
    try:
        iters = int(parts[1])
        salt = bytes.fromhex(parts[2])
        expected = bytes.fromhex(parts[3])
    except ValueError:
        return False
    if iters < 10000 or len(salt) < 8:
        return False
    derived = hashlib.pbkdf2_hmac("sha256", raw_password.encode("utf-8"), salt, iters)
    return hmac.compare_digest(derived, expected)


def hash_pbkdf2_password(raw_password: str) -> str:
    """Generate pbkdf2_sha256$200000$<salt_hex>$<hash_hex>."""
    salt = secrets.token_bytes(16)
    iters = 200000
    dk = hashlib.pbkdf2_hmac("sha256", raw_password.encode("utf-8"), salt, iters)
    return f"pbkdf2_sha256${iters}${salt.hex()}${dk.hex()}"


def generate_entry_path() -> str:
    alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    return "/qsec_" + "".join(secrets.choice(alphabet) for _ in range(12))


def validate_int_range(val, min_v: int, max_v: int, field: str) -> int:
    try:
        iv = int(val)
    except (TypeError, ValueError):
        raise ValidationError(f"{field} 必须是整数")
    if isinstance(val, bool) or iv < min_v or iv > max_v:
        raise ValidationError(f"{field} 必须在 {min_v} 到 {max_v} 之间")
    return iv


def validate_bantime(val) -> int:
    try:
        iv = int(val)
    except (TypeError, ValueError):
        raise ValidationError("bantime 必须是整数")
    if isinstance(val, bool):
        raise ValidationError("bantime 参数类型无效")
    if iv == -1 or (10 <= iv <= 31536000):
        return iv
    raise ValidationError("bantime 必须为 -1（永久）或 10 到 31536000 秒")


def validate_rate(val: str, field: str = "rate") -> str:
    if not isinstance(val, str) or not _RATE_RE.match(val.strip()):
        raise ValidationError(f"{field} 格式无效，示例：15r/s 或 60r/m")
    return val.strip()


def validate_ip(val: str, field: str = "ip") -> str:
    if not isinstance(val, str):
        raise ValidationError(f"{field} 必须是字符串")
    token = val.strip()
    try:
        return str(ipaddress.ip_address(token))
    except ValueError:
        raise ValidationError(f"无效的 IP 地址: {token}")


def validate_ip_or_cidr(val: str, field: str = "ip") -> str:
    if not isinstance(val, str):
        raise ValidationError(f"{field} 必须是字符串")
    token = val.strip()
    try:
        if "/" in token:
            ipaddress.ip_network(token, strict=False)
        else:
            ipaddress.ip_address(token)
    except ValueError:
        raise ValidationError(f"无效的 IP 或网段格式: {token}")
    return token


def validate_ban_cidr(val: Any) -> str:
    """Normalize and validate an IPv4/IPv6 CIDR block for manual range banning."""
    if not isinstance(val, str):
        raise ValidationError("IP 网段格式无效")
    raw = val.strip()
    if not raw:
        raise ValidationError("请输入要封禁的 IP 网段（如 185.220.101.0/24 或 185.220.101.x）")

    m3 = re.match(r"^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.[xX*]$", raw)
    m2 = re.match(r"^(\d{1,3})\.(\d{1,3})\.[xX*]\.[xX*]$", raw)
    if m3:
        candidate = f"{m3.group(1)}.{m3.group(2)}.{m3.group(3)}.0/24"
    elif m2:
        candidate = f"{m2.group(1)}.{m2.group(2)}.0.0/16"
    else:
        candidate = raw

    try:
        net = ipaddress.ip_network(candidate, strict=False)
    except ValueError:
        raise ValidationError(f"无效的 IP 网段格式: {raw}")

    if net.is_loopback or net.is_unspecified or net.is_multicast or net.is_link_local:
        raise ValidationError(f"禁止封禁环回或系统保留网段: {net}")
    if net.version == 4 and net.prefixlen < 16:
        raise ValidationError(f"为防止误封过宽范围，IPv4 封禁网段最小前缀为 /16（当前 /{net.prefixlen}）")
    if net.version == 6 and net.prefixlen < 32:
        raise ValidationError(f"为防止误封过宽范围，IPv6 封禁网段最小前缀为 /32（当前 /{net.prefixlen}）")
    return str(net)


def validate_cidr_note(val: Any) -> str:
    if val is None:
        return ""
    cleaned = re.sub(r"[|;'\"\\`$\r\n]+", "", str(val)).strip()
    return cleaned[:40]


def validate_ignoreip_list(raw) -> str:
    if isinstance(raw, list):
        tokens = [str(x).strip() for x in raw if str(x).strip()]
    elif isinstance(raw, str):
        tokens = [x for x in re.split(r"[,;\s]+", raw.strip()) if x]
    else:
        raise ValidationError("白名单格式无效")
    deduped: List[str] = []
    seen = set()
    for t in tokens:
        norm = validate_ip_or_cidr(t, "ignoreip")
        if norm not in seen:
            seen.add(norm)
            deduped.append(norm)
    if not deduped:
        deduped = ["127.0.0.1/8"]
    return " ".join(deduped)


def validate_logpath(raw) -> str:
    if isinstance(raw, list):
        tokens = [str(x).strip() for x in raw if str(x).strip()]
    elif isinstance(raw, str):
        tokens = [x for x in re.split(r"[,;\s]+", raw.strip()) if x]
    else:
        raise ValidationError("日志路径格式无效")
    if not tokens:
        raise ValidationError("监控日志路径不能为空")
    deduped: List[str] = []
    seen = set()
    for t in tokens:
        if ".." in t or not _LOGPATH_RE.match(t):
            raise ValidationError(f"非法日志路径（必须以 / 开头、.log 结尾且不含 ..）: {t}")
        if t not in seen:
            seen.add(t)
            deduped.append(t)
    return " ".join(deduped)


def validate_sensitive_paths(raw) -> str:
    if raw is None or raw == "":
        return ""
    if isinstance(raw, list):
        tokens = [str(x).strip() for x in raw if str(x).strip()]
    elif isinstance(raw, str):
        tokens = [x for x in re.split(r"[,;\s]+", raw.strip()) if x]
    else:
        raise ValidationError("高敏路径格式无效")
    deduped: List[str] = []
    seen = set()
    for t in tokens:
        if ".." in t or not _SENSITIVE_PATH_RE.match(t):
            raise ValidationError(f"非法 URI 路径（必须以 / 开头，仅允许字母数字与 _./-）: {t}")
        if t not in seen:
            seen.add(t)
            deduped.append(t)
    return ",".join(deduped)


def validate_tamper_dirs(raw) -> str:
    if isinstance(raw, list):
        tokens = [str(x).strip() for x in raw if str(x).strip()]
    elif isinstance(raw, str):
        tokens = [x for x in re.split(r"[,;\s]+", raw.strip()) if x]
    else:
        raise ValidationError("隔离目录列表格式无效")
    deduped: List[str] = []
    seen = set()
    for t in tokens:
        cleaned = t.strip("/")
        if not cleaned:
            continue
        if ".." in cleaned or not _TAMPER_DIR_RE.match(cleaned):
            raise ValidationError(f"非法隔离目录名称: {t}")
        if cleaned not in seen:
            seen.add(cleaned)
            deduped.append(cleaned)
    if not deduped:
        raise ValidationError("至少需要保留一个防篡改隔离目录")
    return ",".join(deduped)


def validate_domain(val: str) -> str:
    if not isinstance(val, str):
        raise ValidationError("域名格式无效")
    d = val.strip()
    if not d or ".." in d or len(d) > 253 or not _DOMAIN_RE.match(d):
        raise ValidationError(f"非法域名: {val}")
    return d


def validate_realip_params(scope: str, provider: str, header: Optional[str], ips: Optional[str]) -> Tuple[str, str, str, str]:
    if not isinstance(scope, str) or not scope.strip():
        raise ValidationError("作用域不能为空")
    s = scope.strip()
    if s != "global":
        s = validate_domain(s)

    if not isinstance(provider, str) or provider.strip() not in _ALLOWED_PROVIDERS:
        raise ValidationError(f"不支持的 CDN 类型: {provider}")
    p = provider.strip()

    h = ""
    if header is not None and str(header).strip():
        h = str(header).strip()
        if not _HEADER_RE.match(h):
            raise ValidationError(f"非法的请求头名称: {h}")

    c = ""
    if ips is not None and str(ips).strip():
        raw_tokens = [x for x in re.split(r"[,;\s]+", str(ips).strip()) if x]
        valid_tokens = [validate_ip_or_cidr(t, "cidrs") for t in raw_tokens]
        c = ",".join(dict.fromkeys(valid_tokens))
    elif p == "custom":
        raise ValidationError("自定义 CDN/反代模式必须提供至少一个可信回源 IP 或网段")

    return s, p, h, c


def validate_ban_mode(mode: str) -> str:
    if not isinstance(mode, str) or mode.strip() not in _ALLOWED_BAN_MODES:
        raise ValidationError("ban_mode 仅支持 auto/firewall/nginx/both")
    return mode.strip()


def validate_password_strength(pw: str) -> str:
    if not isinstance(pw, str) or len(pw) < 10 or len(pw) > 128:
        raise ValidationError("密码长度需在 10 到 128 位之间")
    if any(ch in pw for ch in ("\n", "\r", "\x00", "'")):
        raise ValidationError("密码包含不支持的控制字符或单引号")
    return pw


def validate_entry_path(path: str) -> str:
    if not isinstance(path, str) or not _ENTRY_PATH_RE.match(path.strip()):
        raise ValidationError("安全入口路径格式无效")
    return path.strip()


def validate_rule_id(val: str) -> str:
    if not isinstance(val, str):
        raise ValidationError("规则 ID 格式无效")
    rid = val.strip().lower()
    if not _RULE_ID_RE.match(rid) or rid in ("nginx-cc", "panel-auth"):
        raise ValidationError("规则 ID 仅支持 2-31 位小写字母、数字、- 或 _")
    return rid


def validate_rule_name(val: str) -> str:
    if not isinstance(val, str):
        raise ValidationError("规则名称无效")
    cleaned = re.sub(r"[\r\n'\"\\`$]", "", val).strip()
    if not cleaned or len(cleaned) > 48:
        raise ValidationError("规则名称长度需在 1 到 48 个字符之间")
    return cleaned


def validate_rule_status(raw) -> str:
    if raw is None or str(raw).strip() == "" or str(raw).strip().upper() == "ANY":
        return "ANY"
    tokens = [x.strip() for x in re.split(r"[,;\s]+", str(raw).strip()) if x.strip()]
    if not tokens:
        return "ANY"
    deduped: List[str] = []
    seen = set()
    for t in tokens:
        if not re.match(r"^[1-5][0-9]{2}$", t):
            raise ValidationError(f"无效的 HTTP 状态码: {t}（示例：403,404 或 ANY）")
        if t not in seen:
            seen.add(t)
            deduped.append(t)
    return ",".join(deduped)


def validate_custom_rule(body: Dict) -> Dict:
    rid = validate_rule_id(body.get("id"))
    name = validate_rule_name(body.get("name"))
    enabled = "1" if body.get("enabled", True) else "0"
    logpath = validate_logpath(body.get("logpath"))
    raw_paths = body.get("paths")
    if isinstance(raw_paths, list):
        raw_tokens = [str(x).strip() for x in raw_paths if str(x).strip()]
        raw_joined = ",".join(raw_tokens)
    else:
        raw_joined = str(raw_paths or "").strip()

    if raw_joined.upper() in ("", "*", "ALL", "ANY"):
        paths = "*"
    else:
        paths = validate_sensitive_paths(raw_paths)
        if not paths:
            paths = "*"
        elif len(paths.split(",")) > 20:
            raise ValidationError("单条规则最多支持 20 个 URI 路径")
    method = str(body.get("method") or "ALL").strip().upper()
    if method not in _ALLOWED_RULE_METHODS:
        raise ValidationError("请求方法仅支持 ALL、GET 或 POST")
    status_codes = validate_rule_status(body.get("status"))
    findtime = validate_int_range(body.get("findtime", 60), 5, 86400, "findtime")
    maxretry = validate_int_range(body.get("maxretry", 5), 1, 10000, "maxretry")
    bantime = validate_bantime(body.get("bantime", 3600))
    ignore_bots = "1" if body.get("ignore_bots", True) else "0"
    ban_mode = validate_ban_mode(str(body.get("ban_mode") or "auto"))
    referer_mode = str(body.get("referer_mode") or "any").strip().lower()
    if referer_mode not in ("any", "empty", "match", "exclude"):
        raise ValidationError("Referer 条件仅支持 any、empty、match 或 exclude")
    referer_patterns = validate_waf_pattern_list(body.get("referer_patterns") or "", "Referer 关键词")
    if referer_mode in ("match", "exclude") and not referer_patterns:
        raise ValidationError("选择匹配或排除 Referer 关键词时，请填写至少一条 Referer 关键词")
    ua_patterns = validate_waf_pattern_list(body.get("ua_patterns") or "", "User-Agent 关键词")
    exclude_paths = validate_sensitive_paths(body.get("exclude_paths") or "")
    if exclude_paths and len(exclude_paths.split(",")) > 20:
        raise ValidationError("单条规则最多支持 20 个豁免 URI 路径")
    return {
        "id": rid,
        "name": name,
        "enabled": enabled,
        "logpath": logpath,
        "paths": paths,
        "method": method,
        "status": status_codes,
        "findtime": findtime,
        "maxretry": maxretry,
        "bantime": bantime,
        "ignore_bots": ignore_bots,
        "ban_mode": ban_mode,
        "referer_mode": referer_mode,
        "referer_patterns": referer_patterns,
        "ua_patterns": ua_patterns,
        "exclude_paths": exclude_paths,
    }


def validate_waf_pattern_list(raw: Any, label: str) -> str:
    """Validate custom UA or Referer keyword tokens for safe Nginx map regex generation."""
    if raw is None:
        return ""
    if isinstance(raw, list):
        tokens = [str(x).strip() for x in raw]
    else:
        tokens = [x.strip() for x in re.split(r"[,\r\n]+", str(raw))]
    cleaned: List[str] = []
    for tok in tokens:
        if not tok:
            continue
        if len(tok) < 2 or len(tok) > 80:
            raise ValidationError(f"{label} 单条特征长度需在 2-80 字符之间: {tok}")
        if not _WAF_PATTERN_RE.match(tok):
            raise ValidationError(
                f"{label} 仅支持字母、数字、空格及 _ . : / + - 字符（禁止引号、分号、$、反斜杠）: {tok}"
            )
        cleaned.append(tok)
    deduped = list(dict.fromkeys(cleaned))
    if len(deduped) > 50:
        raise ValidationError(f"{label} 最多支持 50 条特征")
    return ",".join(deduped)


def validate_waf_settings(body: Dict) -> Dict:
    """Validate lightweight Nginx WAF settings payload."""
    if not isinstance(body, dict):
        raise ValidationError("WAF 配置必须是 JSON 对象")

    def _b(val, default: bool = True) -> str:
        if val is None:
            return "1" if default else "0"
        if isinstance(val, bool):
            return "1" if val else "0"
        s = str(val).strip().lower()
        if s in ("1", "true", "yes", "on", "enabled"):
            return "1"
        if s in ("0", "false", "no", "off", "disabled"):
            return "0"
        raise ValidationError(f"无效的布尔开关值: {val}")

    mode = str(body.get("mode") or "observe").strip().lower()
    if mode not in ("observe", "block"):
        raise ValidationError("WAF 模式仅支持 observe 或 block")

    exclude_paths = ""
    raw_ex = body.get("exclude_paths")
    if raw_ex is not None and str(raw_ex).strip():
        exclude_paths = validate_sensitive_paths(str(raw_ex))

    exempt_sites = ""
    raw_sites = body.get("exempt_sites")
    if raw_sites is not None:
        if isinstance(raw_sites, list):
            tokens = [str(x).strip() for x in raw_sites if str(x).strip()]
        else:
            tokens = [x.strip() for x in re.split(r"[,;\s]+", str(raw_sites).strip()) if x.strip()]
        cleaned_sites = [validate_domain(tok) for tok in tokens]
        exempt_sites = ",".join(dict.fromkeys(cleaned_sites))

    return {
        "mode": mode,
        "probes": _b(body.get("probes"), True),
        "scanners": _b(body.get("scanners"), True),
        "injection": _b(body.get("injection"), True),
        "headers": _b(body.get("headers"), True),
        "block_empty_ua": _b(body.get("block_empty_ua"), False),
        "xmlrpc": _b(body.get("xmlrpc"), False),
        "wp_enum": _b(body.get("wp_enum"), False),
        "custom_uas": validate_waf_pattern_list(body.get("custom_uas"), "自定义屏蔽 UA"),
        "custom_referers": validate_waf_pattern_list(body.get("custom_referers"), "自定义屏蔽 Referer"),
        "exclude_paths": exclude_paths,
        "exempt_sites": exempt_sites,
        "f2b_enabled": _b(body.get("f2b_enabled"), True),
        "findtime": validate_int_range(body.get("findtime", 60), 5, 86400, "findtime"),
        "maxretry": validate_int_range(body.get("maxretry", 3), 1, 10000, "maxretry"),
        "bantime": validate_bantime(body.get("bantime", 3600)),
        "ban_mode": validate_ban_mode(str(body.get("ban_mode") or "auto")),
    }
