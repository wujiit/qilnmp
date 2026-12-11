#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 轻量级系统与边缘加固模块
#          1) Nginx 防 IP 直连 & 未知域名静默丢弃 (444 + ssl_reject_handshake on)
#          2) SSH 登录 Fail2ban 防爆破联动 (不改动 sshd_config 防锁死)
#          3) 安全规则配置一键导出备份 (自动剔除面板密码/会话/私钥)

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_HARDENING_CONF=${QILNMP_HARDENING_CONF:-${QILNMP_SECURITY_ROOT}/hardening.conf}
QILNMP_SSHD_JAIL_NAME="qilnmp-sshd"

QILNMP_hardening_load_defaults() {
  STEALTH_ENABLED="${STEALTH_ENABLED:-0}"
  SSHD_F2B_ENABLED="${SSHD_F2B_ENABLED:-0}"
  if [ -r "${QILNMP_HARDENING_CONF}" ]; then
    . "${QILNMP_HARDENING_CONF}"
  fi
}

QILNMP_hardening_save_conf() {
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  cat > "${QILNMP_HARDENING_CONF}" << EOF
# Managed by QILNMP hardening_security.sh. Do not edit manually.
STEALTH_ENABLED='${STEALTH_ENABLED}'
SSHD_F2B_ENABLED='${SSHD_F2B_ENABLED}'
EOF
  chmod 600 "${QILNMP_HARDENING_CONF}" 2>/dev/null || true
}

QILNMP_hardening_stealth_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-stealth.conf"
}

QILNMP_hardening_sshd_jail_file() {
  echo "/etc/fail2ban/jail.d/${QILNMP_SSHD_JAIL_NAME}.conf"
}

QILNMP_hardening_stealth_is_active() {
  QILNMP_hardening_load_defaults
  [ "${STEALTH_ENABLED}" == "1" ] && [ -s "$(QILNMP_hardening_stealth_conf_file)" ]
}

QILNMP_hardening_sshd_is_active() {
  QILNMP_hardening_load_defaults
  if [ "${SSHD_F2B_ENABLED}" == "1" ]; then
    return 0
  fi
  local jf
  jf=$(QILNMP_hardening_sshd_jail_file)
  [ -f "${jf}" ] && grep -qiE '^\s*enabled\s*=\s*true' "${jf}"
}

QILNMP_hardening_ensure_stealth_include() {
  local main_conf
  main_conf=$(QILNMP_security_main_conf)
  [ -f "${main_conf}" ] || return 1

  if grep -q 'QILNMP_STEALTH_BEGIN' "${main_conf}"; then
    return 0
  fi

  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "${main_conf}" << 'PYEOF'
import re, sys

fp = sys.argv[1]
orig = open(fp, "r", encoding="utf-8", errors="replace").read()
if "QILNMP_STEALTH_BEGIN" in orig:
    sys.exit(0)

if re.search(r'^\s*include\s+vhost/\*\.conf;\s*$', orig, re.M):
    updated = re.sub(
        r'^(\s*)(include\s+vhost/\*\.conf;\s*)$',
        r'\1# QILNMP_STEALTH_BEGIN\n\1include security/qilnmp-stealth.conf;\n\1# QILNMP_STEALTH_END\n\1\2',
        orig,
        count=1,
        flags=re.M,
    )
else:
    updated = re.sub(
        r'(http\s*\{[^\n]*\n)',
        r'\1  # QILNMP_STEALTH_BEGIN\n  include security/qilnmp-stealth.conf;\n  # QILNMP_STEALTH_END\n',
        orig,
        count=1,
    )

if updated != orig:
    open(fp, "w", encoding="utf-8", newline="\n").write(updated)
PYEOF
}

