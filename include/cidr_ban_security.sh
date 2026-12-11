#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 独立持久化 IP 网段黑名单模块 (Nginx 7层 + 系统防火墙双生效)
#          独立于 Fail2ban 临时队列，防 CC 暂停或 Fail2ban 重载不会丢失已封禁网段

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_CIDR_BAN_LIST=${QILNMP_CIDR_BAN_LIST:-${QILNMP_SECURITY_ROOT}/cidr_bans.list}
QILNMP_CIDR_IPTABLES_CHAIN="QILNMP_CIDR_BAN"
QILNMP_CIDR_IP6TABLES_CHAIN="QILNMP_CIDR_BAN6"

QILNMP_cidr_nginx_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-cidr-bans.conf"
}

QILNMP_cidr_detect_fw_backend() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qiE '^Status:[[:space:]]*active'; then
    echo "ufw"
    return 0
  elif command -v firewall-cmd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 && systemctl is-active firewalld >/dev/null 2>&1; then
    echo "firewalld"
    return 0
  elif command -v iptables >/dev/null 2>&1; then
    echo "iptables"
    return 0
  fi
  echo "nginx_only"
}

QILNMP_cidr_normalize() {
  local raw="$1"
  command -v python3 >/dev/null 2>&1 || {
    echo "${CFAILURE}Error: python3 is required to validate CIDR ranges.${CEND}" >&2
    return 1
  }

  python3 - "${raw}" << 'PYEOF'
import ipaddress, re, sys

raw = (sys.argv[1] or "").strip()
if not raw:
    sys.stderr.write("Error: IP 网段不能为空\n")
    sys.exit(1)

# Support shorthand wildcards such as 185.220.101.x / 185.220.101.* -> 185.220.101.0/24
# and 185.220.x.x / 185.220.*.* -> 185.220.0.0/16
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
    sys.stderr.write(f"Error: 无效的 IP 或 CIDR 网段格式: {raw}\n")
    sys.exit(1)

if net.is_loopback or net.is_unspecified or net.is_multicast or net.is_link_local:
    sys.stderr.write(f"Error: 禁止封禁环回/保留网段: {net}\n")
    sys.exit(1)

if net.version == 4 and net.prefixlen < 16:
    sys.stderr.write(f"Error: 为防止误锁过宽范围，IPv4 封禁网段前缀长度最小为 /16（当前 /{net.prefixlen}）\n")
    sys.exit(1)

if net.version == 6 and net.prefixlen < 32:
    sys.stderr.write(f"Error: 为防止误锁过宽范围，IPv6 封禁网段前缀长度最小为 /32（当前 /{net.prefixlen}）\n")
    sys.exit(1)

print(str(net))
PYEOF
}

QILNMP_cidr_check_whitelist_overlap() {
  local cidr="$1"
  local ignoreip="${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}"
  command -v python3 >/dev/null 2>&1 || return 0

  python3 - "${cidr}" "${ignoreip}" << 'PYEOF'
import ipaddress, re, sys

target = ipaddress.ip_network(sys.argv[1], strict=False)
raw_wl = sys.argv[2] or ""
for tok in re.split(r"[,;\s]+", raw_wl.strip()):
    if not tok:
        continue
    try:
        wl_net = ipaddress.ip_network(tok, strict=False)
    except ValueError:
        continue
    if wl_net.is_loopback:
        continue
    if target.version == wl_net.version and target.overlaps(wl_net):
        sys.stderr.write(f"Error: 网段 {target} 与白名单 {wl_net} 重叠，拒绝封禁\n")
        sys.exit(1)
PYEOF
}

