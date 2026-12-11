#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 轻量级 Nginx 规则防护与 Fail2ban 联动模块
#          覆盖：敏感文件探针、恶意扫描器 UA/方法、URL/Query 注入特征、安全响应头
#          支持观察模式 (仅记录不拦截)、路径排除与按站点豁免，不重编 Nginx

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_WAF_CONF=${QILNMP_WAF_CONF:-${QILNMP_SECURITY_ROOT}/waf.conf}
QILNMP_WAF_BACKUP_ROOT="${QILNMP_SECURITY_ROOT}/waf_backups"
QILNMP_WAF_JAIL_NAME="qilnmp-nginx-waf"

QILNMP_waf_log_file() {
  echo "${wwwlogs_dir:-/data/wwwlogs}/qilnmp_waf.log"
}

QILNMP_waf_http_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-waf-http.conf"
}

QILNMP_waf_server_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-waf-server.conf"
}

QILNMP_waf_jail_file() {
  echo "/etc/fail2ban/jail.d/${QILNMP_WAF_JAIL_NAME}.conf"
}

QILNMP_waf_filter_file() {
  echo "/etc/fail2ban/filter.d/${QILNMP_WAF_JAIL_NAME}.conf"
}

QILNMP_waf_load_defaults() {
  WAF_ENABLED="${WAF_ENABLED:-0}"
  WAF_MODE="${WAF_MODE:-observe}"
  WAF_RULE_PROBES="${WAF_RULE_PROBES:-1}"
  WAF_RULE_SCANNERS="${WAF_RULE_SCANNERS:-1}"
  WAF_RULE_INJECTION="${WAF_RULE_INJECTION:-1}"
  WAF_RULE_HEADERS="${WAF_RULE_HEADERS:-1}"
  WAF_BLOCK_EMPTY_UA="${WAF_BLOCK_EMPTY_UA:-0}"
  WAF_RULE_XMLRPC="${WAF_RULE_XMLRPC:-0}"
  WAF_RULE_WP_ENUM="${WAF_RULE_WP_ENUM:-0}"
  WAF_CUSTOM_UAS="${WAF_CUSTOM_UAS:-}"
  WAF_CUSTOM_REFERERS="${WAF_CUSTOM_REFERERS:-}"
  if [ -z "${WAF_EXCLUDE_PATHS+x}" ]; then
    WAF_EXCLUDE_PATHS="/wp-admin/,/wp-json/"
  fi
  WAF_EXEMPT_SITES="${WAF_EXEMPT_SITES:-}"
  WAF_F2B_ENABLED="${WAF_F2B_ENABLED:-1}"
  WAF_FINDTIME="${WAF_FINDTIME:-60}"
  WAF_MAXRETRY="${WAF_MAXRETRY:-3}"
  WAF_BANTIME="${WAF_BANTIME:-3600}"
  WAF_BAN_MODE="${WAF_BAN_MODE:-auto}"

  if [ -r "${QILNMP_WAF_CONF}" ]; then
    . "${QILNMP_WAF_CONF}"
  fi
}

QILNMP_waf_load_defaults

QILNMP_waf_validate_bool() {
  local val="$1"
  local name="${2:-flag}"
  case "${val}" in
    1|true|yes|on|enabled) echo "1" ;;
    0|false|no|off|disabled) echo "0" ;;
    *)
      echo "${CFAILURE}Error: ${name} must be 0 or 1: ${val}${CEND}" >&2
      return 1
      ;;
  esac
}

QILNMP_waf_validate_mode() {
  local mode="${1,,}"
  case "${mode}" in
    observe|block) echo "${mode}" ;;
    *)
      echo "${CFAILURE}Error: WAF mode must be observe or block: ${mode}${CEND}" >&2
      return 1
      ;;
  esac
}