QILNMP_hardening_set_stealth() {
  local action="${1,,}"
  QILNMP_hardening_load_defaults
  QILNMP_security_require_nginx || return 1

  local conf_file main_conf vhost_dir
  conf_file=$(QILNMP_hardening_stealth_conf_file)
  main_conf=$(QILNMP_security_main_conf)
  vhost_dir="${web_install_dir}/conf/vhost"
  mkdir -p "$(dirname "${conf_file}")"

  local bak_conf bak_main
  bak_conf=$(mktemp /tmp/qilnmp-stealth-c.XXXXXX)
  bak_main=$(mktemp /tmp/qilnmp-stealth-m.XXXXXX)
  [ -f "${conf_file}" ] && cp -a "${conf_file}" "${bak_conf}"
  [ -f "${main_conf}" ] && cp -a "${main_conf}" "${bak_main}"

  if [ "${action}" == "on" ] || [ "${action}" == "1" ] || [ "${action}" == "enable" ]; then
    # Check for existing default_server conflicts in nginx.conf or vhost/*.conf
    local conflict_file=""
    if grep -qE '^\s*listen\s+[^;]*\bdefault_server\b' "${main_conf}" 2>/dev/null; then
      conflict_file="${main_conf}"
    elif [ -d "${vhost_dir}" ]; then
      conflict_file=$(grep -rlE '^\s*listen\s+[^;]*\bdefault_server\b' "${vhost_dir}"/*.conf 2>/dev/null | head -n 1 || true)
    fi
    if [ -n "${conflict_file}" ]; then
      rm -f "${bak_conf}" "${bak_main}"
      echo "${CFAILURE}Error: ${conflict_file} 已存在 default_server 监听，为避免冲突请先确认后再开启。${CEND}" >&2
      return 1
    fi

    local has_ipv6_80=0 has_ipv6_443=0
    grep -rqE '^\s*listen\s+\[::\]:80\b' "${main_conf}" "${vhost_dir}"/*.conf 2>/dev/null && has_ipv6_80=1
    grep -rqE '^\s*listen\s+\[::\]:443\b' "${main_conf}" "${vhost_dir}"/*.conf 2>/dev/null && has_ipv6_443=1

    local listen80_v6="" listen443_v6=""
    [ "${has_ipv6_80}" -eq 1 ] && listen80_v6="  listen [::]:80 default_server;"$'\n'
    [ "${has_ipv6_443}" -eq 1 ] && listen443_v6="  listen [::]:443 ssl default_server;"$'\n'

    cat > "${conf_file}" << EOF
# Managed by QILNMP hardening_security.sh. Do not edit manually.
server {
  listen 80 default_server;
${listen80_v6}  server_name _;
  if (\$remote_addr != "127.0.0.1") {
    return 444;
  }
  location = /nginx_status {
    stub_status on;
    access_log off;
  }
  location / {
    return 444;
  }
}

server {
  listen 443 ssl default_server;
${listen443_v6}  server_name _;
  ssl_reject_handshake on;
}
EOF

    QILNMP_hardening_ensure_stealth_include || {
      [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${conf_file}" || rm -f "${conf_file}"
      [ -s "${bak_main}" ] && cp -a "${bak_main}" "${main_conf}"
      rm -f "${bak_conf}" "${bak_main}"
      return 1
    }

    if ! QILNMP_security_test_nginx; then
      # Fallback: older Nginx (<1.19.4) might lack ssl_reject_handshake on; retry with HTTP 444 only
      cat > "${conf_file}" << EOF
# Managed by QILNMP hardening_security.sh. Do not edit manually.
server {
  listen 80 default_server;
${listen80_v6}  server_name _;
  if (\$remote_addr != "127.0.0.1") {
    return 444;
  }
  location = /nginx_status {
    stub_status on;
    access_log off;
  }
  location / {
    return 444;
  }
}
EOF
      if ! QILNMP_security_test_nginx; then
        [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${conf_file}" || rm -f "${conf_file}"
        [ -s "${bak_main}" ] && cp -a "${bak_main}" "${main_conf}"
        rm -f "${bak_conf}" "${bak_main}"
        echo "${CFAILURE}Error: nginx configuration test failed while enabling stealth mode.${CEND}" >&2
        return 1
      fi
    fi

    STEALTH_ENABLED="1"
    QILNMP_hardening_save_conf
    QILNMP_security_reload_nginx >/dev/null 2>&1 || true
    rm -f "${bak_conf}" "${bak_main}"
    QILNMP_security_audit "开启 Nginx 防 IP 直连与未知域名静默拒绝 (444)"
    echo "${CSUCCESS}Nginx stealth mode enabled (unknown Host / raw IP -> 444 / reject TLS).${CEND}"
  else
    cat > "${conf_file}" << 'EOF'
# QILNMP Nginx stealth mode is currently disabled.
EOF
    if QILNMP_security_test_nginx; then
      STEALTH_ENABLED="0"
      QILNMP_hardening_save_conf
      QILNMP_security_reload_nginx >/dev/null 2>&1 || true
      rm -f "${bak_conf}" "${bak_main}"
      QILNMP_security_audit "关闭 Nginx 防 IP 直连与未知域名静默拒绝"
      echo "${CSUCCESS}Nginx stealth mode disabled.${CEND}"
    else
      [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${conf_file}" || rm -f "${conf_file}"
      [ -s "${bak_main}" ] && cp -a "${bak_main}" "${main_conf}"
      rm -f "${bak_conf}" "${bak_main}"
      echo "${CFAILURE}Error: nginx configuration test failed while disabling stealth mode.${CEND}" >&2
      return 1
    fi
  fi
}

QILNMP_hardening_detect_ssh_port() {
  local port=""
  if [ -r /etc/ssh/sshd_config ]; then
    port=$(awk '/^[[:space:]]*Port[[:space:]]+[0-9]+/{print $2; exit}' /etc/ssh/sshd_config 2>/dev/null)
  fi
  [ -n "${port}" ] || port="22"
  echo "${port}"
}

QILNMP_hardening_detect_ssh_log_and_backend() {
  if [ -f /var/log/auth.log ]; then
    echo "auto|/var/log/auth.log"
  elif [ -f /var/log/secure ]; then
    echo "auto|/var/log/secure"
  elif command -v journalctl >/dev/null 2>&1; then
    echo "systemd|"
  else
    echo "auto|/var/log/auth.log"
  fi
}

QILNMP_hardening_set_sshd_f2b() {
  local action="${1,,}"
  QILNMP_hardening_load_defaults
  type QILNMP_security_load_defaults >/dev/null 2>&1 && QILNMP_security_load_defaults

  local jail_file bak_jail
  jail_file=$(QILNMP_hardening_sshd_jail_file)
  bak_jail=$(mktemp /tmp/qilnmp-sshd-j.XXXXXX)
  [ -f "${jail_file}" ] && cp -a "${jail_file}" "${bak_jail}"

  if [ "${action}" == "on" ] || [ "${action}" == "1" ] || [ "${action}" == "enable" ]; then
    Ensure_fail2ban_installed || {
      rm -f "${bak_jail}"
      echo "${CFAILURE}Error: fail2ban is not available on this server.${CEND}" >&2
      return 1
    }

    local ssh_port log_info backend logpath banaction
    ssh_port=$(QILNMP_hardening_detect_ssh_port)
    log_info=$(QILNMP_hardening_detect_ssh_log_and_backend)
    backend="${log_info%%|*}"
    logpath="${log_info#*|}"
    banaction=$(QILNMP_security_detect_banaction 2>/dev/null || echo "iptables-multiport")

    mkdir -p "$(dirname "${jail_file}")"
    {
      echo "# Managed by QILNMP hardening_security.sh. Do not edit manually."
      echo "[sshd]"
      echo "enabled = true"
      echo "port = ${ssh_port}"
      echo "filter = sshd"
      echo "backend = ${backend}"
      [ -n "${logpath}" ] && echo "logpath = ${logpath}"
      echo "findtime = 300"
      echo "maxretry = 5"
      echo "bantime = 3600"
      echo "ignoreip = ${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}"
      echo "banaction = ${banaction}"
    } > "${jail_file}"

    if Test_fail2ban_config && Restart_fail2ban_service >/dev/null 2>&1; then
      SSHD_F2B_ENABLED="1"
      QILNMP_hardening_save_conf
      rm -f "${bak_jail}"
      QILNMP_security_audit "开启 SSH (Port ${ssh_port}) Fail2ban 防爆破保护"
      echo "${CSUCCESS}SSH Fail2ban protection enabled (port=${ssh_port}, 5 fails / 300s -> ban 3600s).${CEND}"
    else
      [ -s "${bak_jail}" ] && cp -a "${bak_jail}" "${jail_file}" || rm -f "${jail_file}"
      Restart_fail2ban_service >/dev/null 2>&1 || true
      rm -f "${bak_jail}"
      echo "${CFAILURE}Error: failed to enable SSH Fail2ban jail, rolled back.${CEND}" >&2
      return 1
    fi
  else
    if [ -f "${jail_file}" ]; then
      rm -f "${jail_file}"
      if Test_fail2ban_config; then
        Restart_fail2ban_service >/dev/null 2>&1 || true
      else
        [ -s "${bak_jail}" ] && cp -a "${bak_jail}" "${jail_file}"
        rm -f "${bak_jail}"
        echo "${CFAILURE}Error: failed to reload fail2ban while disabling sshd jail.${CEND}" >&2
        return 1
      fi
    fi
    SSHD_F2B_ENABLED="0"
    QILNMP_hardening_save_conf
    rm -f "${bak_jail}"
    QILNMP_security_audit "关闭 QILNMP 托管的 SSH Fail2ban 规则"
    echo "${CSUCCESS}QILNMP SSH Fail2ban rule disabled.${CEND}"
  fi
}

QILNMP_hardening_sync_sshd_ignoreip() {
  QILNMP_hardening_load_defaults
  [ "${SSHD_F2B_ENABLED:-0}" == "1" ] || return 0
  Fail2ban_server_installed || return 0

  local jail_file
  jail_file=$(QILNMP_hardening_sshd_jail_file)
  [ -f "${jail_file}" ] || return 0

  local ignoreip_val="${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}"
  if grep -q '^ignoreip[[:space:]]*=' "${jail_file}"; then
    sed -i "s|^ignoreip[[:space:]]*=.*|ignoreip = ${ignoreip_val}|" "${jail_file}"
  else
    echo "ignoreip = ${ignoreip_val}" >> "${jail_file}"
  fi
  if Test_fail2ban_config; then
    Restart_fail2ban_service >/dev/null 2>&1 || true
  fi
}

QILNMP_hardening_export_config() {
  local out_file="${1:-/tmp/qilnmp-security-rules-$(date '+%Y%m%d-%H%M%S').tar.gz}"
  command -v python3 >/dev/null 2>&1 || {
    echo "${CFAILURE}Error: python3 is required to export security config.${CEND}" >&2
    return 1
  }
  [ -d "${QILNMP_SECURITY_ROOT}" ] || {
    echo "${CFAILURE}Error: security config directory not found: ${QILNMP_SECURITY_ROOT}${CEND}" >&2
    return 1
  }

  python3 - "${QILNMP_SECURITY_ROOT}" "${out_file}" << 'PYEOF'
import os, sys, tarfile

root_dir, out_path = sys.argv[1:3]
os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
exclude_prefixes = ("panel.", "panel_", "backups", "waf_backups", "tamper_backups", "ip_lookup_cache")

count = 0
with tarfile.open(out_path, "w:gz") as tar:
    for cur, dirs, files in os.walk(root_dir):
        rel_cur = os.path.relpath(cur, root_dir)
        dirs[:] = sorted(d for d in dirs if not d.startswith(exclude_prefixes))
        for fn in sorted(files):
            if fn.startswith(exclude_prefixes):
                continue
            full = os.path.join(cur, fn)
            arc = fn if rel_cur == "." else os.path.join(rel_cur, fn)
            tar.add(full, arcname=arc)
            count += 1
print(f"Exported {count} rule config files to {out_path} (panel credentials/keys excluded).")
PYEOF
}
