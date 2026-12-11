#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 多 CDN / 反向代理真实访问 IP 管理模块
#          支持全局 (http {}) 与单站点 (server {}) 两级配置，兼容多 CDN 混用

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_REALIP_GLOBAL_STATE=${QILNMP_SECURITY_ROOT}/realip.conf
QILNMP_REALIP_SITES_STATE_DIR=${QILNMP_SECURITY_ROOT}/realip_sites
QILNMP_REALIP_CF_CACHE=${QILNMP_SECURITY_ROOT}/cloudflare-ips.txt
QILNMP_REALIP_CF_DEFAULT=${oneinstack_dir}/config/security/cloudflare-ips.txt

QILNMP_realip_main_conf() {
  echo "${web_install_dir}/conf/nginx.conf"
}

QILNMP_realip_global_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-realip.conf"
}

QILNMP_realip_site_conf_file() {
  local domain="$1"
  echo "${web_install_dir}/conf/security/realip/${domain}.conf"
}

QILNMP_realip_site_state_file() {
  local domain="$1"
  echo "${QILNMP_REALIP_SITES_STATE_DIR}/${domain}.conf"
}

QILNMP_realip_is_valid_header() {
  local header="$1"
  [[ "${header}" =~ ^[A-Za-z0-9-]+$ ]]
}