QILNMP_cidr_ensure_nginx_include() {
  local main_conf
  main_conf=$(QILNMP_security_main_conf)
  [ -f "${main_conf}" ] || return 1

  if grep -q 'QILNMP_CIDR_BAN_BEGIN' "${main_conf}"; then
    return 0
  fi

  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "${main_conf}" << 'PYEOF'
import re, sys

fp = sys.argv[1]
orig = open(fp, "r", encoding="utf-8", errors="replace").read()
if "QILNMP_CIDR_BAN_BEGIN" in orig:
    sys.exit(0)

if re.search(r'^\s*include\s+vhost/\*\.conf;\s*$', orig, re.M):
    updated = re.sub(
        r'^(\s*)(include\s+vhost/\*\.conf;\s*)$',
        r'\1# QILNMP_CIDR_BAN_BEGIN\n\1include security/qilnmp-cidr-bans.conf;\n\1# QILNMP_CIDR_BAN_END\n\1\2',
        orig,
        count=1,
        flags=re.M,
    )
else:
    updated = re.sub(
        r'(http\s*\{[^\n]*\n)',
        r'\1  # QILNMP_CIDR_BAN_BEGIN\n  include security/qilnmp-cidr-bans.conf;\n  # QILNMP_CIDR_BAN_END\n',
        orig,
        count=1,
    )

if updated != orig:
    open(fp, "w", encoding="utf-8", newline="\n").write(updated)
PYEOF
}