QILNMP_waf_validate_exempt_sites() {
  local raw="$1"
  local normalized token
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ')
  for token in ${normalized}; do
    [ -z "${token}" ] && continue
    if [[ ! "${token}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,126}[A-Za-z0-9]$ ]] && [[ ! "${token}" =~ ^[A-Za-z0-9]$ ]]; then
      echo "${CFAILURE}Error: invalid exempt domain name: ${token}${CEND}" >&2
      return 1
    fi
    list+=("${token,,}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    echo ""
    return 0
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_waf_validate_pattern_list() {
  local raw="$1"
  local label="${2:-pattern}"
  local list=()
  local line token

  while IFS= read -r line; do
    token=$(printf '%s' "${line}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [ -z "${token}" ] && continue
    if [ "${#token}" -lt 2 ] || [ "${#token}" -gt 80 ]; then
      echo "${CFAILURE}Error: ${label} token length must be 2-80 chars: ${token}${CEND}" >&2
      return 1
    fi
    if [[ ! "${token}" =~ ^[A-Za-z0-9_.:/+\ -]+$ ]]; then
      echo "${CFAILURE}Error: ${label} contains unsupported characters: ${token}${CEND}" >&2
      return 1
    fi
    list+=("${token}")
    if [ ${#list[@]} -gt 50 ]; then
      echo "${CFAILURE}Error: too many ${label} entries (max 50)${CEND}" >&2
      return 1
    fi
  done < <(printf '%s\n' "${raw}" | tr ',\r\n' '\n\n\n')

  if [ ${#list[@]} -eq 0 ]; then
    echo ""
    return 0
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_waf_build_regex_map_lines() {
  local csv="$1"
  local label="$2"
  [ -z "${csv}" ] && return 0

  local old_ifs="${IFS}"
  local token esc_tok
  local group=()
  local out=""
  IFS=','
  for token in ${csv}; do
    [ -z "${token}" ] && continue
    esc_tok=$(printf '%s' "${token}" | sed -e 's/[.[\*^$+?(){}|/]/\\&/g')
    group+=("${esc_tok}")
    if [ ${#group[@]} -ge 10 ]; then
      local joined
      joined=$(IFS='|'; echo "${group[*]}")
      out="${out}  \"~*(${joined})\" \"${label}\";"$'\n'
      group=()
    fi
  done
  IFS="${old_ifs}"
  if [ ${#group[@]} -gt 0 ]; then
    local joined
    joined=$(IFS='|'; echo "${group[*]}")
    out="${out}  \"~*(${joined})\" \"${label}\";"$'\n'
  fi
  printf '%s' "${out}"
}

QILNMP_waf_save_conf() {
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  cat > "${QILNMP_WAF_CONF}" << EOF
# Managed by QILNMP waf_security.sh. Do not edit manually.
WAF_ENABLED='${WAF_ENABLED}'
WAF_MODE='${WAF_MODE}'
WAF_RULE_PROBES='${WAF_RULE_PROBES}'
WAF_RULE_SCANNERS='${WAF_RULE_SCANNERS}'
WAF_RULE_INJECTION='${WAF_RULE_INJECTION}'
WAF_RULE_HEADERS='${WAF_RULE_HEADERS}'
WAF_BLOCK_EMPTY_UA='${WAF_BLOCK_EMPTY_UA}'
WAF_RULE_XMLRPC='${WAF_RULE_XMLRPC}'
WAF_RULE_WP_ENUM='${WAF_RULE_WP_ENUM}'
WAF_CUSTOM_UAS='${WAF_CUSTOM_UAS}'
WAF_CUSTOM_REFERERS='${WAF_CUSTOM_REFERERS}'
WAF_EXCLUDE_PATHS='${WAF_EXCLUDE_PATHS}'
WAF_EXEMPT_SITES='${WAF_EXEMPT_SITES}'
WAF_F2B_ENABLED='${WAF_F2B_ENABLED}'
WAF_FINDTIME='${WAF_FINDTIME}'
WAF_MAXRETRY='${WAF_MAXRETRY}'
WAF_BANTIME='${WAF_BANTIME}'
WAF_BAN_MODE='${WAF_BAN_MODE}'
EOF
  chmod 600 "${QILNMP_WAF_CONF}" 2>/dev/null || true
}

QILNMP_waf_validate_all() {
  WAF_ENABLED=$(QILNMP_waf_validate_bool "${WAF_ENABLED}" "WAF_ENABLED") || return 1
  WAF_MODE=$(QILNMP_waf_validate_mode "${WAF_MODE}") || return 1
  WAF_RULE_PROBES=$(QILNMP_waf_validate_bool "${WAF_RULE_PROBES}" "WAF_RULE_PROBES") || return 1
  WAF_RULE_SCANNERS=$(QILNMP_waf_validate_bool "${WAF_RULE_SCANNERS}" "WAF_RULE_SCANNERS") || return 1
  WAF_RULE_INJECTION=$(QILNMP_waf_validate_bool "${WAF_RULE_INJECTION}" "WAF_RULE_INJECTION") || return 1
  WAF_RULE_HEADERS=$(QILNMP_waf_validate_bool "${WAF_RULE_HEADERS}" "WAF_RULE_HEADERS") || return 1
  WAF_BLOCK_EMPTY_UA=$(QILNMP_waf_validate_bool "${WAF_BLOCK_EMPTY_UA}" "WAF_BLOCK_EMPTY_UA") || return 1
  WAF_RULE_XMLRPC=$(QILNMP_waf_validate_bool "${WAF_RULE_XMLRPC}" "WAF_RULE_XMLRPC") || return 1
  WAF_RULE_WP_ENUM=$(QILNMP_waf_validate_bool "${WAF_RULE_WP_ENUM}" "WAF_RULE_WP_ENUM") || return 1
  WAF_CUSTOM_UAS=$(QILNMP_waf_validate_pattern_list "${WAF_CUSTOM_UAS}" "WAF_CUSTOM_UAS") || return 1
  WAF_CUSTOM_REFERERS=$(QILNMP_waf_validate_pattern_list "${WAF_CUSTOM_REFERERS}" "WAF_CUSTOM_REFERERS") || return 1
  WAF_EXCLUDE_PATHS=$(QILNMP_security_validate_sensitive_paths "${WAF_EXCLUDE_PATHS}") || return 1
  WAF_EXEMPT_SITES=$(QILNMP_waf_validate_exempt_sites "${WAF_EXEMPT_SITES}") || return 1
  WAF_F2B_ENABLED=$(QILNMP_waf_validate_bool "${WAF_F2B_ENABLED}" "WAF_F2B_ENABLED") || return 1
  QILNMP_security_is_positive_int "${WAF_FINDTIME}" 5 86400 "WAF findtime" || return 1
  QILNMP_security_is_positive_int "${WAF_MAXRETRY}" 1 10000 "WAF maxretry" || return 1
  QILNMP_security_is_valid_bantime "${WAF_BANTIME}" || return 1
  case "${WAF_BAN_MODE}" in
    auto|firewall|nginx|both) ;;
    *)
      echo "${CFAILURE}Error: invalid WAF ban mode: ${WAF_BAN_MODE}${CEND}" >&2
      return 1
      ;;
  esac
}

QILNMP_waf_ensure_nginx_includes() {
  local main_conf vhost_dir
  main_conf=$(QILNMP_security_main_conf)
  vhost_dir="${web_install_dir}/conf/vhost"

  [ -f "${main_conf}" ] || return 1
  command -v python3 >/dev/null 2>&1 || {
    echo "${CFAILURE}Error: python3 is required to safely update Nginx WAF include blocks.${CEND}" >&2
    return 1
  }

  local targets=("${main_conf}")
  if [ -d "${vhost_dir}" ]; then
    local vf
    for vf in "${vhost_dir}"/*.conf; do
      [ -f "${vf}" ] || continue
      targets+=("${vf}")
    done
  fi

  python3 - "${main_conf}" "${targets[@]}" << 'PYEOF'
import os, re, sys

main_conf = os.path.realpath(sys.argv[1])
files = sys.argv[2:]

def normalize_server_waf_block(block_lines):
    # Remove any old QILNMP_WAF_BEGIN..QILNMP_WAF_END block so legacy bottom-placed includes migrate cleanly to top of server {}
    cleaned = []
    skip_waf = False
    for bl in block_lines:
        if "QILNMP_WAF_BEGIN" in bl:
            skip_waf = True
            continue
        if skip_waf:
            if "QILNMP_WAF_END" in bl:
                skip_waf = False
            continue
        cleaned.append(bl)

    if not cleaned:
        return cleaned

    first = cleaned[0]
    indent = re.match(r'^(\s*)', first).group(1)
    waf_block = [
        f"{indent}  # QILNMP_WAF_BEGIN\n",
        f"{indent}  include security/qilnmp-waf-server.conf;\n",
        f"{indent}  # QILNMP_WAF_END\n",
    ]
    # Single-line server { ... } (opened and closed on the same line)
    if len(cleaned) == 1:
        m = re.match(r'^(.*?\bserver\s*\{)([ \t]*)(.*)$', first, re.S)
        if m:
            head, _ws, tail = m.group(1), m.group(2), m.group(3)
            tail_body = tail.rstrip("\r\n")
            eol = "\n"
            return [
                f"{head}{eol}",
                *waf_block,
                f"{indent}  {tail_body.lstrip()}{eol}",
            ]
    return [first, *waf_block, *cleaned[1:]]

def inject_server_includes(raw_text):
    out = []
    lines = raw_text.splitlines(keepends=True)
    brace_depth = 0
    in_server = False
    server_depth = -1
    server_buf = []

    for line in lines:
        stripped = re.sub(r'#.*$', '', line).strip()

        if not in_server and re.search(r'(?:^|\s)server\s*\{', stripped):
            opens = stripped.count('{')
            closes = stripped.count('}')
            next_depth = brace_depth + opens - closes
            if next_depth <= brace_depth:
                # Single-line server { ... }
                out.extend(normalize_server_waf_block([line]))
                brace_depth = next_depth
            else:
                in_server = True
                server_depth = next_depth
                brace_depth = next_depth
                server_buf = [line]
            continue

        opens = stripped.count('{')
        closes = stripped.count('}')
        next_depth = brace_depth + opens - closes

        if in_server:
            server_buf.append(line)
            if next_depth < server_depth:
                out.extend(normalize_server_waf_block(server_buf))
                server_buf = []
                in_server = False
                server_depth = -1
        else:
            out.append(line)

        brace_depth = next_depth

    if server_buf:
        out.extend(server_buf)

    return "".join(out)

for fp in files:
    try:
        with open(fp, "r", encoding="utf-8", errors="replace") as f:
            orig = f.read()
    except OSError:
        continue

    updated = orig
    if os.path.realpath(fp) == main_conf:
        # Must be placed at the top of http {} before any server {} block (including default_server in nginx.conf),
        # otherwise access_log ... qilnmp_waf in qilnmp-waf-server.conf fails nginx -t with unknown log format.
        if "QILNMP_WAF_HTTP_BEGIN" in updated:
            m_srv = re.search(r'(?:^|\s)server\s*\{', updated, re.M)
            m_waf = re.search(r'QILNMP_WAF_HTTP_BEGIN', updated)
            if m_waf and m_srv and m_waf.start() > m_srv.start():
                updated = re.sub(
                    r'^[ \t]*# QILNMP_WAF_HTTP_BEGIN\r?\n[ \t]*include\s+security/qilnmp-waf-http\.conf;\r?\n[ \t]*# QILNMP_WAF_HTTP_END\r?\n?',
                    '',
                    updated,
                    flags=re.M,
                )
        if "QILNMP_WAF_HTTP_BEGIN" not in updated:
            if re.search(r'^[ \t]*http\s*\{[^\n]*\n', updated, re.M):
                updated = re.sub(
                    r'^([ \t]*http\s*\{[^\n]*\n)',
                    r'\1  # QILNMP_WAF_HTTP_BEGIN\n  include security/qilnmp-waf-http.conf;\n  # QILNMP_WAF_HTTP_END\n',
                    updated,
                    count=1,
                    flags=re.M,
                )
            elif re.search(r'^\s*include\s+vhost/\*\.conf;\s*$', updated, re.M):
                updated = re.sub(
                    r'^(\s*)(include\s+vhost/\*\.conf;\s*)$',
                    r'\1# QILNMP_WAF_HTTP_BEGIN\n\1include security/qilnmp-waf-http.conf;\n\1# QILNMP_WAF_HTTP_END\n\1\2',
                    updated,
                    count=1,
                    flags=re.M,
                )

    updated = inject_server_includes(updated)

    if updated != orig:
        with open(fp, "w", encoding="utf-8", newline="\n") as f:
            f.write(updated)
PYEOF
}

QILNMP_waf_render_nginx_confs() {
  local http_conf server_conf waf_log
  http_conf=$(QILNMP_waf_http_conf_file)
  server_conf=$(QILNMP_waf_server_conf_file)
  waf_log=$(QILNMP_waf_log_file)

  mkdir -p "$(dirname "${http_conf}")" "$(dirname "${waf_log}")"

  if [ "${WAF_ENABLED}" != "1" ]; then
    cat > "${http_conf}" << 'EOF'
# QILNMP Lightweight WAF is currently disabled.
EOF
    cat > "${server_conf}" << 'EOF'
# QILNMP Lightweight WAF is currently disabled.
EOF
    return 0
  fi

  touch "${waf_log}" 2>/dev/null || true
  if id -u www >/dev/null 2>&1; then
    chown www:www "${waf_log}" 2>/dev/null || true
  fi
  chmod 644 "${waf_log}" 2>/dev/null || true

  # Build site skip map rules
  local site_rules=""
  if [ -n "${WAF_EXEMPT_SITES}" ]; then
    local old_ifs="${IFS}" dom esc_dom
    IFS=','
    for dom in ${WAF_EXEMPT_SITES}; do
      [ -z "${dom}" ] && continue
      esc_dom="${dom//./\\.}"
      site_rules="${site_rules}  \"~*^${esc_dom}$\" 1;"$'\n'
    done
    IFS="${old_ifs}"
  fi

  # Build URI skip map rules (always exempt /.well-known/ for ACME)
  local uri_rules='  "~*^/\.well-known/" 1;'$'\n'
  if [ -n "${WAF_EXCLUDE_PATHS}" ]; then
    local old_ifs="${IFS}" p esc_p
    IFS=','
    for p in ${WAF_EXCLUDE_PATHS}; do
      [ -z "${p}" ] && continue
      esc_p=$(printf '%s' "${p}" | sed -e 's/[.[\*^$+?(){}|/]/\\&/g')
      uri_rules="${uri_rules}  \"~*^${esc_p}\" 1;"$'\n'
    done
    IFS="${old_ifs}"
  fi

  local probe_rules='  default "";'
  if [ "${WAF_RULE_PROBES}" == "1" ]; then
    probe_rules='  default "";
  "~*^/(\.env|\.git|\.svn|\.hg|\.bzr|\.ht(access|passwd)|\.user\.ini|wp-config\.php(~|\.bak|\.old|\.swp|\.save)|composer\.lock|package-lock\.json|yarn\.lock)(/|\?|$)" "probe";
  "~*\.(bak|sql|swp|swo|old|orig|save|DS_Store)(\?|$)" "probe";'
  fi

  local scanner_ua_rules='  default "";'
  local scanner_method_rules='  default "";'
  if [ "${WAF_RULE_SCANNERS}" == "1" ]; then
    scanner_ua_rules='  default "";
  "~*\b(?:sqlmap|nikto|nmap|masscan|acunetix|netsparker|appscan|nessus|openvas|dirbuster|gobuster|wfuzz|ffuf|zgrab|wpscan|nuclei|havij|pangolin|jbrofuzz|w3af|hydra)\b" "scanner";'
    scanner_method_rules='  default "";
  "~*^(TRACE|TRACK)$" "method";'
  fi

  local inj_rules='  default "";'
  if [ "${WAF_RULE_INJECTION}" == "1" ]; then
    inj_rules='  default "";
  "~*(\.\./|\.\.%2f|%2e%2e/|%2e%2e%2f|\.\.%5c|%2e%2e%5c|/etc/passwd|/etc/shadow|/proc/self/environ|php://(filter|input|expect|data)|expect://|zip://)" "injection";
  "~*(union(\+|%20|\s)+select|benchmark\(|sleep\([0-9]+\)|load_file\(|into(\+|%20|\s)+(out|dump)file|information_schema\.(tables|columns))" "injection";
  "~*(<script|%3cscript|%3c%2fscript|javascript:|vbscript:|onload=|onerror=)" "injection";'
  fi

  local xmlrpc_rules='  default "";'
  if [ "${WAF_RULE_XMLRPC}" == "1" ]; then
    xmlrpc_rules='  default "";
  "~*^/xmlrpc\.php(\?|$)" "xmlrpc";'
  fi

  local wp_enum_rules='  default "";'
  if [ "${WAF_RULE_WP_ENUM}" == "1" ]; then
    wp_enum_rules='  default "";
  "~*^/wp-json/wp/v2/users(/|\?|$)" "wp_enum";
  "~*[?&]author=[0-9]+(&|$)" "wp_enum";'
  fi

  local empty_ua_rules='  default "";'
  if [ "${WAF_BLOCK_EMPTY_UA}" == "1" ]; then
    empty_ua_rules='  default "";
  "" "empty_ua";
  "~*^[[:space:]]*$" "empty_ua";'
  fi

  local custom_ua_rules='  default "";'
  local custom_ua_lines
  custom_ua_lines=$(QILNMP_waf_build_regex_map_lines "${WAF_CUSTOM_UAS}" "custom_ua")
  if [ -n "${custom_ua_lines}" ]; then
    custom_ua_rules="  default \"\";"$'\n'"${custom_ua_lines}"
  fi

  local custom_referer_rules='  default "";'
  local custom_ref_lines
  custom_ref_lines=$(QILNMP_waf_build_regex_map_lines "${WAF_CUSTOM_REFERERS}" "referer")
  if [ -n "${custom_ref_lines}" ]; then
    custom_referer_rules="  default \"\";"$'\n'"${custom_ref_lines}"
  fi

  cat > "${http_conf}" << EOF
# Managed by QILNMP waf_security.sh. Do not edit manually.
log_format qilnmp_waf '\$remote_addr - [\$time_local] "\$request" \$status host="\$host" waf_rule="\$qilnmp_waf_rule" waf_mode="${WAF_MODE}" ua="\$http_user_agent" ref="\$http_referer"';

map \$host \$qilnmp_waf_site_skip {
  default 0;
${site_rules}}

map \$uri \$qilnmp_waf_core_skip {
  default 0;
  "~*^/\.well-known/" 1;
}

map \$uri \$qilnmp_waf_uri_skip {
  default 0;
${uri_rules}}

map \$request_uri \$qilnmp_waf_xmlrpc_hit {
${xmlrpc_rules}
}

map \$request_uri \$qilnmp_waf_wp_enum_hit {
${wp_enum_rules}
}

map \$request_uri \$qilnmp_waf_probe_hit {
${probe_rules}
}

map \$http_user_agent \$qilnmp_waf_scanner_ua {
${scanner_ua_rules}
}

map \$request_method \$qilnmp_waf_scanner_method {
${scanner_method_rules}
}

map \$request_uri \$qilnmp_waf_inj_hit {
${inj_rules}
}

map \$http_user_agent \$qilnmp_waf_empty_ua {
${empty_ua_rules}
}

map \$http_user_agent \$qilnmp_waf_custom_ua {
${custom_ua_rules}
}

map \$http_referer \$qilnmp_waf_custom_referer {
${custom_referer_rules}
}

map "\$qilnmp_waf_site_skip:\$qilnmp_waf_core_skip:\$qilnmp_waf_uri_skip:\$qilnmp_waf_xmlrpc_hit:\$qilnmp_waf_wp_enum_hit:\$qilnmp_waf_probe_hit:\$qilnmp_waf_scanner_ua:\$qilnmp_waf_scanner_method:\$qilnmp_waf_inj_hit:\$qilnmp_waf_empty_ua:\$qilnmp_waf_custom_ua:\$qilnmp_waf_custom_referer" \$qilnmp_waf_rule {
  default "";
  "~^1:" "";
  "~^0:1:" "";
  "~^0:0:[^:]*:xmlrpc" "xmlrpc";
  "~^0:0:[^:]*:[^:]*:wp_enum" "wp_enum";
  "~^0:0:1:" "";
  "~^0:0:0:[^:]*:[^:]*:probe" "probe";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:scanner" "scanner";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:[^:]*:method" "method";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:injection" "injection";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:empty_ua" "empty_ua";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:custom_ua" "custom_ua";
  "~^0:0:0:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:referer" "referer";
}

map \$qilnmp_waf_rule \$qilnmp_waf_trigger {
  default 0;
  "~^.+$" 1;
}
EOF

  local block_directive=""
  if [ "${WAF_MODE}" == "block" ]; then
    block_directive='if ($qilnmp_waf_trigger = 1) { return 403; }'
  else
    block_directive='# Observe mode: matching requests are logged without returning 403.'
  fi

  local headers_directive=""
  if [ "${WAF_RULE_HEADERS}" == "1" ]; then
    headers_directive='add_header X-Content-Type-Options "nosniff" always;
add_header X-Frame-Options "SAMEORIGIN" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;'
  fi

  cat > "${server_conf}" << EOF
# Managed by QILNMP waf_security.sh. Do not edit manually.
access_log ${waf_log} qilnmp_waf if=\$qilnmp_waf_trigger;
${block_directive}
${headers_directive}
EOF
}

QILNMP_waf_write_logrotate() {
  local waf_log
  waf_log=$(QILNMP_waf_log_file)
  if [ -d /etc/logrotate.d ]; then
    cat > /etc/logrotate.d/qilnmp-waf << EOF
${waf_log} {
    daily
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
    sharedscripts
    postrotate
        [ -s /var/run/nginx.pid ] && kill -USR1 \$(cat /var/run/nginx.pid) >/dev/null 2>&1 || true
    endscript
}
EOF
  fi
}

QILNMP_waf_render_fail2ban() {
  local enabled_flag="false"
  local f2b_mode="disabled"
  if [ "${WAF_ENABLED}" == "1" ] && [ "${WAF_MODE}" == "block" ] && [ "${WAF_F2B_ENABLED}" == "1" ]; then
    enabled_flag="true"
    f2b_mode="enabled"
    Ensure_fail2ban_installed || {
      echo "${CFAILURE}Error: fail2ban is not available on this server.${CEND}" >&2
      return 1
    }
  else
    Fail2ban_server_installed || return 0
  fi

  local filter_tpl="${oneinstack_dir}/config/security/fail2ban-qilnmp-waf.filter"
  local jail_tpl="${oneinstack_dir}/config/security/fail2ban-qilnmp-waf.conf.tpl"
  [ -f "${filter_tpl}" ] && [ -f "${jail_tpl}" ] || {
    echo "${CFAILURE}Error: missing Fail2ban WAF templates under config/security/.${CEND}" >&2
    return 1
  }

  local filter_file jail_file waf_log
  filter_file=$(QILNMP_waf_filter_file)
  jail_file=$(QILNMP_waf_jail_file)
  waf_log=$(QILNMP_waf_log_file)

  local resolved_ban_mode="${WAF_BAN_MODE:-auto}"
  if [ "${resolved_ban_mode}" == "auto" ]; then
    if type QILNMP_realip_any_active >/dev/null 2>&1 && QILNMP_realip_any_active; then
      if QILNMP_security_detect_banaction >/dev/null 2>&1; then
        resolved_ban_mode="both"
      else
        resolved_ban_mode="nginx"
      fi
    else
      if QILNMP_security_detect_banaction >/dev/null 2>&1; then
        resolved_ban_mode="firewall"
      else
        resolved_ban_mode="nginx"
      fi
    fi
  fi

  local banaction
  banaction=$(QILNMP_security_resolve_banaction "${f2b_mode}" "${resolved_ban_mode}") || return 1
  QILNMP_security_render_fail2ban_action

  local action_val
  case "${resolved_ban_mode}" in
    nginx) action_val="qilnmp-nginx-ban" ;;
    both) action_val="%(action_)s\n         qilnmp-nginx-ban" ;;
    firewall|*) action_val="%(action_)s" ;;
  esac

  mkdir -p "$(dirname "${filter_file}")" "$(dirname "${jail_file}")"
  cp -f "${filter_tpl}" "${filter_file}"

  awk \
    -v enabled="${enabled_flag}" \
    -v logpath="${waf_log}" \
    -v findtime="${WAF_FINDTIME}" \
    -v maxretry="${WAF_MAXRETRY}" \
    -v bantime="${WAF_BANTIME}" \
    -v ignoreip="${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}" \
    -v banaction="${banaction}" \
    -v action="${action_val}" \
    '{
      gsub("@ENABLED@", enabled);
      gsub("@LOGPATH@", logpath);
      gsub("@FINDTIME@", findtime);
      gsub("@MAXRETRY@", maxretry);
      gsub("@BANTIME@", bantime);
      gsub("@IGNOREIP@", ignoreip);
      gsub("@BANACTION@", banaction);
      gsub("@ACTION@", action);
      print;
    }' "${jail_tpl}" > "${jail_file}"

  if ! Test_fail2ban_config; then
    echo "${CFAILURE}Error: Fail2ban config test failed for qilnmp-nginx-waf.${CEND}" >&2
    return 1
  fi
  Restart_fail2ban_service >/dev/null 2>&1 || true
}

QILNMP_waf_rollback_nginx() {
  local backup_dir="$1"
  local main_conf="$2"
  local http_conf="$3"
  local server_conf="$4"
  local vhost_dir="$5"
  local logrotate_file="/etc/logrotate.d/qilnmp-waf"

  [ -f "${backup_dir}/nginx.conf" ] && cp -a "${backup_dir}/nginx.conf" "${main_conf}"
  [ -f "${backup_dir}/qilnmp-waf-http.conf" ] && cp -a "${backup_dir}/qilnmp-waf-http.conf" "${http_conf}" || rm -f "${http_conf}"
  [ -f "${backup_dir}/qilnmp-waf-server.conf" ] && cp -a "${backup_dir}/qilnmp-waf-server.conf" "${server_conf}" || rm -f "${server_conf}"
  [ -f "${backup_dir}/qilnmp-waf.logrotate" ] && cp -a "${backup_dir}/qilnmp-waf.logrotate" "${logrotate_file}" || rm -f "${logrotate_file}"
  if [ -d "${backup_dir}/vhost" ] && [ -d "${vhost_dir}" ]; then
    local bvf
    for bvf in "${backup_dir}/vhost"/*.conf; do
      [ -f "${bvf}" ] && cp -a "${bvf}" "${vhost_dir}/$(basename "${bvf}")"
    done
  fi
}

QILNMP_waf_apply() {
  QILNMP_security_require_nginx || return 1
  QILNMP_waf_validate_all || return 1

  local backup_dir vhost_dir
  backup_dir="${QILNMP_WAF_BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "${backup_dir}" "${backup_dir}/vhost"
  local main_conf http_conf server_conf jail_file filter_file
  main_conf=$(QILNMP_security_main_conf)
  http_conf=$(QILNMP_waf_http_conf_file)
  server_conf=$(QILNMP_waf_server_conf_file)
  jail_file=$(QILNMP_waf_jail_file)
  filter_file=$(QILNMP_waf_filter_file)
  vhost_dir="${web_install_dir}/conf/vhost"

  [ -f "${main_conf}" ] && cp -a "${main_conf}" "${backup_dir}/nginx.conf"
  [ -f "${http_conf}" ] && cp -a "${http_conf}" "${backup_dir}/qilnmp-waf-http.conf"
  [ -f "${server_conf}" ] && cp -a "${server_conf}" "${backup_dir}/qilnmp-waf-server.conf"
  [ -f "${jail_file}" ] && cp -a "${jail_file}" "${backup_dir}/qilnmp-nginx-waf.jail"
  [ -f "${filter_file}" ] && cp -a "${filter_file}" "${backup_dir}/qilnmp-nginx-waf.filter"
  [ -f "/etc/logrotate.d/qilnmp-waf" ] && cp -a "/etc/logrotate.d/qilnmp-waf" "${backup_dir}/qilnmp-waf.logrotate"
  if [ -d "${vhost_dir}" ]; then
    local vf
    for vf in "${vhost_dir}"/*.conf; do
      [ -f "${vf}" ] && cp -a "${vf}" "${backup_dir}/vhost/$(basename "${vf}")"
    done
  fi

  if [ "${WAF_ENABLED}" == "1" ]; then
    QILNMP_waf_ensure_nginx_includes || {
      QILNMP_waf_rollback_nginx "${backup_dir}" "${main_conf}" "${http_conf}" "${server_conf}" "${vhost_dir}"
      return 1
    }
    if [ "${WAF_MODE}" == "block" ] && [ "${WAF_F2B_ENABLED}" == "1" ]; then
      QILNMP_security_ensure_ban_ips_include || {
        QILNMP_waf_rollback_nginx "${backup_dir}" "${main_conf}" "${http_conf}" "${server_conf}" "${vhost_dir}"
        return 1
      }
    fi
    QILNMP_waf_write_logrotate
  fi
  QILNMP_waf_render_nginx_confs || {
    QILNMP_waf_rollback_nginx "${backup_dir}" "${main_conf}" "${http_conf}" "${server_conf}" "${vhost_dir}"
    return 1
  }

  local nginx_test_out=""
  if ! nginx_test_out=$("${web_install_dir}/sbin/nginx" -t 2>&1); then
    QILNMP_waf_rollback_nginx "${backup_dir}" "${main_conf}" "${http_conf}" "${server_conf}" "${vhost_dir}"
    echo "${CFAILURE}Error: nginx -t failed while applying WAF rules; configuration rolled back.${CEND}" >&2
    [ -n "${nginx_test_out}" ] && printf '%s\n' "${nginx_test_out}" >&2
    return 1
  fi

  QILNMP_security_reload_nginx >/dev/null 2>&1 || true
  if ! QILNMP_waf_render_fail2ban; then
    [ -f "${backup_dir}/qilnmp-nginx-waf.jail" ] && cp -a "${backup_dir}/qilnmp-nginx-waf.jail" "${jail_file}" || rm -f "${jail_file}"
    [ -f "${backup_dir}/qilnmp-nginx-waf.filter" ] && cp -a "${backup_dir}/qilnmp-nginx-waf.filter" "${filter_file}" || rm -f "${filter_file}"
    QILNMP_waf_rollback_nginx "${backup_dir}" "${main_conf}" "${http_conf}" "${server_conf}" "${vhost_dir}"
    QILNMP_security_reload_nginx >/dev/null 2>&1 || true
    return 1
  fi
  QILNMP_waf_save_conf
}

QILNMP_waf_summary() {
  QILNMP_waf_load_defaults
  if [ "${WAF_ENABLED}" == "1" ]; then
    if [ "${WAF_MODE}" == "block" ]; then
      echo "已开启 (403拦截 | 探针:${WAF_RULE_PROBES} 扫描:${WAF_RULE_SCANNERS} 注入:${WAF_RULE_INJECTION} 响应头:${WAF_RULE_HEADERS})"
    else
      echo "已开启 (仅观察记录，不拦截 | 探针:${WAF_RULE_PROBES} 扫描:${WAF_RULE_SCANNERS} 注入:${WAF_RULE_INJECTION})"
    fi
  else
    echo "未启用"
  fi
}

QILNMP_waf_interactive_menu() {
  while :; do
    QILNMP_waf_load_defaults
    echo
    echo "-----------------------------------------------------------------------"
    echo "${CMSG}【轻量 Nginx 规则防护 (无需重编 Nginx)】${CEND}"
    echo "  当前状态     : $([ "${WAF_ENABLED}" == "1" ] && echo "${CGREEN}已启用 (${WAF_MODE})${CEND}" || echo "${CYELLOW}未启用${CEND}")"
    echo "  拦截模块     : 敏感探针(${WAF_RULE_PROBES}) | 扫描器/方法(${WAF_RULE_SCANNERS}) | URL注入(${WAF_RULE_INJECTION}) | 安全头(${WAF_RULE_HEADERS}) | 空UA(${WAF_BLOCK_EMPTY_UA}) | XMLRPC(${WAF_RULE_XMLRPC}) | WP枚举(${WAF_RULE_WP_ENUM})"
    echo "  自定义UA     : ${WAF_CUSTOM_UAS:-无}"
    echo "  自定义Referer: ${WAF_CUSTOM_REFERERS:-无}"
    echo "  排除路径     : ${WAF_EXCLUDE_PATHS:-无}"
    echo "  免检站点     : ${WAF_EXEMPT_SITES:-无}"
    echo "  Fail2ban联动 : $([ "${WAF_F2B_ENABLED}" == "1" ] && echo "启用 (${WAF_FINDTIME}s 内命中 ${WAF_MAXRETRY} 次拉黑 ${WAF_BANTIME}s)" || echo "关闭")"
    echo "-----------------------------------------------------------------------"
    echo "  1. 一键开启 / 切换观察或拦截模式"
    echo "  2. 配置排除路径 (如 /wp-admin/,/wp-json/)"
    echo "  3. 配置免检站点 (逗号分隔域名)"
    echo "  4. 查看最近轻量 WAF 命中与观察日志"
    echo "  5. 关闭轻量 WAF 防护"
    echo "  q. 返回主菜单"
    read -e -p "请选择 [1-5 / q]: " w_choice
    case "${w_choice}" in
      1)
        echo "  a. 观察模式 (仅写入 ${wwwlogs_dir}/qilnmp_waf.log，不返回 403，推荐先试跑)"
        echo "  b. 403 拦截模式 (拦截恶意请求，配合 Fail2ban 连续触发自动拉黑)"
        read -e -p "选择模式 [a/b, 默认 a]: " m_pick
        [ "${m_pick,,}" == "b" ] && WAF_MODE="block" || WAF_MODE="observe"
        QILNMP_waf_enable
        ;;
      2)
        read -e -p "请输入免检 URI 前缀 (逗号分隔，留空清除) [当前 ${WAF_EXCLUDE_PATHS}]: " ex_paths
        WAF_EXCLUDE_PATHS="${ex_paths}"
        QILNMP_waf_apply_settings_update
        ;;
      3)
        read -e -p "请输入免检域名 (逗号分隔，留空清除) [当前 ${WAF_EXEMPT_SITES}]: " ex_sites
        WAF_EXEMPT_SITES="${ex_sites}"
        QILNMP_waf_apply_settings_update
        ;;
      4)
        QILNMP_waf_logs
        ;;
      5)
        QILNMP_waf_disable
        ;;
      q|Q)
        return 0
        ;;
      *)
        echo "${CWARNING}输入无效，请重试。${CEND}"
        ;;
    esac
  done
}

QILNMP_waf_enable() {
  WAF_ENABLED="1"
  QILNMP_waf_apply || return 1
  QILNMP_security_audit "开启轻量 Nginx 规则防护 (mode=${WAF_MODE}, probes=${WAF_RULE_PROBES}, scanners=${WAF_RULE_SCANNERS}, injection=${WAF_RULE_INJECTION}, headers=${WAF_RULE_HEADERS}, f2b=${WAF_F2B_ENABLED})"
  echo "${CSUCCESS}Lightweight Nginx WAF enabled (${WAF_MODE} mode).${CEND}"
}

QILNMP_waf_disable() {
  WAF_ENABLED="0"
  QILNMP_waf_apply || return 1
  QILNMP_security_audit "关闭轻量 Nginx 规则防护"
  echo "${CSUCCESS}Lightweight Nginx WAF disabled.${CEND}"
}

QILNMP_waf_apply_settings_update() {
  QILNMP_waf_apply || return 1
  QILNMP_security_audit "更新轻量 Nginx WAF 配置 (enabled=${WAF_ENABLED}, mode=${WAF_MODE}, f2b=${WAF_F2B_ENABLED}, maxretry=${WAF_MAXRETRY}, exclude=${WAF_EXCLUDE_PATHS}, exempt=${WAF_EXEMPT_SITES})"
  echo "${CSUCCESS}WAF settings saved and applied.${CEND}"
}

QILNMP_waf_status() {
  QILNMP_waf_load_defaults
  echo "Lightweight WAF enabled: ${WAF_ENABLED}"
  echo "Mode: ${WAF_MODE} (observe=log only, block=HTTP 403)"
  echo "Rules: probes=${WAF_RULE_PROBES}, scanners=${WAF_RULE_SCANNERS}, injection=${WAF_RULE_INJECTION}, headers=${WAF_RULE_HEADERS}, empty_ua=${WAF_BLOCK_EMPTY_UA}, xmlrpc=${WAF_RULE_XMLRPC}, wp_enum=${WAF_RULE_WP_ENUM}"
  echo "Custom UA block list: ${WAF_CUSTOM_UAS:-none}"
  echo "Custom Referer block list: ${WAF_CUSTOM_REFERERS:-none}"
  echo "Excluded URI prefixes: ${WAF_EXCLUDE_PATHS:-none}"
  echo "Exempt sites: ${WAF_EXEMPT_SITES:-none}"
  echo "Fail2ban linkage: enabled=${WAF_F2B_ENABLED}, findtime=${WAF_FINDTIME}s, maxretry=${WAF_MAXRETRY}, bantime=${WAF_BANTIME}s, ban_mode=${WAF_BAN_MODE}"
  echo "WAF log path: $(QILNMP_waf_log_file)"
}

QILNMP_waf_logs() {
  local waf_log
  waf_log=$(QILNMP_waf_log_file)
  if [ -s "${waf_log}" ]; then
    echo ">>> 最近 40 条轻量 WAF 命中记录 (${waf_log}):"
    tail -n 40 "${waf_log}"
  else
    echo "暂无轻量 WAF 命中记录 (${waf_log})。"
  fi
}