QILNMP_realip_is_valid_cidr() {
  local token="$1"
  # 校验 IPv4 / IPv4-CIDR 或 IPv6 / IPv6-CIDR（仅允许合法地址字符与掩码）
  if [[ "${token}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]]; then
    local ip_part="${token%%/*}"
    local o1 o2 o3 o4
    IFS='.' read -r o1 o2 o3 o4 <<< "${ip_part}"
    [ "${o1}" -le 255 ] && [ "${o2}" -le 255 ] && [ "${o3}" -le 255 ] && [ "${o4}" -le 255 ] && return 0
    return 1
  elif [[ "${token}" =~ ^[0-9A-Fa-f:]+(/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8]))?$ ]] && [[ "${token}" == *:* ]]; then
    return 0
  fi
  if [ -n "${web_install_dir:-}" ]; then
    local main_conf="${web_install_dir}/conf/nginx.conf"
    if [ -f "${main_conf}" ] && grep -qE '^[[:space:]]*set_real_ip_from[[:space:]]+' "${main_conf}" 2>/dev/null; then
      return 0
    fi
    if [ -d "${web_install_dir}/conf/vhost" ]; then
      local vf
      for vf in "${web_install_dir}/conf/vhost"/*.conf; do
        [ -f "${vf}" ] || continue
        if grep -qE '^[[:space:]]*set_real_ip_from[[:space:]]+' "${vf}" 2>/dev/null; then
          return 0
        fi
      done
    fi
  fi
  return 1
}

QILNMP_realip_parse_cidrs() {
  local raw_input="$1"
  local normalized
  local token
  local valid_list=()

  normalized=$(echo "${raw_input}" | tr ',;\r\n\t' '     ')
  for token in ${normalized}; do
    [ -z "${token}" ] && continue
    if QILNMP_realip_is_valid_cidr "${token}"; then
      valid_list+=("${token}")
    else
      echo "${CFAILURE}【错误】无效的 IP 或网段格式: ${token}${CEND}" >&2
      return 1
    fi
  done

  if [ ${#valid_list[@]} -eq 0 ]; then
    echo "${CFAILURE}【错误】至少需要提供一个有效的 IP 或网段。${CEND}" >&2
    return 1
  fi

  printf '%s\n' "${valid_list[@]}" | awk '!seen[$0]++'
}

QILNMP_realip_cloudflare_ips() {
  if [ -s "${QILNMP_REALIP_CF_CACHE}" ]; then
    cat "${QILNMP_REALIP_CF_CACHE}"
  elif [ -s "${QILNMP_REALIP_CF_DEFAULT}" ]; then
    cat "${QILNMP_REALIP_CF_DEFAULT}"
  else
    cat << 'EOF'
103.21.244.0/22
103.22.200.0/22
103.31.4.0/22
104.16.0.0/13
104.24.0.0/14
108.162.192.0/18
131.0.72.0/22
141.101.64.0/18
162.158.0.0/15
172.64.0.0/13
173.245.48.0/20
188.114.96.0/20
190.93.240.0/20
197.234.240.0/22
198.41.128.0/17
2400:cb00::/32
2606:4700::/32
2803:f800::/32
2405:b500::/32
2405:8100::/32
2c0f:f248::/32
2a06:98c0::/29
EOF
  fi
}

QILNMP_realip_fetch_url() {
  local url="$1"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 5 --max-time 15 "${url}" 2>/dev/null
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- --timeout=15 "${url}" 2>/dev/null
  else
    return 1
  fi
}

QILNMP_realip_sync_cloudflare() {
  local v4_raw v6_raw v4_cnt v6_cnt tmp_file

  echo "${CMSG}>>> 正在从 Cloudflare 官方同步最新回源 IP 段...${CEND}"
  v4_raw=$(QILNMP_realip_fetch_url "https://www.cloudflare.com/ips-v4" | tr -d '\r' | grep -E '^[0-9./]+$' || true)
  v6_raw=$(QILNMP_realip_fetch_url "https://www.cloudflare.com/ips-v6" | tr -d '\r' | grep -E '^[0-9a-fA-F:/]+$' || true)

  v4_cnt=$(echo "${v4_raw}" | sed '/^$/d' | wc -l | tr -d ' ')
  v6_cnt=$(echo "${v6_raw}" | sed '/^$/d' | wc -l | tr -d ' ')

  if [ "${v4_cnt}" -lt 5 ] || [ "${v6_cnt}" -lt 3 ]; then
    echo "${CYELLOW}【提示】在线拉取 Cloudflare IP 段失败或网络不可达，将使用内置官方 IP 段。${CEND}"
    return 1
  fi

  tmp_file=$(mktemp /tmp/qilnmp-cf-ips.XXXXXX)
  {
    echo "${v4_raw}"
    echo "${v6_raw}"
  } | sed '/^$/d' | while IFS= read -r line; do
    QILNMP_realip_is_valid_cidr "${line}" && echo "${line}"
  done > "${tmp_file}"

  if [ ! -s "${tmp_file}" ]; then
    rm -f "${tmp_file}"
    return 1
  fi

  mkdir -p "${QILNMP_SECURITY_ROOT}"
  mv -f "${tmp_file}" "${QILNMP_REALIP_CF_CACHE}"
  echo "${CSUCCESS}  [✓] Cloudflare 最新 IP 段已同步（IPv4: ${v4_cnt} 段, IPv6: ${v6_cnt} 段）${CEND}"
  return 0
}

QILNMP_realip_global_status() {
  if [ -f "${QILNMP_REALIP_GLOBAL_STATE}" ]; then
    local PROVIDER="" HEADER="" RECURSIVE="" MODE=""
    . "${QILNMP_REALIP_GLOBAL_STATE}"
    if [ "${MODE}" == "enabled" ] && [ -n "${PROVIDER}" ] && [ "${PROVIDER}" != "off" ] && [ "${PROVIDER}" != "direct" ]; then
      echo "enabled"
      return 0
    fi
  fi
  echo "disabled"
}

QILNMP_realip_any_active() {
  if [ "$(QILNMP_realip_global_status)" == "enabled" ]; then
    return 0
  fi
  if [ -d "${QILNMP_REALIP_SITES_STATE_DIR}" ]; then
    local sf
    for sf in "${QILNMP_REALIP_SITES_STATE_DIR}"/*.conf; do
      [ -f "${sf}" ] || continue
      local PROVIDER="" MODE=""
      . "${sf}"
      if [ "${MODE}" == "enabled" ] && [ -n "${PROVIDER}" ] && [ "${PROVIDER}" != "off" ] && [ "${PROVIDER}" != "direct" ]; then
        return 0
      fi
    done
  fi
  if [ -n "${web_install_dir:-}" ]; then
    local main_conf="${web_install_dir}/conf/nginx.conf"
    if [ -f "${main_conf}" ] && grep -qE '^[[:space:]]*set_real_ip_from[[:space:]]+' "${main_conf}" 2>/dev/null; then
      return 0
    fi
    if [ -d "${web_install_dir}/conf/vhost" ]; then
      local vf
      for vf in "${web_install_dir}/conf/vhost"/*.conf; do
        [ -f "${vf}" ] || continue
        if grep -qE '^[[:space:]]*set_real_ip_from[[:space:]]+' "${vf}" 2>/dev/null; then
          return 0
        fi
      done
    fi
  fi
  return 1
}

QILNMP_realip_ensure_global_include() {
  local main_conf
  local tmp_conf

  main_conf=$(QILNMP_realip_main_conf)
  grep -q 'QILNMP_REALIP_BEGIN' "${main_conf}" && return 0

  tmp_conf=$(mktemp /tmp/qilnmp-realip-main.XXXXXX)
  awk '
    BEGIN { inserted=0 }
    /^[[:space:]]*#[[:space:]]*QILNMP_SECURITY_BEGIN/ && inserted==0 {
      print "  # QILNMP_REALIP_BEGIN"
      print "  include security/qilnmp-realip.conf;"
      print "  # QILNMP_REALIP_END"
      inserted=1
    }
    /^[[:space:]]*include[[:space:]]+([^[:space:]]*\/)?vhost\/\*\.conf;[[:space:]]*(#.*)?$/ && inserted==0 {
      print "  # QILNMP_REALIP_BEGIN"
      print "  include security/qilnmp-realip.conf;"
      print "  # QILNMP_REALIP_END"
      inserted=1
    }
    { print }
    END {
      if (inserted==0) {
        exit 1
      }
    }
  ' "${main_conf}" > "${tmp_conf}" || {
    awk '
      BEGIN { inserted=0 }
      /^[[:space:]]*http[[:space:]]*\{/ && inserted==0 {
        print $0
        print "  # QILNMP_REALIP_BEGIN"
        print "  include security/qilnmp-realip.conf;"
        print "  # QILNMP_REALIP_END"
        inserted=1
        next
      }
      { print }
      END {
        if (inserted==0) {
          exit 1
        }
      }
    ' "${main_conf}" > "${tmp_conf}" || {
      rm -f "${tmp_conf}"
      echo "${CFAILURE}【错误】无法在 ${main_conf} 中插入真实 IP 配置引用。${CEND}"
      return 1
    }
  }
  cat "${tmp_conf}" > "${main_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_realip_remove_global_include() {
  local main_conf
  local tmp_conf

  main_conf=$(QILNMP_realip_main_conf)
  [ -f "${main_conf}" ] || return 0
  if grep -q 'QILNMP_REALIP_BEGIN' "${main_conf}" && grep -q 'QILNMP_REALIP_END' "${main_conf}"; then
    tmp_conf=$(mktemp /tmp/qilnmp-realip-main.XXXXXX)
    sed '/QILNMP_REALIP_BEGIN/,/QILNMP_REALIP_END/d' "${main_conf}" > "${tmp_conf}"
    cat "${tmp_conf}" > "${main_conf}"
    rm -f "${tmp_conf}"
  fi
}

QILNMP_realip_ensure_site_include() {
  local domain="$1"
  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  local tmp_conf

  [ -f "${vhost_conf}" ] || {
    echo "${CFAILURE}【错误】未找到站点配置文件: ${vhost_conf}${CEND}"
    return 1
  }

  # Avoid duplicate real_ip_header crash if vhost already defines real_ip_header manually outside QILNMP_REALIP_BEGIN..END
  if grep -qE '^[[:space:]]*real_ip_header[[:space:]]+' "${vhost_conf}" 2>/dev/null; then
    echo "${CFAILURE}【错误】站点 [${domain}] 已存在手写 real_ip_header 指令，请先清理手写配置后再使用脚本托管，避免重复指令报错。${CEND}" >&2
    return 1
  fi

  grep -q 'QILNMP_REALIP_BEGIN' "${vhost_conf}" && return 0

  if command -v python3 >/dev/null 2>&1; then
    python3 - "${vhost_conf}" "${domain}" << 'PYEOF'
import re, sys

fp, dom = sys.argv[1], sys.argv[2]
with open(fp, "r", encoding="utf-8", errors="replace") as f:
    raw = f.read()

out = []
brace_depth = 0
in_server = False
server_depth = -1
server_buf = []
injected_count = 0

def inject_block(block_lines):
    global injected_count
    if any("QILNMP_REALIP_BEGIN" in ln for ln in block_lines):
        return block_lines
    first = block_lines[0]
    indent = re.match(r'^(\s*)', first).group(1)
    realip_block = [
        f"{indent}  # QILNMP_REALIP_BEGIN\n",
        f"{indent}  include security/realip/{dom}.conf;\n",
        f"{indent}  # QILNMP_REALIP_END\n",
    ]
    injected_count += 1
    if len(block_lines) == 1:
        m = re.match(r'^(.*?\bserver\s*\{)([ \t]*)(.*)$', first, re.S)
        if m:
            return [
                f"{m.group(1)}\n",
                *realip_block,
                f"{indent}  {m.group(3).rstrip(chr(13) + chr(10)).lstrip()}\n",
            ]
    return [first, *realip_block, *block_lines[1:]]

for line in raw.splitlines(keepends=True):
    stripped = re.sub(r'#.*$', '', line).strip()
    if not in_server and re.search(r'(?:^|\s)server\s*\{', stripped):
        opens = stripped.count('{')
        closes = stripped.count('}')
        next_depth = brace_depth + opens - closes
        if next_depth <= brace_depth:
            out.extend(inject_block([line]))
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
            out.extend(inject_block(server_buf))
            server_buf = []
            in_server = False
            server_depth = -1
    else:
        out.append(line)
    brace_depth = next_depth

if server_buf:
    out.extend(server_buf)

if injected_count == 0:
    sys.exit(2)

updated = "".join(out)
if updated != raw:
    with open(fp, "w", encoding="utf-8", newline="\n") as f:
        f.write(updated)
PYEOF
    if [ $? -eq 0 ]; then
      return 0
    fi
  fi

  tmp_conf=$(mktemp /tmp/qilnmp-realip-vhost.XXXXXX)
  awk -v dom="${domain}" '
    BEGIN { inserted=0 }
    /^[[:space:]]*server_name[[:space:]]+/ {
      print $0
      print "  # QILNMP_REALIP_BEGIN"
      print "  include security/realip/" dom ".conf;"
      print "  # QILNMP_REALIP_END"
      inserted=1
      next
    }
    { print }
  ' "${vhost_conf}" > "${tmp_conf}"

  if ! grep -q 'QILNMP_REALIP_BEGIN' "${tmp_conf}"; then
    awk -v dom="${domain}" '
      BEGIN { inserted=0 }
      /^[[:space:]]*server[[:space:]]*[{]/ {
        print $0
        print "  # QILNMP_REALIP_BEGIN"
        print "  include security/realip/" dom ".conf;"
        print "  # QILNMP_REALIP_END"
        inserted=1
        next
      }
      { print }
    ' "${vhost_conf}" > "${tmp_conf}"
  fi

  if ! grep -q 'QILNMP_REALIP_BEGIN' "${tmp_conf}"; then
    rm -f "${tmp_conf}"
    echo "${CFAILURE}【错误】无法在 ${vhost_conf} 中找到 server_name 或 server 块。${CEND}"
    return 1
  fi

  cat "${tmp_conf}" > "${vhost_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_realip_remove_site_include() {
  local domain="$1"
  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  local tmp_conf

  [ -f "${vhost_conf}" ] || return 0
  if grep -q 'QILNMP_REALIP_BEGIN' "${vhost_conf}" && grep -q 'QILNMP_REALIP_END' "${vhost_conf}"; then
    tmp_conf=$(mktemp /tmp/qilnmp-realip-vhost.XXXXXX)
    sed '/QILNMP_REALIP_BEGIN/,/QILNMP_REALIP_END/d' "${vhost_conf}" > "${tmp_conf}"
    cat "${tmp_conf}" > "${vhost_conf}"
    rm -f "${tmp_conf}"
  fi
}

QILNMP_realip_render_conf() {
  local target_file="$1"
  local provider="$2"
  local header="$3"
  local recursive="$4"
  local cidrs="$5"

  mkdir -p "$(dirname "${target_file}")"

  if [ "${provider}" == "direct" ]; then
    cat > "${target_file}" << 'EOF'
# Managed by QILNMP security.sh (Direct override: ignores global CDN realip)
set_real_ip_from 127.0.0.1;
real_ip_header X-QILNMP-RealIP-Disabled;
real_ip_recursive off;
EOF
    return 0
  fi

  {
    echo "# Managed by QILNMP security.sh (CDN/Proxy Real-IP: ${provider})"
    local cidr
    while IFS= read -r cidr; do
      [ -n "${cidr}" ] && echo "set_real_ip_from ${cidr};"
    done <<< "${cidrs}"
    echo "real_ip_header ${header};"
    echo "real_ip_recursive ${recursive};"
  } > "${target_file}"
}

QILNMP_realip_provider_label() {
  case "$1" in
    cloudflare) echo "Cloudflare" ;;
    edgeone)    echo "腾讯云 EdgeOne" ;;
    aliyun)     echo "阿里云 CDN / ESA" ;;
    tencent)    echo "腾讯云 CDN" ;;
    custom)     echo "自定义 CDN / 反代" ;;
    compat)     echo "通用兼容模式 (0.0.0.0/0)" ;;
    direct)     echo "直连覆盖 (无 CDN)" ;;
    off|*)      echo "未启用 (默认直连)" ;;
  esac
}

QILNMP_realip_sync_cc_if_enabled() {
  if [ "$(QILNMP_security_current_status)" == "enabled" ]; then
    echo "${CMSG}>>> 检测到防 CC 模块已启用，正在同步 Fail2ban 封禁策略以适配真实 IP 模式...${CEND}"
    QILNMP_security_enable >/dev/null && \
      echo "${CSUCCESS}  [✓] 防 CC 与 Fail2ban 封禁模式已同步更新${CEND}" || \
      echo "${CYELLOW}  [!] 防 CC 模块同步失败，请手动执行 ./security.sh --enable${CEND}"
  fi
}

# 核心执行函数：QILNMP_realip_apply <scope: global|domain> <provider> [header] [cidrs] [sync_cf: y|n]
QILNMP_realip_apply() {
  local scope="$1"
  local provider="$2"
  local custom_header="$3"
  local custom_cidrs="$4"
  local sync_cf="${5:-n}"

  QILNMP_security_require_nginx || return 1

  local header=""
  local recursive="on"
  local cidrs=""
  local mode="enabled"

  case "${provider}" in
    off)
      mode="disabled"
      ;;
    direct)
      mode="disabled"
      header="X-QILNMP-RealIP-Disabled"
      recursive="off"
      cidrs="127.0.0.1"
      ;;
    cloudflare)
      header="${custom_header:-CF-Connecting-IP}"
      recursive="on"
      [ "${sync_cf}" == "y" ] && QILNMP_realip_sync_cloudflare
      cidrs=$(QILNMP_realip_cloudflare_ips)
      ;;
    edgeone)
      header="${custom_header:-EO-Connecting-IP}"
      if [ -n "${custom_cidrs}" ]; then
        cidrs=$(QILNMP_realip_parse_cidrs "${custom_cidrs}") || return 1
        recursive="on"
      else
        cidrs=$(printf '0.0.0.0/0\n::/0')
        recursive="off"
      fi
      ;;
    aliyun|tencent)
      header="${custom_header:-X-Forwarded-For}"
      if [ -n "${custom_cidrs}" ]; then
        cidrs=$(QILNMP_realip_parse_cidrs "${custom_cidrs}") || return 1
        recursive="on"
      else
        cidrs=$(printf '0.0.0.0/0\n::/0')
        # X-Forwarded-For + 0.0.0.0/0 时关闭递归，只取 CDN 节点追加的最右侧 IP，防止客户端伪造最左侧头
        recursive="off"
      fi
      ;;
    custom)
      header="${custom_header:-X-Forwarded-For}"
      if [ -z "${custom_cidrs}" ]; then
        echo "${CFAILURE}【错误】自定义 CDN/反代模式必须提供至少一个可信回源 IP 或网段（如需全放行请使用 compat 模式）。${CEND}"
        return 1
      fi
      cidrs=$(QILNMP_realip_parse_cidrs "${custom_cidrs}") || return 1
      recursive="on"
      ;;
    compat)
      header="${custom_header:-X-Forwarded-For}"
      cidrs=$(printf '0.0.0.0/0\n::/0')
      recursive="off"
      ;;
    *)
      echo "${CFAILURE}【错误】不支持的 CDN/真实 IP 模式: ${provider}${CEND}"
      return 1
      ;;
  esac

  if [ -n "${header}" ] && ! QILNMP_realip_is_valid_header "${header}"; then
    echo "${CFAILURE}【错误】非法的请求头名称: ${header}${CEND}"
    return 1
  fi

  local main_conf
  main_conf=$(QILNMP_realip_main_conf)
  local backup_dir
  backup_dir=$(mktemp -d /tmp/qilnmp-realip-bak.XXXXXX)

  if [ "${scope}" == "global" ]; then
    local g_conf
    g_conf=$(QILNMP_realip_global_conf_file)
    cp -a "${main_conf}" "${backup_dir}/nginx.conf"
    [ -f "${g_conf}" ] && cp -a "${g_conf}" "${backup_dir}/qilnmp-realip.conf"

    if [ "${provider}" == "off" ] || [ "${provider}" == "direct" ]; then
      QILNMP_realip_remove_global_include
      rm -f "${g_conf}"
    else
      QILNMP_realip_render_conf "${g_conf}" "${provider}" "${header}" "${recursive}" "${cidrs}"
      QILNMP_realip_ensure_global_include || {
        cp -a "${backup_dir}/nginx.conf" "${main_conf}"
        [ -f "${backup_dir}/qilnmp-realip.conf" ] && cp -a "${backup_dir}/qilnmp-realip.conf" "${g_conf}" || rm -f "${g_conf}"
        rm -rf "${backup_dir}"
        return 1
      }
    fi

    if ! QILNMP_security_test_nginx || ! QILNMP_security_reload_nginx; then
      echo "${CFAILURE}【错误】Nginx 配置校验或重载失败，已自动回滚！${CEND}"
      cp -a "${backup_dir}/nginx.conf" "${main_conf}"
      [ -f "${backup_dir}/qilnmp-realip.conf" ] && cp -a "${backup_dir}/qilnmp-realip.conf" "${g_conf}" || rm -f "${g_conf}"
      QILNMP_security_test_nginx && QILNMP_security_reload_nginx >/dev/null 2>&1
      rm -rf "${backup_dir}"
      return 1
    fi
    rm -rf "${backup_dir}"

    mkdir -p "${QILNMP_SECURITY_ROOT}"
    if [ "${provider}" == "off" ] || [ "${provider}" == "direct" ]; then
      rm -f "${QILNMP_REALIP_GLOBAL_STATE}"
      echo "${CSUCCESS}  [✓] 已关闭全局 CDN 真实 IP 配置（恢复默认直连模式）。${CEND}"
      QILNMP_security_log_event "REALIP GLOBAL OFF"
    else
      cat > "${QILNMP_REALIP_GLOBAL_STATE}" << EOF
MODE='enabled'
PROVIDER='${provider}'
HEADER='${header}'
RECURSIVE='${recursive}'
UPDATED_AT='$(date '+%Y-%m-%d %H:%M:%S')'
EOF
      echo "${CSUCCESS}  [✓] 全局 CDN 真实 IP 已启用：$(QILNMP_realip_provider_label "${provider}") (Header: ${header}, recursive: ${recursive})${CEND}"
      QILNMP_security_log_event "REALIP GLOBAL ${provider} (${header})"
    fi
  else
    local domain="${scope}"
    local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
    local s_conf
    s_conf=$(QILNMP_realip_site_conf_file "${domain}")

    [ -f "${vhost_conf}" ] || {
      echo "${CFAILURE}【错误】未找到站点配置文件: ${vhost_conf}${CEND}"
      rm -rf "${backup_dir}"
      return 1
    }

    cp -a "${vhost_conf}" "${backup_dir}/vhost.conf"
    [ -f "${s_conf}" ] && cp -a "${s_conf}" "${backup_dir}/site-realip.conf"

    if [ "${provider}" == "off" ]; then
      QILNMP_realip_remove_site_include "${domain}"
      rm -f "${s_conf}"
    elif [ "${provider}" == "direct" ] && [ "$(QILNMP_realip_global_status)" != "enabled" ]; then
      QILNMP_realip_remove_site_include "${domain}"
      rm -f "${s_conf}"
    else
      QILNMP_realip_render_conf "${s_conf}" "${provider}" "${header}" "${recursive}" "${cidrs}"
      QILNMP_realip_ensure_site_include "${domain}" || {
        cp -a "${backup_dir}/vhost.conf" "${vhost_conf}"
        [ -f "${backup_dir}/site-realip.conf" ] && cp -a "${backup_dir}/site-realip.conf" "${s_conf}" || rm -f "${s_conf}"
        rm -rf "${backup_dir}"
        return 1
      }
    fi

    if ! QILNMP_security_test_nginx || ! QILNMP_security_reload_nginx; then
      echo "${CFAILURE}【错误】站点 [${domain}] Nginx 配置校验或重载失败，已自动回滚！${CEND}"
      cp -a "${backup_dir}/vhost.conf" "${vhost_conf}"
      [ -f "${backup_dir}/site-realip.conf" ] && cp -a "${backup_dir}/site-realip.conf" "${s_conf}" || rm -f "${s_conf}"
      QILNMP_security_test_nginx && QILNMP_security_reload_nginx >/dev/null 2>&1
      rm -rf "${backup_dir}"
      return 1
    fi
    rm -rf "${backup_dir}"

    mkdir -p "${QILNMP_REALIP_SITES_STATE_DIR}"
    local s_state
    s_state=$(QILNMP_realip_site_state_file "${domain}")
    if [ "${provider}" == "off" ]; then
      rm -f "${s_state}"
      echo "${CSUCCESS}  [✓] 站点 [${domain}] 已移除独立真实 IP 规则（将继承全局设置）。${CEND}"
      QILNMP_security_log_event "REALIP SITE ${domain} OFF"
    elif [ "${provider}" == "direct" ]; then
      cat > "${s_state}" << EOF
MODE='direct'
PROVIDER='direct'
HEADER='${header}'
RECURSIVE='off'
UPDATED_AT='$(date '+%Y-%m-%d %H:%M:%S')'
EOF
      echo "${CSUCCESS}  [✓] 站点 [${domain}] 已设置为独立直连模式（不受全局 CDN 规则影响）。${CEND}"
      QILNMP_security_log_event "REALIP SITE ${domain} direct"
    else
      cat > "${s_state}" << EOF
MODE='enabled'
PROVIDER='${provider}'
HEADER='${header}'
RECURSIVE='${recursive}'
UPDATED_AT='$(date '+%Y-%m-%d %H:%M:%S')'
EOF
      echo "${CSUCCESS}  [✓] 站点 [${domain}] 真实 IP 已启用：$(QILNMP_realip_provider_label "${provider}") (Header: ${header}, recursive: ${recursive})${CEND}"
      QILNMP_security_log_event "REALIP SITE ${domain} ${provider} (${header})"
    fi
  fi

  if [ "${recursive}" == "off" ] && [ "${provider}" != "off" ] && [ "${provider}" != "direct" ]; then
    echo "${CYELLOW}  [!] 安全提醒：当前使用兼容全放行回源段 (0.0.0.0/0)。建议在云服务器安全组/防火墙限制 80/443 仅允许 CDN 回源，防止攻击者绕过 CDN 伪造请求头。${CEND}"
  fi

  QILNMP_realip_sync_cc_if_enabled
  if type QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1; then
    QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1 && QILNMP_security_test_nginx >/dev/null 2>&1 && QILNMP_security_reload_nginx >/dev/null 2>&1 || true
  fi
}

# DNS/CNAME 探测站点疑似使用的 CDN（返回 provider|提示说明）
QILNMP_realip_detect_domain_cdn() {
  local domain="$1"
  local cname=""
  local ns=""
  local a_ips=""

  if command -v dig >/dev/null 2>&1; then
    cname=$(dig +short +time=2 +tries=1 CNAME "${domain}" 2>/dev/null | tr 'A-Z' 'a-z')
    ns=$(dig +short +time=2 +tries=1 NS "${domain}" 2>/dev/null | tr 'A-Z' 'a-z')
    a_ips=$(dig +short +time=2 +tries=1 A "${domain}" 2>/dev/null)
  elif command -v nslookup >/dev/null 2>&1; then
    local ns_out
    ns_out=$(nslookup -timeout=2 "${domain}" 2>/dev/null | tr 'A-Z' 'a-z')
    cname=$(echo "${ns_out}" | grep -i 'canonical name' | awk -F= '{print $2}')
  elif command -v host >/dev/null 2>&1; then
    local host_out
    host_out=$(host -W 2 "${domain}" 2>/dev/null | tr 'A-Z' 'a-z')
    cname=$(echo "${host_out}" | grep 'is an alias for' | awk '{print $NF}')
  fi

  local combined="${cname} ${ns}"
  if echo "${combined}" | grep -qE 'cloudflare\.com|cloudflare\.net'; then
    echo "cloudflare|检测到 Cloudflare 解析特征"
    return 0
  elif echo "${combined}" | grep -qE 'eo\.dnse|edgeone|dnse[0-9]+\.'; then
    echo "edgeone|检测到腾讯云 EdgeOne 解析特征"
    return 0
  elif echo "${combined}" | grep -qE 'alikunlun|alicdn|kunlun|aliyunddos|esa\.'; then
    echo "aliyun|检测到阿里云 CDN/ESA 解析特征"
    return 0
  elif echo "${combined}" | grep -qE 'dnsv1\.com|qcloudcdn|cdntip|spcdntip'; then
    echo "tencent|检测到腾讯云 CDN 解析特征"
    return 0
  elif echo "${combined}" | grep -qE 'cloudfront\.net|fastly\.net|akamaiedge\.net|akamai\.net'; then
    echo "custom|检测到海外 CDN (${cname:-CNAME}) 解析特征"
    return 0
  elif [ -n "${cname}" ]; then
    echo "unknown|存在 CNAME (${cname})，可能使用了 CDN"
    return 0
  fi

  # 粗略比对本机 IP，若 A 记录和本机 IP 不一致，也给出提示
  if [ -n "${a_ips}" ] && command -v ip >/dev/null 2>&1; then
    local local_ips
    local_ips=$(ip -o -4 addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1)
    local matched=0
    local ip_item
    for ip_item in ${a_ips}; do
      if echo "${local_ips}" | grep -Fxq "${ip_item}"; then
        matched=1
        break
      fi
    done
    if [ "${matched}" -eq 0 ]; then
      echo "unknown|域名 A 记录与本机内网/公网网卡不直接一致（可能套了 CDN 或在 NAT 后）"
      return 0
    fi
  fi

  echo "none|未检测到明显 CDN 特征"
}

QILNMP_realip_summary() {
  local g_label="未启用 (默认直连)"
  if [ "$(QILNMP_realip_global_status)" == "enabled" ]; then
    local PROVIDER="" HEADER=""
    . "${QILNMP_REALIP_GLOBAL_STATE}"
    g_label="$(QILNMP_realip_provider_label "${PROVIDER}") (${HEADER})"
  fi

  local site_cnt=0
  if [ -d "${QILNMP_REALIP_SITES_STATE_DIR}" ]; then
    local sf
    for sf in "${QILNMP_REALIP_SITES_STATE_DIR}"/*.conf; do
      [ -f "${sf}" ] && site_cnt=$((site_cnt + 1))
    done
  fi

  if [ "${site_cnt}" -gt 0 ]; then
    echo "全局: ${g_label} | 独立站点规则: ${site_cnt} 个"
  else
    echo "全局: ${g_label}"
  fi
}

QILNMP_realip_status() {
  QILNMP_security_require_nginx || return 1
  echo "-----------------------------------------------------------------------"
  if [ "$(QILNMP_realip_global_status)" == "enabled" ]; then
    local PROVIDER="" HEADER="" RECURSIVE="" UPDATED_AT=""
    . "${QILNMP_REALIP_GLOBAL_STATE}"
    echo "全局真实 IP 状态 : ${CGREEN}已启用${CEND}"
    echo "全局 CDN 类型    : $(QILNMP_realip_provider_label "${PROVIDER}")"
    echo "提取请求头       : ${HEADER} (recursive: ${RECURSIVE})"
    echo "全局配置文件     : $(QILNMP_realip_global_conf_file)"
    echo "最后更新时间     : ${UPDATED_AT}"
  else
    echo "全局真实 IP 状态 : ${CYELLOW}未启用（默认按直连 TCP IP 处理）${CEND}"
  fi

  local domains=()
  mapfile -t domains < <(QILNMP_tamper_get_domains)
  if [ ${#domains[@]} -gt 0 ]; then
    echo
    printf "%-25s %-24s %-22s\n" "站点域名 (Domain)" "真实 IP 生效方式" "提取请求头"
    echo "-----------------------------------------------------------------------"
    for d in "${domains[@]}"; do
      local s_state
      s_state=$(QILNMP_realip_site_state_file "${d}")
      if [ -f "${s_state}" ]; then
        local PROVIDER="" HEADER="" MODE=""
        . "${s_state}"
        printf "%-25s %-33b %-22s\n" "${d}" "${CGREEN}[独立] $(QILNMP_realip_provider_label "${PROVIDER}")${CEND}" "${HEADER}"
      elif [ "$(QILNMP_realip_global_status)" == "enabled" ]; then
        local PROVIDER="" HEADER=""
        . "${QILNMP_REALIP_GLOBAL_STATE}"
        printf "%-25s %-33b %-22s\n" "${d}" "${CMSG}[继承全局] $(QILNMP_realip_provider_label "${PROVIDER}")${CEND}" "${HEADER}"
      else
        printf "%-25s %-24s %-22s\n" "${d}" "直连 (默认)" "\$remote_addr"
      fi
    done
    echo "-----------------------------------------------------------------------"
  fi
}

QILNMP_realip_interactive_configure_target() {
  local scope="$1"
  local detect_hint=""

  if [ "${scope}" != "global" ]; then
    local detect_res
    detect_res=$(QILNMP_realip_detect_domain_cdn "${scope}")
    local detect_provider="${detect_res%%|*}"
    local detect_msg="${detect_res#*|}"
    if [ "${detect_provider}" != "none" ]; then
      detect_hint="${CYELLOW}  [自动探测提示] ${scope}: ${detect_msg}${CEND}"
    fi
  fi

  echo
  echo "${CMSG}=======================================================================${CEND}"
  if [ "${scope}" == "global" ]; then
    echo "${CMSG}  配置【全站全局】CDN 真实访问 IP (写入 nginx.conf http {})${CEND}"
  else
    echo "${CMSG}  配置站点 [${scope}] 独立 CDN 真实访问 IP (覆盖全局)${CEND}"
  fi
  [ -n "${detect_hint}" ] && echo -e "${detect_hint}"
  echo "${CMSG}=======================================================================${CEND}"
  echo "  1. Cloudflare（自动写入/同步官方回源 IP 段 + CF-Connecting-IP）"
  echo "  2. 腾讯云 EdgeOne（支持自定义回源段或兼容模式 + EO-Connecting-IP）"
  echo "  3. 阿里云 CDN / ESA（支持自定义回源段或兼容模式 + X-Forwarded-For）"
  echo "  4. 腾讯云 CDN（支持自定义回源段或兼容模式 + X-Forwarded-For）"
  echo "  5. 自定义 CDN / 反向代理 / 高防 IP（填写可信回源 IP 段 + 选择请求头）"
  echo "  6. 通用兼容模式（多 CDN 未知 IP 段兜底：0.0.0.0/0 + X-Forwarded-For）"
  if [ "${scope}" == "global" ]; then
    echo "  7. 关闭全局 CDN 真实 IP（恢复默认直连）"
  else
    echo "  7. 设为独立直连（此站不走 CDN，覆盖全局规则）"
    echo "  8. 清除此站独立规则（恢复继承全局设置）"
  fi
  echo "  q. 返回上一级"
  echo

  local choice
  read -e -p "请选择 CDN 类型 [1-8 / q]: " choice
  case "${choice}" in
    q|Q) return 0 ;;
    1)
      local sync_cf="n"
      read -e -p "是否立即联网拉取 Cloudflare 最新回源 IP 段？[Y/n]: " sync_ans
      sync_ans=${sync_ans:-y}
      [[ "${sync_ans}" =~ ^[yY]$ ]] && sync_cf="y"
      QILNMP_realip_apply "${scope}" "cloudflare" "CF-Connecting-IP" "" "${sync_cf}"
      ;;
    2)
      echo "${CYELLOW}提示：如果你有 EdgeOne 专用回源 IP 段，可直接输入（空格或逗号分隔）；直接回车将使用兼容模式 (0.0.0.0/0)。${CEND}"
      read -e -p "请输入回源 IP/网段 [直接回车用兼容模式]: " ip_input
      read -e -p "请输入提取请求头 [直接回车默认 EO-Connecting-IP]: " hdr_input
      hdr_input=${hdr_input:-EO-Connecting-IP}
      QILNMP_realip_apply "${scope}" "edgeone" "${hdr_input}" "${ip_input}"
      ;;
    3)
      echo "${CYELLOW}提示：阿里云 CDN/ESA 默认使用 X-Forwarded-For（也可填自定义回源 Header）。若有固定回源 IP 段请输入，直接回车使用兼容模式。${CEND}"
      read -e -p "请输入回源 IP/网段 [直接回车用兼容模式]: " ip_input
      read -e -p "请输入提取请求头 [直接回车默认 X-Forwarded-For]: " hdr_input
      hdr_input=${hdr_input:-X-Forwarded-For}
      QILNMP_realip_apply "${scope}" "aliyun" "${hdr_input}" "${ip_input}"
      ;;
    4)
      echo "${CYELLOW}提示：腾讯云 CDN 默认使用 X-Forwarded-For。若有固定回源 IP 段请输入，直接回车使用兼容模式。${CEND}"
      read -e -p "请输入回源 IP/网段 [直接回车用兼容模式]: " ip_input
      read -e -p "请输入提取请求头 [直接回车默认 X-Forwarded-For]: " hdr_input
      hdr_input=${hdr_input:-X-Forwarded-For}
      QILNMP_realip_apply "${scope}" "tencent" "${hdr_input}" "${ip_input}"
      ;;
    5)
      local ip_input=""
      while [ -z "${ip_input}" ]; do
        read -e -p "请输入可信反代/CDN 回源 IP 或网段（多个用空格或逗号分隔，如 1.2.3.4,10.0.0.0/8）: " ip_input
      done
      echo "常用请求头参考：1) X-Forwarded-For  2) X-Real-IP  3) CF-Connecting-IP  4) EO-Connecting-IP  5) True-Client-IP"
      read -e -p "请输入请求头名称 [直接回车默认 X-Forwarded-For]: " hdr_input
      hdr_input=${hdr_input:-X-Forwarded-For}
      QILNMP_realip_apply "${scope}" "custom" "${hdr_input}" "${ip_input}"
      ;;
    6)
      echo "${CYELLOW}【安全说明】兼容模式会在 Nginx 信任任意来源的代理头（已关闭递归以防客户端左侧伪造）。${CEND}"
      echo "${CYELLOW}建议在云服务商安全组/防火墙中限制 80/443 仅允许 CDN 回源 IP，或隐藏源站真实 IP。${CEND}"
      read -e -p "请输入提取请求头 [直接回车默认 X-Forwarded-For]: " hdr_input
      hdr_input=${hdr_input:-X-Forwarded-For}
      read -e -p "确认启用兼容模式？[Y/n]: " confirm_compat
      confirm_compat=${confirm_compat:-y}
      [[ "${confirm_compat}" =~ ^[yY]$ ]] && QILNMP_realip_apply "${scope}" "compat" "${hdr_input}"
      ;;
    7)
      if [ "${scope}" == "global" ]; then
        QILNMP_realip_apply "global" "off"
      else
        QILNMP_realip_apply "${scope}" "direct"
      fi
      ;;
    8)
      if [ "${scope}" != "global" ]; then
        QILNMP_realip_apply "${scope}" "off"
      else
        echo "${CWARNING}无效选择。${CEND}"
      fi
      ;;
    *)
      echo "${CWARNING}输入无效！${CEND}"
      ;;
  esac
}

QILNMP_realip_interactive_menu() {
  while :; do
    echo
    echo "${CSUCCESS}=======================================================================${CEND}"
    echo "${CSUCCESS}                CDN / 反向代理 真实访问 IP 管理中心                   ${CEND}"
    echo "${CSUCCESS}=======================================================================${CEND}"
    echo "  当前状态: $(QILNMP_realip_summary)"
    echo "-----------------------------------------------------------------------"
    echo "  1. 设置【全局默认】CDN 真实 IP（整台服务器所有网站共用同一个 CDN）"
    echo "  2. 设置【指定站点】独立真实 IP（同服务器不同网站用不同 CDN / 直连混用）"
    echo "  3. 查看当前各站点真实 IP 生效状态"
    echo "  4. 立即同步更新 Cloudflare 最新回源 IP 段"
    echo "  q. 返回主菜单"
    echo "-----------------------------------------------------------------------"
    read -e -p "请选择操作 [1-4 / q]: " r_choice
    case "${r_choice}" in
      1)
        QILNMP_realip_interactive_configure_target "global"
        ;;
      2)
        local domains=()
        mapfile -t domains < <(QILNMP_tamper_get_domains)
        if [ ${#domains[@]} -eq 0 ]; then
          echo "${CWARNING}【提示】当前未发现任何网站，请先使用 ./vhost.sh 建站，或使用选项 1 配置全局。${CEND}"
        else
          echo
          echo "${CMSG}请选择要单独配置 CDN 真实 IP 的网站：${CEND}"
          local idx=1
          for d in "${domains[@]}"; do
            local det_res det_p det_m tag=""
            det_res=$(QILNMP_realip_detect_domain_cdn "${d}")
            det_p="${det_res%%|*}"
            det_m="${det_res#*|}"
            [ "${det_p}" != "none" ] && tag=" ${CYELLOW}[${det_m}]${CEND}"
            echo -e "  ${idx}. ${d}${tag}"
            idx=$((idx + 1))
          done
          echo "  q. 返回"
          read -e -p "请输入序号 [1-${#domains[@]} / q]: " d_idx
          if [[ "${d_idx}" =~ ^[0-9]+$ ]] && [ "${d_idx}" -ge 1 ] && [ "${d_idx}" -le ${#domains[@]} ]; then
            QILNMP_realip_interactive_configure_target "${domains[$((d_idx - 1))]}"
          fi
        fi
        ;;
      3)
        echo
        QILNMP_realip_status
        ;;
      4)
        QILNMP_realip_sync_cloudflare && QILNMP_realip_refresh_cloudflare_if_used
        ;;
      q|Q)
        break
        ;;
      *)
        echo "${CWARNING}输入无效！${CEND}"
        ;;
    esac
  done
}

QILNMP_realip_refresh_cloudflare_if_used() {
  local updated=0
  if [ -f "${QILNMP_REALIP_GLOBAL_STATE}" ]; then
    local PROVIDER="" HEADER="" MODE=""
    . "${QILNMP_REALIP_GLOBAL_STATE}"
    if [ "${MODE}" == "enabled" ] && [ "${PROVIDER}" == "cloudflare" ]; then
      QILNMP_realip_apply "global" "cloudflare" "${HEADER:-CF-Connecting-IP}" "" "n"
      updated=1
    fi
  fi
  if [ -d "${QILNMP_REALIP_SITES_STATE_DIR}" ]; then
    local sf
    for sf in "${QILNMP_REALIP_SITES_STATE_DIR}"/*.conf; do
      [ -f "${sf}" ] || continue
      local PROVIDER="" HEADER="" MODE="" dom=""
      . "${sf}"
      dom=$(basename "${sf}" .conf)
      if [ "${MODE}" == "enabled" ] && [ "${PROVIDER}" == "cloudflare" ]; then
        QILNMP_realip_apply "${dom}" "cloudflare" "${HEADER:-CF-Connecting-IP}" "" "n"
        updated=1
      fi
    done
  fi
  [ "${updated}" -eq 1 ] && echo "${CSUCCESS}  [✓] 已自动将最新 Cloudflare IP 段同步至当前启用的 Nginx 配置。${CEND}"
  type QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1 && QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1 || true
  return 0
}

QILNMP_realip_cdn_only_state_dir() {
  echo "${QILNMP_SECURITY_ROOT}/cdn_only"
}

QILNMP_realip_cdn_only_state_file() {
  local domain="$1"
  echo "$(QILNMP_realip_cdn_only_state_dir)/${domain}.state"
}

QILNMP_realip_cdn_only_http_conf() {
  echo "${web_install_dir}/conf/security/qilnmp-cdn-origin-http.conf"
}

QILNMP_realip_cdn_only_site_conf() {
  local domain="$1"
  echo "${web_install_dir}/conf/security/cdn-origin/${domain}.conf"
}

QILNMP_realip_cdn_only_is_enabled() {
  local domain="$1"
  local sf
  sf=$(QILNMP_realip_cdn_only_state_file "${domain}")
  [ -f "${sf}" ] && grep -qx 'ENABLED' "${sf}"
}

QILNMP_realip_site_trusted_cidrs() {
  local domain="$1"
  local s_state s_conf g_conf
  s_state=$(QILNMP_realip_site_state_file "${domain}")
  s_conf=$(QILNMP_realip_site_conf_file "${domain}")
  g_conf=$(QILNMP_realip_global_conf_file)

  local target_conf=""
  if [ -f "${s_state}" ]; then
    local MODE="" PROVIDER=""
    . "${s_state}"
    if [ "${MODE}" == "direct" ] || [ "${PROVIDER}" == "direct" ] || [ "${PROVIDER}" == "off" ]; then
      return 0
    fi
    if [ "${MODE}" == "enabled" ] && [ -f "${s_conf}" ]; then
      target_conf="${s_conf}"
    fi
  elif [ "$(QILNMP_realip_global_status)" == "enabled" ] && [ -f "${g_conf}" ]; then
    target_conf="${g_conf}"
  fi

  [ -n "${target_conf}" ] && [ -f "${target_conf}" ] || return 0
  awk '/^[[:space:]]*set_real_ip_from[[:space:]]+/{
    val=$2; sub(/;$/, "", val);
    if (val != "" && val != "0.0.0.0/0" && val != "::/0" && val != "127.0.0.1" && val != "::1") print val;
  }' "${target_conf}" | awk '!seen[$0]++'
}

QILNMP_realip_site_cdn_capable() {
  local domain="$1"
  local cidrs
  cidrs=$(QILNMP_realip_site_trusted_cidrs "${domain}")
  [ -n "${cidrs}" ]
}

QILNMP_realip_cdn_only_sync_all() {
  local main_conf http_conf state_dir vhost_dir
  main_conf=$(QILNMP_realip_main_conf)
  http_conf=$(QILNMP_realip_cdn_only_http_conf)
  state_dir=$(QILNMP_realip_cdn_only_state_dir)
  vhost_dir="${web_install_dir}/conf/vhost"

  [ -f "${main_conf}" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 1

  mkdir -p "$(dirname "${http_conf}")" "${web_install_dir}/conf/security/cdn-origin"

  local active_pairs=""
  if [ -d "${state_dir}" ]; then
    local sf dom cidrs cidr wl_tok
    for sf in "${state_dir}"/*.state; do
      [ -f "${sf}" ] || continue
      grep -qx 'ENABLED' "${sf}" || continue
      dom=$(basename "${sf}" .state)
      [ -f "${vhost_dir}/${dom}.conf" ] || continue
      cidrs=$(QILNMP_realip_site_trusted_cidrs "${dom}")
      [ -n "${cidrs}" ] || continue

      # Build geo CIDR lines for this domain (trusted CDN CIDRs + admin whitelist IPs/CIDRs)
      while IFS= read -r cidr; do
        [ -n "${cidr}" ] && active_pairs="${active_pairs}${dom}|${cidr}"$'\n'
      done <<< "${cidrs}"
      for wl_tok in ${QILNMP_SECURITY_IGNOREIP:-}; do
        [ -n "${wl_tok}" ] && QILNMP_realip_is_valid_cidr "${wl_tok}" && active_pairs="${active_pairs}${dom}|${wl_tok}"$'\n'
      done
    done
  fi

  local res
  CDN_ACTIVE_PAIRS="${active_pairs}" python3 - "${main_conf}" "${http_conf}" "${vhost_dir}" "${web_install_dir}/conf/security/cdn-origin" << 'PYEOF'
import hashlib, glob, os, re

import sys
main_conf, http_conf, vhost_dir, site_conf_dir = sys.argv[1:5]

dom_cidrs = {}
for ln in os.environ.get("CDN_ACTIVE_PAIRS", "").splitlines():
    if "|" not in ln:
        continue
    d, c = ln.split("|", 1)
    d, c = d.strip(), c.strip()
    if d and c:
        lst = dom_cidrs.setdefault(d, [])
        if c not in lst:
            lst.append(c)

def var_id(dom):
    return "qilnmp_cdn_ok_" + hashlib.md5(dom.encode("utf-8")).hexdigest()[:10]

def normalize_server_cdn_block(block_lines, dom):
    cleaned = []
    skip_cdn = False
    for bl in block_lines:
        if "QILNMP_CDN_ORIGIN_BEGIN" in bl:
            skip_cdn = True
            continue
        if skip_cdn:
            if "QILNMP_CDN_ORIGIN_END" in bl:
                skip_cdn = False
            continue
        cleaned.append(bl)
    if not cleaned:
        return cleaned
    first = cleaned[0]
    indent = re.match(r'^(\s*)', first).group(1)
    cdn_block = [
        f"{indent}  # QILNMP_CDN_ORIGIN_BEGIN\n",
        f"{indent}  include security/cdn-origin/{dom}.conf;\n",
        f"{indent}  # QILNMP_CDN_ORIGIN_END\n",
    ]
    if len(cleaned) == 1:
        m = re.match(r'^(.*?\bserver\s*\{)([ \t]*)(.*)$', first, re.S)
        if m:
            return [
                f"{m.group(1)}\n",
                *cdn_block,
                f"{indent}  {m.group(3).rstrip(chr(13) + chr(10)).lstrip()}\n",
            ]
    return [first, *cdn_block, *cleaned[1:]]

def inject_server_cdn_include(raw_text, dom):
    out = []
    brace_depth = 0
    in_server = False
    server_depth = -1
    server_buf = []
    for line in raw_text.splitlines(keepends=True):
        stripped = re.sub(r'#.*$', '', line).strip()
        if not in_server and re.search(r'(?:^|\s)server\s*\{', stripped):
            opens = stripped.count('{')
            closes = stripped.count('}')
            next_depth = brace_depth + opens - closes
            if next_depth <= brace_depth:
                out.extend(normalize_server_cdn_block([line], dom))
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
                out.extend(normalize_server_cdn_block(server_buf, dom))
                server_buf = []
                in_server = False
                server_depth = -1
        else:
            out.append(line)
        brace_depth = next_depth
    if server_buf:
        out.extend(server_buf)
    return "".join(out)

# Write http geo mappings
if dom_cidrs:
    http_lines = ["# Managed by QILNMP realip_security.sh (CDN-only origin protection)\n"]
    for dom in sorted(dom_cidrs):
        vname = var_id(dom)
        http_lines.append(f"geo $realip_remote_addr ${vname} {{\n")
        http_lines.append("  default 0;\n")
        http_lines.append("  127.0.0.1 1;\n")
        http_lines.append("  ::1 1;\n")
        for cidr in dom_cidrs[dom]:
            http_lines.append(f"  {cidr} 1;\n")
        http_lines.append("}\n")
    with open(http_conf, "w", encoding="utf-8", newline="\n") as f:
        f.writelines(http_lines)
else:
    with open(http_conf, "w", encoding="utf-8", newline="\n") as f:
        f.write("# No CDN-only origin locks currently enabled.\n")

# Ensure or keep http include in nginx.conf
with open(main_conf, "r", encoding="utf-8", errors="replace") as f:
    main_orig = f.read()
main_new = main_orig
if dom_cidrs and "QILNMP_CDN_ORIGIN_HTTP_BEGIN" not in main_new:
    if re.search(r'^\s*include\s+(?:[^\s]*/)?vhost/\*\.conf;\s*(?:#.*)?$', main_new, re.M):
        main_new = re.sub(
            r'^(\s*)(include\s+(?:[^\s]*/)?vhost/\*\.conf;\s*(?:#.*)?)$',
            r'\1# QILNMP_CDN_ORIGIN_HTTP_BEGIN\n\1include security/qilnmp-cdn-origin-http.conf;\n\1# QILNMP_CDN_ORIGIN_HTTP_END\n\1\2',
            main_new,
            count=1,
            flags=re.M,
        )
    else:
        main_new = re.sub(
            r'(http\s*\{[^\n]*\n)',
            r'\1  # QILNMP_CDN_ORIGIN_HTTP_BEGIN\n  include security/qilnmp-cdn-origin-http.conf;\n  # QILNMP_CDN_ORIGIN_HTTP_END\n',
            main_new,
            count=1,
        )
if main_new != main_orig:
    with open(main_conf, "w", encoding="utf-8", newline="\n") as f:
        f.write(main_new)

# Sync per-site configs and vhost includes
for vpath in sorted(glob.glob(os.path.join(vhost_dir, "*.conf"))):
    dom = os.path.basename(vpath)[:-5]
    if dom.startswith("0."):
        continue
    with open(vpath, "r", encoding="utf-8", errors="replace") as f:
        v_orig = f.read()
    v_new = v_orig
    site_cf = os.path.join(site_conf_dir, f"{dom}.conf")
    if dom in dom_cidrs:
        vname = var_id(dom)
        with open(site_cf, "w", encoding="utf-8", newline="\n") as f:
            f.write(
                "# Managed by QILNMP realip_security.sh (CDN-only origin lock)\n"
                f"set $qilnmp_cdn_pass \"${vname}\";\n"
                "if ($uri ~* \"^/\\.well-known/\") {\n"
                "  set $qilnmp_cdn_pass \"1\";\n"
                "}\n"
                "if ($qilnmp_cdn_pass = 0) {\n"
                "  return 403;\n"
                "}\n"
            )
        v_new = inject_server_cdn_include(v_new, dom)
    else:
        if "QILNMP_CDN_ORIGIN_BEGIN" in v_new:
            v_new = re.sub(r'[ \t]*# QILNMP_CDN_ORIGIN_BEGIN\n.*?# QILNMP_CDN_ORIGIN_END\n?', '', v_new, flags=re.S)
        if os.path.isfile(site_cf):
            try:
                os.unlink(site_cf)
            except OSError:
                pass
    if v_new != v_orig:
        with open(vpath, "w", encoding="utf-8", newline="\n") as f:
            f.write(v_new)
PYEOF
}