QILNMP_cidr_render_nginx() {
  QILNMP_security_require_nginx || return 1
  local conf_file main_conf
  conf_file=$(QILNMP_cidr_nginx_conf_file)
  main_conf=$(QILNMP_security_main_conf)
  mkdir -p "$(dirname "${conf_file}")"

  local bak_conf bak_main
  bak_conf=$(mktemp /tmp/qilnmp-cidr-conf.XXXXXX)
  bak_main=$(mktemp /tmp/qilnmp-cidr-main.XXXXXX)
  [ -f "${conf_file}" ] && cp -a "${conf_file}" "${bak_conf}"
  [ -f "${main_conf}" ] && cp -a "${main_conf}" "${bak_main}"

  {
    echo "# Managed by QILNMP cidr_ban_security.sh. Do not edit manually."
    if [ -s "${QILNMP_CIDR_BAN_LIST}" ]; then
      while IFS='|' read -r c_cidr c_ts c_note; do
        [ -z "${c_cidr}" ] && continue
        [[ "${c_cidr}" == \#* ]] && continue
        echo "deny ${c_cidr};"
      done < "${QILNMP_CIDR_BAN_LIST}"
    fi
  } > "${conf_file}"

  QILNMP_cidr_ensure_nginx_include || {
    [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${conf_file}" || rm -f "${conf_file}"
    [ -s "${bak_main}" ] && cp -a "${bak_main}" "${main_conf}"
    rm -f "${bak_conf}" "${bak_main}"
    return 1
  }

  if QILNMP_security_test_nginx; then
    QILNMP_security_reload_nginx >/dev/null 2>&1 || true
    rm -f "${bak_conf}" "${bak_main}"
    return 0
  else
    [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${conf_file}" || rm -f "${conf_file}"
    [ -s "${bak_main}" ] && cp -a "${bak_main}" "${main_conf}"
    rm -f "${bak_conf}" "${bak_main}"
    echo "${CFAILURE}Error: nginx configuration test failed after updating CIDR ban list.${CEND}" >&2
    return 1
  fi
}

QILNMP_cidr_fw_sync_all() {
  local backend
  backend=$(QILNMP_cidr_detect_fw_backend)
  case "${backend}" in
    ufw)
      if [ -s "${QILNMP_CIDR_BAN_LIST}" ]; then
        while IFS='|' read -r c_cidr _ _; do
          [ -z "${c_cidr}" ] && continue
          [[ "${c_cidr}" == \#* ]] && continue
          if ! ufw status 2>/dev/null | grep -qF "${c_cidr}"; then
            ufw insert 1 deny from "${c_cidr}" to any comment "qilnmp-cidr-ban" >/dev/null 2>&1 || \
              ufw insert 1 deny from "${c_cidr}" to any >/dev/null 2>&1 || true
          fi
        done < "${QILNMP_CIDR_BAN_LIST}"
      fi
      ;;
    firewalld)
      local changed=0
      if [ -s "${QILNMP_CIDR_BAN_LIST}" ]; then
        while IFS='|' read -r c_cidr _ _; do
          [ -z "${c_cidr}" ] && continue
          [[ "${c_cidr}" == \#* ]] && continue
          local fam="ipv4"
          [[ "${c_cidr}" == *:* ]] && fam="ipv6"
          local rule="rule family=\"${fam}\" source address=\"${c_cidr}\" drop"
          if ! firewall-cmd --permanent --query-rich-rule="${rule}" >/dev/null 2>&1; then
            firewall-cmd --permanent --add-rich-rule="${rule}" >/dev/null 2>&1 && changed=1
          fi
        done < "${QILNMP_CIDR_BAN_LIST}"
      fi
      [ "${changed}" -eq 1 ] && firewall-cmd --reload >/dev/null 2>&1 || true
      ;;
    iptables)
      iptables -N "${QILNMP_CIDR_IPTABLES_CHAIN}" 2>/dev/null || true
      iptables -C INPUT -j "${QILNMP_CIDR_IPTABLES_CHAIN}" 2>/dev/null || iptables -I INPUT 1 -j "${QILNMP_CIDR_IPTABLES_CHAIN}" 2>/dev/null || true
      iptables -F "${QILNMP_CIDR_IPTABLES_CHAIN}" 2>/dev/null || true

      if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -N "${QILNMP_CIDR_IP6TABLES_CHAIN}" 2>/dev/null || true
        ip6tables -C INPUT -j "${QILNMP_CIDR_IP6TABLES_CHAIN}" 2>/dev/null || ip6tables -I INPUT 1 -j "${QILNMP_CIDR_IP6TABLES_CHAIN}" 2>/dev/null || true
        ip6tables -F "${QILNMP_CIDR_IP6TABLES_CHAIN}" 2>/dev/null || true
      fi

      if [ -s "${QILNMP_CIDR_BAN_LIST}" ]; then
        while IFS='|' read -r c_cidr _ _; do
          [ -z "${c_cidr}" ] && continue
          [[ "${c_cidr}" == \#* ]] && continue
          if [[ "${c_cidr}" == *:* ]]; then
            command -v ip6tables >/dev/null 2>&1 && ip6tables -A "${QILNMP_CIDR_IP6TABLES_CHAIN}" -s "${c_cidr}" -j DROP 2>/dev/null || true
          else
            iptables -A "${QILNMP_CIDR_IPTABLES_CHAIN}" -s "${c_cidr}" -j DROP 2>/dev/null || true
          fi
        done < "${QILNMP_CIDR_BAN_LIST}"
      fi
      iptables -A "${QILNMP_CIDR_IPTABLES_CHAIN}" -j RETURN 2>/dev/null || true
      if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -A "${QILNMP_CIDR_IP6TABLES_CHAIN}" -j RETURN 2>/dev/null || true
      fi
      ;;
    *)
      ;;
  esac
}

QILNMP_cidr_fw_remove_one() {
  local cidr="$1"
  local backend
  backend=$(QILNMP_cidr_detect_fw_backend)
  case "${backend}" in
    ufw)
      local guard=0
      while ufw status 2>/dev/null | grep -qF "${cidr}" && [ ${guard} -lt 5 ]; do
        ufw --force delete deny from "${cidr}" to any >/dev/null 2>&1 || break
        guard=$((guard + 1))
      done
      ;;
    firewalld)
      local fam="ipv4"
      [[ "${cidr}" == *:* ]] && fam="ipv6"
      local rule="rule family=\"${fam}\" source address=\"${cidr}\" drop"
      if firewall-cmd --permanent --query-rich-rule="${rule}" >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-rich-rule="${rule}" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
      fi
      ;;
    iptables)
      QILNMP_cidr_fw_sync_all
      ;;
    *)
      ;;
  esac
}

QILNMP_cidr_ban() {
  local raw="$1"
  local note_raw="${2:-}"
  local cidr note now_ts backend

  type QILNMP_security_load_defaults >/dev/null 2>&1 && QILNMP_security_load_defaults
  cidr=$(QILNMP_cidr_normalize "${raw}") || return 1
  QILNMP_cidr_check_whitelist_overlap "${cidr}" || return 1

  note=$(printf '%s' "${note_raw}" | tr -d '|;\r\n'\''"\\`$' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | cut -c1-40)
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  touch "${QILNMP_CIDR_BAN_LIST}"
  chmod 600 "${QILNMP_CIDR_BAN_LIST}" 2>/dev/null || true

  local existed=0
  if grep -qF "${cidr}|" "${QILNMP_CIDR_BAN_LIST}" 2>/dev/null; then
    existed=1
    echo "${CWARNING}网段 ${cidr} 已存在于永久封禁列表中，将重新同步 Nginx 与防火墙规则。${CEND}"
  else
    now_ts=$(date '+%Y-%m-%d %H:%M:%S')
    printf '%s|%s|%s\n' "${cidr}" "${now_ts}" "${note}" >> "${QILNMP_CIDR_BAN_LIST}"
  fi

  QILNMP_cidr_render_nginx || {
    if [ "${existed}" -eq 0 ] && [ -f "${QILNMP_CIDR_BAN_LIST}" ]; then
      local tmp_rb
      tmp_rb=$(mktemp /tmp/qilnmp-cidr-rb.XXXXXX)
      grep -vF "${cidr}|" "${QILNMP_CIDR_BAN_LIST}" > "${tmp_rb}" || true
      mv -f "${tmp_rb}" "${QILNMP_CIDR_BAN_LIST}"
    fi
    return 1
  }
  QILNMP_cidr_fw_sync_all
  backend=$(QILNMP_cidr_detect_fw_backend)

  QILNMP_security_audit "永久封禁 IP 网段: ${cidr} (后端: ${backend}${note:+, 备注: ${note}})"
  echo "${CSUCCESS}CIDR ${cidr} banned permanently (backend: ${backend} + Nginx L7).${CEND}"
}

QILNMP_cidr_unban() {
  local raw="$1"
  local cidr backend
  cidr=$(QILNMP_cidr_normalize "${raw}") || return 1

  if [ -f "${QILNMP_CIDR_BAN_LIST}" ]; then
    local tmp_file
    tmp_file=$(mktemp /tmp/qilnmp-cidr-rm.XXXXXX)
    grep -v "^${cidr}|" "${QILNMP_CIDR_BAN_LIST}" > "${tmp_file}" || true
    mv -f "${tmp_file}" "${QILNMP_CIDR_BAN_LIST}"
    chmod 600 "${QILNMP_CIDR_BAN_LIST}" 2>/dev/null || true
  fi

  QILNMP_cidr_render_nginx || true
  QILNMP_cidr_fw_remove_one "${cidr}"
  backend=$(QILNMP_cidr_detect_fw_backend)

  QILNMP_security_audit "解除封禁 IP 网段: ${cidr} (后端: ${backend})"
  echo "${CSUCCESS}CIDR ${cidr} unbanned from Nginx L7 and ${backend}.${CEND}"
}

QILNMP_cidr_sync() {
  local backend
  QILNMP_cidr_render_nginx || return 1
  QILNMP_cidr_fw_sync_all
  backend=$(QILNMP_cidr_detect_fw_backend)
  echo "${CSUCCESS}CIDR ban list synchronized (backend: ${backend} + Nginx L7).${CEND}"
}

QILNMP_cidr_list() {
  local backend
  backend=$(QILNMP_cidr_detect_fw_backend)
  echo "Detected firewall backend: ${backend} (plus Nginx L7 deny)"
  if [ ! -s "${QILNMP_CIDR_BAN_LIST}" ]; then
    echo "Banned CIDR ranges: none"
    return 0
  fi
  echo "Banned CIDR ranges:"
  while IFS='|' read -r c_cidr c_ts c_note; do
    [ -z "${c_cidr}" ] && continue
    [[ "${c_cidr}" == \#* ]] && continue
    echo "  - ${c_cidr}  [${c_ts}]${c_note:+  (${c_note})}"
  done < "${QILNMP_CIDR_BAN_LIST}"
}