QILNMP_realip_cdn_only_set() {
  local domain="$1"
  local action="$2" # on | off
  QILNMP_security_require_nginx || return 1

  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  [ -f "${vhost_conf}" ] || {
    echo "${CFAILURE}【错误】未找到站点配置文件: ${vhost_conf}${CEND}" >&2
    return 1
  }

  local enable_flag=""
  case "${action,,}" in
    on|enable|1|true) enable_flag="1" ;;
    off|disable|0|false) enable_flag="0" ;;
    *)
      echo "${CFAILURE}【错误】--cdn-only 操作仅支持 on 或 off: ${action}${CEND}" >&2
      return 1
      ;;
  esac

  if [ "${enable_flag}" == "1" ]; then
    local cidrs
    cidrs=$(QILNMP_realip_site_trusted_cidrs "${domain}")
    if [ -z "${cidrs}" ]; then
      echo "${CFAILURE}【错误】站点 [${domain}] 尚未配置具体可信的 CDN 回源网段（compat 通配 0.0.0.0/0 或直连模式无法开启回源锁定）。请先在真实 IP 中选择 Cloudflare 或填写可信 CDN IP 段。${CEND}" >&2
      return 1
    fi
  fi

  local main_conf http_conf state_dir state_file site_conf backup_dir
  main_conf=$(QILNMP_realip_main_conf)
  http_conf=$(QILNMP_realip_cdn_only_http_conf)
  state_dir=$(QILNMP_realip_cdn_only_state_dir)
  state_file=$(QILNMP_realip_cdn_only_state_file "${domain}")
  site_conf=$(QILNMP_realip_cdn_only_site_conf "${domain}")

  backup_dir=$(mktemp -d /tmp/qilnmp-cdnonly-bak.XXXXXX)
  cp -a "${main_conf}" "${backup_dir}/nginx.conf"
  cp -a "${vhost_conf}" "${backup_dir}/vhost.conf"
  [ -f "${http_conf}" ] && cp -a "${http_conf}" "${backup_dir}/http.conf"
  [ -f "${site_conf}" ] && cp -a "${site_conf}" "${backup_dir}/site.conf"
  [ -f "${state_file}" ] && cp -a "${state_file}" "${backup_dir}/state"

  mkdir -p "${state_dir}"
  if [ "${enable_flag}" == "1" ]; then
    echo "ENABLED" > "${state_file}"
  else
    rm -f "${state_file}"
  fi

  QILNMP_realip_cdn_only_sync_all || {
    cp -a "${backup_dir}/nginx.conf" "${main_conf}"
    cp -a "${backup_dir}/vhost.conf" "${vhost_conf}"
    [ -f "${backup_dir}/http.conf" ] && cp -a "${backup_dir}/http.conf" "${http_conf}" || rm -f "${http_conf}"
    [ -f "${backup_dir}/site.conf" ] && cp -a "${backup_dir}/site.conf" "${site_conf}" || rm -f "${site_conf}"
    [ -f "${backup_dir}/state" ] && cp -a "${backup_dir}/state" "${state_file}" || rm -f "${state_file}"
    rm -rf "${backup_dir}"
    return 1
  }

  if ! QILNMP_security_test_nginx || ! QILNMP_security_reload_nginx; then
    cp -a "${backup_dir}/nginx.conf" "${main_conf}"
    cp -a "${backup_dir}/vhost.conf" "${vhost_conf}"
    [ -f "${backup_dir}/http.conf" ] && cp -a "${backup_dir}/http.conf" "${http_conf}" || rm -f "${http_conf}"
    [ -f "${backup_dir}/site.conf" ] && cp -a "${backup_dir}/site.conf" "${site_conf}" || rm -f "${site_conf}"
    [ -f "${backup_dir}/state" ] && cp -a "${backup_dir}/state" "${state_file}" || rm -f "${state_file}"
    QILNMP_security_test_nginx && QILNMP_security_reload_nginx >/dev/null 2>&1
    rm -rf "${backup_dir}"
    echo "${CFAILURE}【错误】Nginx 配置测试失败，已自动回滚 CDN 回源锁定变更！${CEND}" >&2
    return 1
  fi
  rm -rf "${backup_dir}"

  if [ "${enable_flag}" == "1" ]; then
    QILNMP_security_audit "站点 [${domain}] 开启仅允许 CDN 回源锁定 (防绕过 CDN 直连源站)"
    echo "${CSUCCESS}  [✓] 站点 [${domain}] 已开启仅 CDN 回源访问锁定（直连源站将返回 403，ACME 证书续签路径除外）。${CEND}"
  else
    QILNMP_security_audit "站点 [${domain}] 关闭仅允许 CDN 回源锁定"
    echo "${CSUCCESS}  [✓] 站点 [${domain}] 已关闭仅 CDN 回源锁定。${CEND}"
  fi
}
