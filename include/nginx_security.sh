#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:  QILNMP Nginx + Fail2ban basic security module

QILNMP_SECURITY_NAME=${QILNMP_SECURITY_NAME:-qilnmp-nginx-cc}
QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_SECURITY_SETTINGS_FILE=${QILNMP_SECURITY_SETTINGS_FILE:-${QILNMP_SECURITY_ROOT}/settings.conf}
QILNMP_SECURITY_STATE_FILE=${QILNMP_SECURITY_ROOT}/state.conf
QILNMP_SECURITY_BACKUP_ROOT=${QILNMP_SECURITY_ROOT}/backups
QILNMP_SECURITY_RELATIVE_CONF=${QILNMP_SECURITY_RELATIVE_CONF:-security/qilnmp-security.conf}
QILNMP_SECURITY_TEMPLATE_DIR=${oneinstack_dir}/config/security

QILNMP_security_load_settings() {
  if [ -r "${QILNMP_SECURITY_SETTINGS_FILE}" ]; then
    . "${QILNMP_SECURITY_SETTINGS_FILE}"
  fi
  QILNMP_SECURITY_RATE=${QILNMP_SECURITY_RATE:-15r/s}
  QILNMP_SECURITY_BURST=${QILNMP_SECURITY_BURST:-30}
  QILNMP_SECURITY_CONN=${QILNMP_SECURITY_CONN:-30}
  QILNMP_SECURITY_FINDTIME=${QILNMP_SECURITY_FINDTIME:-60}
  QILNMP_SECURITY_MAXRETRY=${QILNMP_SECURITY_MAXRETRY:-20}
  QILNMP_SECURITY_BANTIME=${QILNMP_SECURITY_BANTIME:-3600}
  QILNMP_SECURITY_IGNOREIP=${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}
  QILNMP_SECURITY_BAN_MODE=${QILNMP_SECURITY_BAN_MODE:-auto}
  QILNMP_SECURITY_LOGPATH=${QILNMP_SECURITY_LOGPATH:-${wwwlogs_dir}/*nginx.log}
  QILNMP_SECURITY_SENSITIVE_PATHS=${QILNMP_SECURITY_SENSITIVE_PATHS:-}
  QILNMP_SECURITY_SENSITIVE_RATE=${QILNMP_SECURITY_SENSITIVE_RATE:-3r/s}
  QILNMP_SECURITY_SENSITIVE_BURST=${QILNMP_SECURITY_SENSITIVE_BURST:-5}
  QILNMP_TAMPER_PROTECT_DIRS=${QILNMP_TAMPER_PROTECT_DIRS:-wp-content/uploads,uploads,upload,attachment,attachments,static,data/attachment,runtime}
}

QILNMP_security_load_settings

QILNMP_security_save_settings() {
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  cat > "${QILNMP_SECURITY_SETTINGS_FILE}" << EOF
# Managed by QILNMP security.sh. Safe key-value defaults for CLI and Web panel.
QILNMP_SECURITY_RATE="\${QILNMP_SECURITY_RATE:-${QILNMP_SECURITY_RATE}}"
QILNMP_SECURITY_BURST="\${QILNMP_SECURITY_BURST:-${QILNMP_SECURITY_BURST}}"
QILNMP_SECURITY_CONN="\${QILNMP_SECURITY_CONN:-${QILNMP_SECURITY_CONN}}"
QILNMP_SECURITY_FINDTIME="\${QILNMP_SECURITY_FINDTIME:-${QILNMP_SECURITY_FINDTIME}}"
QILNMP_SECURITY_MAXRETRY="\${QILNMP_SECURITY_MAXRETRY:-${QILNMP_SECURITY_MAXRETRY}}"
QILNMP_SECURITY_BANTIME="\${QILNMP_SECURITY_BANTIME:-${QILNMP_SECURITY_BANTIME}}"
QILNMP_SECURITY_IGNOREIP="\${QILNMP_SECURITY_IGNOREIP:-${QILNMP_SECURITY_IGNOREIP}}"
QILNMP_SECURITY_BAN_MODE="\${QILNMP_SECURITY_BAN_MODE:-${QILNMP_SECURITY_BAN_MODE}}"
QILNMP_SECURITY_LOGPATH="\${QILNMP_SECURITY_LOGPATH:-${QILNMP_SECURITY_LOGPATH}}"
QILNMP_SECURITY_SENSITIVE_PATHS="\${QILNMP_SECURITY_SENSITIVE_PATHS:-${QILNMP_SECURITY_SENSITIVE_PATHS}}"
QILNMP_SECURITY_SENSITIVE_RATE="\${QILNMP_SECURITY_SENSITIVE_RATE:-${QILNMP_SECURITY_SENSITIVE_RATE}}"
QILNMP_SECURITY_SENSITIVE_BURST="\${QILNMP_SECURITY_SENSITIVE_BURST:-${QILNMP_SECURITY_SENSITIVE_BURST}}"
QILNMP_TAMPER_PROTECT_DIRS="\${QILNMP_TAMPER_PROTECT_DIRS:-${QILNMP_TAMPER_PROTECT_DIRS}}"
EOF
  chmod 600 "${QILNMP_SECURITY_SETTINGS_FILE}" 2>/dev/null || true
}

QILNMP_security_is_valid_rate() {
  [[ "$1" =~ ^[1-9][0-9]*r/[sm]$ ]]
}

QILNMP_security_is_valid_int_range() {
  local val="$1" min_v="$2" max_v="$3"
  [[ "${val}" =~ ^[0-9]+$ ]] || return 1
  [ "${val}" -ge "${min_v}" ] && [ "${val}" -le "${max_v}" ]
}

QILNMP_security_is_positive_int() {
  local val="$1" min_v="${2:-1}" max_v="${3:-2147483647}" label="${4:-value}"
  if ! QILNMP_security_is_valid_int_range "${val}" "${min_v}" "${max_v}"; then
    echo "${CFAILURE}Error: ${label} must be an integer between ${min_v} and ${max_v}: ${val}${CEND}" >&2
    return 1
  fi
}

QILNMP_security_is_valid_bantime() {
  local val="$1"
  [ "${val}" == "-1" ] && return 0
  QILNMP_security_is_valid_int_range "${val}" 10 31536000
}

QILNMP_security_is_valid_ip() {
  local token="$1"
  if [[ "${token}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    local o1 o2 o3 o4
    IFS='.' read -r o1 o2 o3 o4 <<< "${token}"
    [ "${o1}" -le 255 ] && [ "${o2}" -le 255 ] && [ "${o3}" -le 255 ] && [ "${o4}" -le 255 ] && return 0
    return 1
  elif [[ "${token}" =~ ^[0-9A-Fa-f:]+$ ]] && [[ "${token}" == *:* ]]; then
    return 0
  fi
  return 1
}

QILNMP_security_is_valid_ip_or_cidr() {
  local token="$1"
  if [[ "${token}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]]; then
    local ip_part="${token%%/*}"
    local o1 o2 o3 o4
    IFS='.' read -r o1 o2 o3 o4 <<< "${ip_part}"
    [ "${o1}" -le 255 ] && [ "${o2}" -le 255 ] && [ "${o3}" -le 255 ] && [ "${o4}" -le 255 ] && return 0
    return 1
  elif [[ "${token}" =~ ^[0-9A-Fa-f:]+(/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8]))?$ ]] && [[ "${token}" == *:* ]]; then
    return 0
  fi
  return 1
}

QILNMP_security_validate_ignoreip() {
  local raw="$1"
  local normalized token
  local tokens=()
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ')
  IFS=' ' read -r -a tokens <<< "${normalized}"
  for token in "${tokens[@]}"; do
    [ -z "${token}" ] && continue
    QILNMP_security_is_valid_ip_or_cidr "${token}" || {
      echo "${CFAILURE}Error: invalid whitelist IP/CIDR: ${token}${CEND}" >&2
      return 1
    }
    list+=("${token}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    list=("127.0.0.1/8")
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ' ' -
}

QILNMP_security_validate_logpath() {
  local raw="$1"
  local normalized token
  local tokens=()
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ')
  IFS=' ' read -r -a tokens <<< "${normalized}"
  for token in "${tokens[@]}"; do
    [ -z "${token}" ] && continue
    if [[ "${token}" == *".."* ]] || [[ ! "${token}" =~ ^/[A-Za-z0-9_./*-]+\.log$ ]]; then
      echo "${CFAILURE}Error: invalid log path pattern (must start with /, end with .log, and contain no ..): ${token}${CEND}" >&2
      return 1
    fi
    list+=("${token}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    echo "${CFAILURE}Error: logpath cannot be empty.${CEND}" >&2
    return 1
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ' ' -
}

QILNMP_security_validate_sensitive_paths() {
  local raw="$1"
  local normalized token
  local tokens=()
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ')
  IFS=' ' read -r -a tokens <<< "${normalized}"
  for token in "${tokens[@]}"; do
    [ -z "${token}" ] && continue
    if [[ "${token}" == *".."* ]] || [[ ! "${token}" =~ ^/[A-Za-z0-9_./-]*$ ]]; then
      echo "${CFAILURE}Error: invalid sensitive URI path (must start with / and only contain [A-Za-z0-9_./-]): ${token}${CEND}" >&2
      return 1
    fi
    list+=("${token}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    echo ""
    return 0
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_security_main_conf() {
  echo "${web_install_dir}/conf/nginx.conf"
}

QILNMP_security_conf_file() {
  echo "${web_install_dir}/conf/${QILNMP_SECURITY_RELATIVE_CONF}"
}

QILNMP_security_ban_ips_file() {
  echo "${web_install_dir}/conf/security/qilnmp-ban-ips.conf"
}

QILNMP_security_path_cc_conf_file() {
  echo "${web_install_dir}/conf/security/qilnmp-path-cc.conf"
}

QILNMP_security_conf_dir() {
  echo "$(dirname "$(QILNMP_security_conf_file)")"
}

QILNMP_security_jail_file() {
  echo "/etc/fail2ban/jail.d/${QILNMP_SECURITY_NAME}.conf"
}

QILNMP_security_filter_file() {
  echo "/etc/fail2ban/filter.d/${QILNMP_SECURITY_NAME}.conf"
}

QILNMP_security_ban_action_file() {
  echo "/etc/fail2ban/action.d/qilnmp-nginx-ban.conf"
}

QILNMP_security_logpath() {
  echo "${QILNMP_SECURITY_LOGPATH:-${wwwlogs_dir}/*nginx.log}"
}

QILNMP_security_current_status() {
  if [ -e "${QILNMP_SECURITY_STATE_FILE}" ]; then
    . "${QILNMP_SECURITY_STATE_FILE}"
    echo "${STATUS:-unknown}"
  elif [ -e "$(QILNMP_security_conf_file)" ] && [ -e "$(QILNMP_security_jail_file)" ]; then
    echo "installed"
  else
    echo "not-installed"
  fi
}

QILNMP_security_write_state() {
  local status=$1
  local backup_dir=$2

  mkdir -p "${QILNMP_SECURITY_ROOT}"
  cat > "${QILNMP_SECURITY_STATE_FILE}" << EOF
STATUS='${status}'
WEB_INSTALL_DIR='${web_install_dir}'
NGINX_MAIN_CONF='$(QILNMP_security_main_conf)'
SECURITY_CONF='$(QILNMP_security_conf_file)'
FAIL2BAN_JAIL='$(QILNMP_security_jail_file)'
FAIL2BAN_FILTER='$(QILNMP_security_filter_file)'
LOGPATH='$(QILNMP_security_logpath)'
BACKUP_DIR='${backup_dir}'
RATE='${QILNMP_SECURITY_RATE}'
BURST='${QILNMP_SECURITY_BURST}'
CONN='${QILNMP_SECURITY_CONN}'
FINDTIME='${QILNMP_SECURITY_FINDTIME}'
MAXRETRY='${QILNMP_SECURITY_MAXRETRY}'
BANTIME='${QILNMP_SECURITY_BANTIME}'
IGNOREIP='${QILNMP_SECURITY_IGNOREIP}'
BAN_MODE='${QILNMP_SECURITY_BAN_MODE}'
BAN_IPS_FILE='$(QILNMP_security_ban_ips_file)'
PATH_CC_CONF='$(QILNMP_security_path_cc_conf_file)'
SENSITIVE_PATHS='${QILNMP_SECURITY_SENSITIVE_PATHS}'
SENSITIVE_RATE='${QILNMP_SECURITY_SENSITIVE_RATE}'
SENSITIVE_BURST='${QILNMP_SECURITY_SENSITIVE_BURST}'
BAN_ACTION_FILE='$(QILNMP_security_ban_action_file)'
EOF
}

QILNMP_security_backup_context() {
  local backup_dir=$1
  local main_conf
  local security_conf
  local ban_ips_file
  local path_cc_conf
  local jail_file
  local filter_file
  local ban_action_file

  main_conf=$(QILNMP_security_main_conf)
  security_conf=$(QILNMP_security_conf_file)
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  path_cc_conf=$(QILNMP_security_path_cc_conf_file)
  jail_file=$(QILNMP_security_jail_file)
  filter_file=$(QILNMP_security_filter_file)
  ban_action_file=$(QILNMP_security_ban_action_file)

  mkdir -p "${backup_dir}"
  cat > "${backup_dir}/manifest.conf" << EOF
HAS_MAIN_CONF=0
HAS_SECURITY_CONF=0
HAS_BAN_IPS=0
HAS_PATH_CC=0
HAS_JAIL=0
HAS_FILTER=0
HAS_BAN_ACTION=0
HAS_STATE=0
EOF

  if [ -e "${main_conf}" ]; then
    cp -a "${main_conf}" "${backup_dir}/nginx.conf"
    sed -i "s@^HAS_MAIN_CONF=0@HAS_MAIN_CONF=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${security_conf}" ]; then
    cp -a "${security_conf}" "${backup_dir}/qilnmp-security.conf"
    sed -i "s@^HAS_SECURITY_CONF=0@HAS_SECURITY_CONF=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${ban_ips_file}" ]; then
    cp -a "${ban_ips_file}" "${backup_dir}/qilnmp-ban-ips.conf"
    sed -i "s@^HAS_BAN_IPS=0@HAS_BAN_IPS=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${path_cc_conf}" ]; then
    cp -a "${path_cc_conf}" "${backup_dir}/qilnmp-path-cc.conf"
    sed -i "s@^HAS_PATH_CC=0@HAS_PATH_CC=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${jail_file}" ]; then
    cp -a "${jail_file}" "${backup_dir}/qilnmp-nginx-cc.jail.conf"
    sed -i "s@^HAS_JAIL=0@HAS_JAIL=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${filter_file}" ]; then
    cp -a "${filter_file}" "${backup_dir}/qilnmp-nginx-cc.filter.conf"
    sed -i "s@^HAS_FILTER=0@HAS_FILTER=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${ban_action_file}" ]; then
    cp -a "${ban_action_file}" "${backup_dir}/qilnmp-nginx-ban.action.conf"
    sed -i "s@^HAS_BAN_ACTION=0@HAS_BAN_ACTION=1@" "${backup_dir}/manifest.conf"
  fi
  if [ -e "${QILNMP_SECURITY_STATE_FILE}" ]; then
    cp -a "${QILNMP_SECURITY_STATE_FILE}" "${backup_dir}/state.conf"
    sed -i "s@^HAS_STATE=0@HAS_STATE=1@" "${backup_dir}/manifest.conf"
  fi
}

QILNMP_security_restore_context() {
  local backup_dir=$1
  local main_conf
  local security_conf
  local ban_ips_file
  local path_cc_conf
  local jail_file
  local filter_file
  local ban_action_file

  [ -e "${backup_dir}/manifest.conf" ] || return 1
  . "${backup_dir}/manifest.conf"

  main_conf=$(QILNMP_security_main_conf)
  security_conf=$(QILNMP_security_conf_file)
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  path_cc_conf=$(QILNMP_security_path_cc_conf_file)
  jail_file=$(QILNMP_security_jail_file)
  filter_file=$(QILNMP_security_filter_file)
  ban_action_file=$(QILNMP_security_ban_action_file)

  if [ "${HAS_MAIN_CONF}" == '1' ] && [ -e "${backup_dir}/nginx.conf" ]; then
    cp -a "${backup_dir}/nginx.conf" "${main_conf}"
  fi

  if [ "${HAS_SECURITY_CONF}" == '1' ] && [ -e "${backup_dir}/qilnmp-security.conf" ]; then
    mkdir -p "$(dirname "${security_conf}")"
    cp -a "${backup_dir}/qilnmp-security.conf" "${security_conf}"
  else
    rm -f "${security_conf}"
  fi

  if [ "${HAS_BAN_IPS}" == '1' ] && [ -e "${backup_dir}/qilnmp-ban-ips.conf" ]; then
    mkdir -p "$(dirname "${ban_ips_file}")"
    cp -a "${backup_dir}/qilnmp-ban-ips.conf" "${ban_ips_file}"
  else
    rm -f "${ban_ips_file}"
  fi

  if [ "${HAS_PATH_CC}" == '1' ] && [ -e "${backup_dir}/qilnmp-path-cc.conf" ]; then
    mkdir -p "$(dirname "${path_cc_conf}")"
    cp -a "${backup_dir}/qilnmp-path-cc.conf" "${path_cc_conf}"
  else
    rm -f "${path_cc_conf}"
  fi

  if [ "${HAS_JAIL}" == '1' ] && [ -e "${backup_dir}/qilnmp-nginx-cc.jail.conf" ]; then
    mkdir -p "$(dirname "${jail_file}")"
    cp -a "${backup_dir}/qilnmp-nginx-cc.jail.conf" "${jail_file}"
  else
    rm -f "${jail_file}"
  fi

  if [ "${HAS_FILTER}" == '1' ] && [ -e "${backup_dir}/qilnmp-nginx-cc.filter.conf" ]; then
    mkdir -p "$(dirname "${filter_file}")"
    cp -a "${backup_dir}/qilnmp-nginx-cc.filter.conf" "${filter_file}"
  else
    rm -f "${filter_file}"
  fi

  if [ "${HAS_BAN_ACTION}" == '1' ] && [ -e "${backup_dir}/qilnmp-nginx-ban.action.conf" ]; then
    mkdir -p "$(dirname "${ban_action_file}")"
    cp -a "${backup_dir}/qilnmp-nginx-ban.action.conf" "${ban_action_file}"
  else
    rm -f "${ban_action_file}"
  fi

  if [ "${HAS_STATE}" == '1' ] && [ -e "${backup_dir}/state.conf" ]; then
    mkdir -p "${QILNMP_SECURITY_ROOT}"
    cp -a "${backup_dir}/state.conf" "${QILNMP_SECURITY_STATE_FILE}"
  else
    rm -f "${QILNMP_SECURITY_STATE_FILE}"
  fi
}

QILNMP_security_transaction_dir() {
  mktemp -d /tmp/qilnmp-security.XXXXXX
}

QILNMP_security_persistent_backup_dir() {
  local backup_dir

  mkdir -p "${QILNMP_SECURITY_BACKUP_ROOT}"
  backup_dir=${QILNMP_SECURITY_BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)
  mkdir -p "${backup_dir}"
  echo "${backup_dir}"
}

QILNMP_security_detect_banaction() {
  if [ "${PM}" == 'apt-get' ] && command -v ufw >/dev/null 2>&1 && ufw status | grep -wq active; then
    echo "ufw"
    return 0
  elif [ "${PM}" == 'yum' ] && command -v firewall-cmd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 && systemctl is-active firewalld >/dev/null 2>&1; then
    echo "firewallcmd-ipset"
    return 0
  elif command -v iptables >/dev/null 2>&1; then
    echo "iptables-multiport"
    return 0
  else
    return 1
  fi
}

QILNMP_security_existing_banaction() {
  local jail_file

  jail_file=$(QILNMP_security_jail_file)
  [ -e "${jail_file}" ] || return 1
  awk -F= '/^[[:space:]]*banaction[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}' "${jail_file}"
}

QILNMP_security_resolve_ban_mode() {
  local requested="${QILNMP_SECURITY_BAN_MODE:-auto}"

  case "${requested}" in
    firewall|nginx|both)
      echo "${requested}"
      return 0
      ;;
    auto|*)
      if type QILNMP_realip_any_active >/dev/null 2>&1 && QILNMP_realip_any_active; then
        if QILNMP_security_detect_banaction >/dev/null 2>&1; then
          echo "both"
        else
          echo "nginx"
        fi
      else
        if QILNMP_security_detect_banaction >/dev/null 2>&1; then
          echo "firewall"
        else
          echo "nginx"
        fi
      fi
      ;;
  esac
}

QILNMP_security_resolve_banaction() {
  local mode=$1
  local ban_mode=$2
  local banaction

  if [ "${ban_mode}" == "nginx" ]; then
    echo "qilnmp-nginx-ban"
    return 0
  fi

  banaction=$(QILNMP_security_detect_banaction 2>/dev/null) && {
    echo "${banaction}"
    return 0
  }

  if [ "${mode}" != 'enabled' ]; then
    banaction=$(QILNMP_security_existing_banaction 2>/dev/null)
    [ -n "${banaction}" ] || banaction=iptables-multiport
    echo "${banaction}"
    return 0
  fi

  echo "${CFAILURE}Error: no supported fail2ban banaction backend detected. Enable ufw/firewalld or use QILNMP_SECURITY_BAN_MODE=nginx.${CEND}" >&2
  return 1
}

QILNMP_security_require_nginx() {
  local main_conf

  . "${oneinstack_dir}/include/check_dir.sh"
  main_conf=$(QILNMP_security_main_conf)

  [ -n "${web_install_dir}" ] || {
    echo "${CFAILURE}Error: Nginx/Tengine/OpenResty was not detected.${CEND}"
    return 1
  }
  [ -x "${web_install_dir}/sbin/nginx" ] || {
    echo "${CFAILURE}Error: ${web_install_dir}/sbin/nginx not found.${CEND}"
    return 1
  }
  [ -e "${main_conf}" ] || {
    echo "${CFAILURE}Error: Nginx main config not found: ${main_conf}${CEND}"
    return 1
  }
}

QILNMP_security_render_path_cc_conf() {
  local mode=$1
  local path_cc_conf
  path_cc_conf=$(QILNMP_security_path_cc_conf_file)
  mkdir -p "$(dirname "${path_cc_conf}")"

  if [ "${mode}" != 'enabled' ] || [ -z "${QILNMP_SECURITY_SENSITIVE_PATHS}" ]; then
    cat > "${path_cc_conf}" << 'EOF'
# Managed by QILNMP security.sh. No sensitive path rate limits configured.
EOF
    return 0
  fi

  local regex_parts=()
  local item escaped
  local old_ifs="${IFS}"
  IFS=','
  for item in ${QILNMP_SECURITY_SENSITIVE_PATHS}; do
    [ -z "${item}" ] && continue
    escaped="${item//./\\.}"
    if [ "${item}" == "/" ]; then
      regex_parts+=("/\$")
    elif [[ "${item}" == */ ]]; then
      regex_parts+=("${escaped}")
    else
      regex_parts+=("${escaped}(\$|/)")
    fi
  done
  IFS="${old_ifs}"

  if [ ${#regex_parts[@]} -eq 0 ]; then
    cat > "${path_cc_conf}" << 'EOF'
# Managed by QILNMP security.sh. No sensitive path rate limits configured.
EOF
    return 0
  fi

  local joined_regex
  joined_regex=$(IFS='|'; echo "${regex_parts[*]}")

  cat > "${path_cc_conf}" << EOF
# Managed by QILNMP security.sh. Sensitive path rate limiting.
map \$uri \$qilnmp_sensitive_key {
  default "";
  "~*^(${joined_regex})" \$binary_remote_addr;
}
limit_req_zone \$qilnmp_sensitive_key zone=qilnmp_path_cc:10m rate=${QILNMP_SECURITY_SENSITIVE_RATE};
limit_req zone=qilnmp_path_cc burst=${QILNMP_SECURITY_SENSITIVE_BURST} nodelay;
EOF
}

QILNMP_security_render_nginx_conf() {
  local mode=$1
  local security_conf
  local ban_ips_file

  security_conf=$(QILNMP_security_conf_file)
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  mkdir -p "$(dirname "${security_conf}")"
  touch "${ban_ips_file}"
  QILNMP_security_render_path_cc_conf "${mode}"

  if [ "${mode}" == 'enabled' ]; then
    sed \
      -e "s|@RATE@|${QILNMP_SECURITY_RATE}|g" \
      -e "s|@BURST@|${QILNMP_SECURITY_BURST}|g" \
      -e "s|@CONN@|${QILNMP_SECURITY_CONN}|g" \
      "${QILNMP_SECURITY_TEMPLATE_DIR}/nginx-qilnmp-cc.conf.tpl" > "${security_conf}"
  else
    cat > "${security_conf}" << EOF
# QILNMP security module is disabled.
# The include remains in place so it can be re-enabled safely.
EOF
  fi
}

QILNMP_security_render_fail2ban_filter() {
  local filter_file

  filter_file=$(QILNMP_security_filter_file)
  mkdir -p "$(dirname "${filter_file}")"
  cp -f "${QILNMP_SECURITY_TEMPLATE_DIR}/fail2ban-qilnmp-nginx-cc.filter" "${filter_file}"
}

QILNMP_security_render_fail2ban_action() {
  local action_file
  local ban_ips_file
  local ban_dir
  local nginx_test_cmd
  local nginx_reload_cmd

  local nginx_test_esc
  local nginx_reload_esc

  QILNMP_security_ensure_ban_ips_include || return 1

  action_file=$(QILNMP_security_ban_action_file)
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  ban_dir=$(dirname "${ban_ips_file}")
  nginx_test_cmd="${web_install_dir}/sbin/nginx -t >/dev/null 2>&1"
  nginx_reload_cmd="${web_install_dir}/sbin/nginx -s reload >/dev/null 2>&1"
  nginx_test_esc="${nginx_test_cmd//&/\\&}"
  nginx_reload_esc="${nginx_reload_cmd//&/\\&}"

  mkdir -p "$(dirname "${action_file}")"
  sed \
    -e "s|@BAN_DIR@|${ban_dir}|g" \
    -e "s|@BAN_FILE@|${ban_ips_file}|g" \
    -e "s|@NGINX_TEST@|${nginx_test_esc}|g" \
    -e "s|@NGINX_RELOAD@|${nginx_reload_esc}|g" \
    "${QILNMP_SECURITY_TEMPLATE_DIR}/fail2ban-qilnmp-nginx-ban.conf.tpl" > "${action_file}"
}

QILNMP_security_render_fail2ban_jail() {
  local mode=$1
  local jail_file
  local enabled_flag=false
  local ban_mode
  local banaction
  local action_val

  jail_file=$(QILNMP_security_jail_file)
  ban_mode=$(QILNMP_security_resolve_ban_mode)
  banaction=$(QILNMP_security_resolve_banaction "${mode}" "${ban_mode}") || return 1
  [ "${mode}" == 'enabled' ] && enabled_flag=true
  mkdir -p "$(dirname "${jail_file}")"

  case "${ban_mode}" in
    nginx)
      action_val="qilnmp-nginx-ban"
      ;;
    both)
      action_val="%(action_)s\n         qilnmp-nginx-ban"
      ;;
    firewall|*)
      action_val="%(action_)s"
      ;;
  esac

  awk \
    -v enabled="${enabled_flag}" \
    -v logpath="$(QILNMP_security_logpath)" \
    -v findtime="${QILNMP_SECURITY_FINDTIME}" \
    -v maxretry="${QILNMP_SECURITY_MAXRETRY}" \
    -v bantime="${QILNMP_SECURITY_BANTIME}" \
    -v ignoreip="${QILNMP_SECURITY_IGNOREIP}" \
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
    }' "${QILNMP_SECURITY_TEMPLATE_DIR}/fail2ban-qilnmp-nginx-cc.conf.tpl" > "${jail_file}"
}

QILNMP_security_ensure_ban_ips_include() {
  local main_conf ban_ips_file tmp_conf

  main_conf=$(QILNMP_security_main_conf)
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  [ -f "${main_conf}" ] || return 1

  mkdir -p "$(dirname "${ban_ips_file}")"
  touch "${ban_ips_file}"

  grep -q 'QILNMP_BAN_IPS_BEGIN' "${main_conf}" && return 0
  grep -q 'include[[:space:]]\+security/qilnmp-ban-ips\.conf;' "${main_conf}" && return 0

  tmp_conf=$(mktemp /tmp/qilnmp-banips-conf.XXXXXX)
  awk '
    BEGIN { inserted=0 }
    /^[[:space:]]*include[[:space:]]+([^[:space:]]*\/)?vhost\/\*\.conf;[[:space:]]*(#.*)?$/ && inserted==0 {
      print "  # QILNMP_BAN_IPS_BEGIN"
      print "  include security/qilnmp-ban-ips.conf;"
      print "  # QILNMP_BAN_IPS_END"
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
        print "  # QILNMP_BAN_IPS_BEGIN"
        print "  include security/qilnmp-ban-ips.conf;"
        print "  # QILNMP_BAN_IPS_END"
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
      echo "${CFAILURE}Error: failed to insert QILNMP ban-ips include into ${main_conf}.${CEND}" >&2
      return 1
    }
  }
  cat "${tmp_conf}" > "${main_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_security_remove_ban_ips_include() {
  local main_conf tmp_conf

  main_conf=$(QILNMP_security_main_conf)
  [ -f "${main_conf}" ] || return 0
  tmp_conf=$(mktemp /tmp/qilnmp-banips-conf.XXXXXX)
  if grep -q 'QILNMP_BAN_IPS_BEGIN' "${main_conf}" && grep -q 'QILNMP_BAN_IPS_END' "${main_conf}"; then
    sed '/QILNMP_BAN_IPS_BEGIN/,/QILNMP_BAN_IPS_END/d' "${main_conf}" > "${tmp_conf}"
  else
    sed '/^[[:space:]]*include[[:space:]]\+security\/qilnmp-ban-ips\.conf;[[:space:]]*$/d' "${main_conf}" > "${tmp_conf}"
  fi
  cat "${tmp_conf}" > "${main_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_security_ensure_include() {
  local main_conf
  local tmp_conf

  main_conf=$(QILNMP_security_main_conf)
  grep -q 'QILNMP_SECURITY_BEGIN' "${main_conf}" && return 0
  grep -q 'include security/qilnmp-security.conf;' "${main_conf}" && return 0

  tmp_conf=$(mktemp /tmp/qilnmp-nginx-conf.XXXXXX)
  awk '
    BEGIN { inserted=0 }
    /^[[:space:]]*include[[:space:]]+vhost\/\*\.conf;[[:space:]]*$/ && inserted==0 {
      print "  # QILNMP_SECURITY_BEGIN"
      print "  include security/qilnmp-security.conf;"
      print "  # QILNMP_SECURITY_END"
      inserted=1
    }
    { print }
    END {
      if (inserted==0) {
        exit 1
      }
    }
  ' "${main_conf}" > "${tmp_conf}" || {
    rm -f "${tmp_conf}"
    echo "${CFAILURE}Error: failed to insert QILNMP security include into ${main_conf}.${CEND}"
    return 1
  }
  cat "${tmp_conf}" > "${main_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_security_remove_include() {
  local main_conf
  local tmp_conf

  main_conf=$(QILNMP_security_main_conf)
  tmp_conf=$(mktemp /tmp/qilnmp-nginx-conf.XXXXXX)
  if grep -q 'QILNMP_SECURITY_BEGIN' "${main_conf}"; then
    sed '/QILNMP_SECURITY_BEGIN/,/QILNMP_SECURITY_END/d' "${main_conf}" > "${tmp_conf}"
  else
    sed '/^[[:space:]]*include[[:space:]]\+security\/qilnmp-security\.conf;[[:space:]]*$/d' "${main_conf}" > "${tmp_conf}"
  fi
  cat "${tmp_conf}" > "${main_conf}"
  rm -f "${tmp_conf}"
}

QILNMP_security_test_nginx() {
  "${web_install_dir}/sbin/nginx" -t >/dev/null 2>&1
}

QILNMP_security_reload_nginx() {
  if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files 2>/dev/null | grep -q '^nginx\.service'; then
    systemctl reload nginx >/dev/null 2>&1 || systemctl restart nginx >/dev/null 2>&1
  elif command -v service >/dev/null 2>&1; then
    service nginx reload >/dev/null 2>&1 || service nginx restart >/dev/null 2>&1
  else
    "${web_install_dir}/sbin/nginx" -s reload >/dev/null 2>&1
  fi
}

QILNMP_security_reload_fail2ban() {
  Restart_fail2ban_service
}

QILNMP_security_postcheck() {
  local manage_fail2ban=$1

  QILNMP_security_test_nginx || {
    echo "${CFAILURE}Error: nginx configuration test failed.${CEND}"
    return 1
  }
  if [ "${manage_fail2ban}" == 'y' ]; then
    Test_fail2ban_config || {
      echo "${CFAILURE}Error: fail2ban configuration test failed.${CEND}"
      return 1
    }
  fi
  return 0
}

QILNMP_security_rollback() {
  local backup_dir=$1

  [ -n "${backup_dir}" ] && [ -d "${backup_dir}" ] && QILNMP_security_restore_context "${backup_dir}" >/dev/null 2>&1
  QILNMP_security_test_nginx && QILNMP_security_reload_nginx >/dev/null 2>&1
  if Fail2ban_server_installed; then
    Test_fail2ban_config >/dev/null 2>&1 && QILNMP_security_reload_fail2ban >/dev/null 2>&1
  fi
}

QILNMP_security_apply_mode() {
  local mode=$1
  local ensure_fail2ban=${2:-y}
  local manage_fail2ban=n
  local txn_dir
  local backup_dir

  QILNMP_security_require_nginx || return 1
  if [ "${ensure_fail2ban}" == 'y' ]; then
    Ensure_fail2ban_installed || {
      echo "${CFAILURE}Error: fail2ban is not available on this server.${CEND}"
      return 1
    }
    manage_fail2ban=y
  elif Fail2ban_server_installed; then
    manage_fail2ban=y
  fi

  txn_dir=$(QILNMP_security_transaction_dir)
  backup_dir=$(QILNMP_security_persistent_backup_dir)
  QILNMP_security_backup_context "${txn_dir}"
  QILNMP_security_backup_context "${backup_dir}"

  QILNMP_security_ensure_include || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_render_nginx_conf "${mode}" || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_render_fail2ban_filter || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_render_fail2ban_action || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_render_fail2ban_jail "${mode}" || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_postcheck "${manage_fail2ban}" || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_reload_nginx || {
    echo "${CFAILURE}Error: failed to reload nginx.${CEND}"
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  if [ "${manage_fail2ban}" == 'y' ]; then
    QILNMP_security_reload_fail2ban || {
      echo "${CFAILURE}Error: failed to reload fail2ban.${CEND}"
      QILNMP_security_rollback "${txn_dir}"
      rm -rf "${txn_dir}"
      return 1
    }
  fi

  QILNMP_security_write_state "${mode}" "${backup_dir}"
  rm -rf "${txn_dir}"
  echo "${CSUCCESS}QILNMP security module ${mode} successfully! ${CEND}"
}

QILNMP_security_disable() {
  QILNMP_security_apply_mode disabled n
}

QILNMP_security_enable() {
  QILNMP_security_apply_mode enabled
}

QILNMP_security_uninstall() {
  local txn_dir
  local backup_dir
  local security_conf

  QILNMP_security_require_nginx || return 1
  txn_dir=$(QILNMP_security_transaction_dir)
  backup_dir=$(QILNMP_security_persistent_backup_dir)
  QILNMP_security_backup_context "${txn_dir}"
  QILNMP_security_backup_context "${backup_dir}"

  QILNMP_security_remove_include || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }
  QILNMP_security_remove_ban_ips_include || {
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  }

  security_conf=$(QILNMP_security_conf_file)
  rm -f "${security_conf}" "$(QILNMP_security_ban_ips_file)" "$(QILNMP_security_path_cc_conf_file)" "$(QILNMP_security_jail_file)" "$(QILNMP_security_filter_file)" "$(QILNMP_security_ban_action_file)"
  rmdir "$(dirname "${security_conf}")" >/dev/null 2>&1

  if QILNMP_security_test_nginx; then
    QILNMP_security_reload_nginx >/dev/null 2>&1 || {
      echo "${CFAILURE}Error: failed to reload nginx during uninstall.${CEND}"
      QILNMP_security_rollback "${txn_dir}"
      rm -rf "${txn_dir}"
      return 1
    }
  else
    echo "${CFAILURE}Error: nginx configuration test failed during uninstall.${CEND}"
    QILNMP_security_rollback "${txn_dir}"
    rm -rf "${txn_dir}"
    return 1
  fi

  if Fail2ban_server_installed; then
    Test_fail2ban_config || {
      echo "${CFAILURE}Error: fail2ban configuration test failed during uninstall.${CEND}"
      QILNMP_security_rollback "${txn_dir}"
      rm -rf "${txn_dir}"
      return 1
    }
    QILNMP_security_reload_fail2ban || {
      echo "${CFAILURE}Error: failed to reload fail2ban during uninstall.${CEND}"
      QILNMP_security_rollback "${txn_dir}"
      rm -rf "${txn_dir}"
      return 1
    }
  fi

  rm -f "${QILNMP_SECURITY_STATE_FILE}"
  rm -rf "${txn_dir}"
  echo "${CSUCCESS}QILNMP security module uninstalled successfully! Backup saved to ${backup_dir}${CEND}"
}

QILNMP_security_access_log_off_sites() {
  local vhost_dir
  local conf_file

  vhost_dir=${web_install_dir}/conf/vhost
  [ -d "${vhost_dir}" ] || return 0
  for conf_file in "${vhost_dir}"/*.conf; do
    [ -f "${conf_file}" ] || continue
    awk -v fname="${conf_file}" '
      BEGIN { depth=0 }
      {
        line = $0
        sub(/#.*$/, "", line)
        opens = gsub(/\{/, "{", line)
        closes = gsub(/\}/, "}", line)
        # Count openings before checking so single-line server { ... access_log off; } is depth 1
        cur_depth = depth + opens - closes
        check_depth = (opens > closes && depth == 0) ? 1 : depth
        if (check_depth == 1 && line ~ /(^|[[:space:];])access_log[[:space:]]+off[[:space:]]*;/) {
          print fname ":" NR ":" $0
        }
        depth = cur_depth
        if (depth < 0) depth = 0
      }
    ' "${conf_file}"
  done
}

QILNMP_security_status() {
  local status
  local access_log_off

  QILNMP_security_require_nginx || return 1
  status=$(QILNMP_security_current_status)
  echo "QILNMP security status: ${status}"
  echo "Web install dir: ${web_install_dir}"
  echo "Nginx main conf: $(QILNMP_security_main_conf)"
  echo "Security conf: $(QILNMP_security_conf_file)"
  echo "Fail2ban jail: $(QILNMP_security_jail_file)"
  echo "Fail2ban filter: $(QILNMP_security_filter_file)"
  echo "Nginx L7 ban list: $(QILNMP_security_ban_ips_file)"
  echo "Active ban mode: $(QILNMP_security_resolve_ban_mode)"
  echo "Log path: $(QILNMP_security_logpath)"
  echo "Rate / Burst / Conn: ${QILNMP_SECURITY_RATE} / ${QILNMP_SECURITY_BURST} / ${QILNMP_SECURITY_CONN}"
  echo "Findtime / Maxretry / Bantime: ${QILNMP_SECURITY_FINDTIME}s / ${QILNMP_SECURITY_MAXRETRY} / ${QILNMP_SECURITY_BANTIME}s"
  echo "Whitelist (ignoreip): ${QILNMP_SECURITY_IGNOREIP}"
  if [ -n "${QILNMP_SECURITY_SENSITIVE_PATHS}" ]; then
    echo "Sensitive paths (${QILNMP_SECURITY_SENSITIVE_RATE}, burst=${QILNMP_SECURITY_SENSITIVE_BURST}): ${QILNMP_SECURITY_SENSITIVE_PATHS}"
  fi
  if action_name=$(QILNMP_security_detect_banaction 2>/dev/null); then
    echo "Firewall banaction: ${action_name}"
  else
    echo "Firewall banaction: unavailable (using Nginx L7 ban when enabled)"
  fi
  if [ -s "$(QILNMP_security_ban_ips_file)" ]; then
    local l7_cnt
    l7_cnt=$(grep -c '^deny ' "$(QILNMP_security_ban_ips_file)" 2>/dev/null || echo 0)
    echo "Nginx L7 banned IPs (${l7_cnt}):"
    sed 's/^/  /' "$(QILNMP_security_ban_ips_file)"
  fi
  if Fail2ban_server_installed; then
    echo "Fail2ban installed: yes"
    if command -v systemctl >/dev/null 2>&1; then
      local _svc_status
      _svc_status=$(systemctl is-active fail2ban 2>/dev/null)
      echo "Fail2ban service: ${_svc_status:-unknown}"
    fi
  else
    echo "Fail2ban installed: no"
  fi

  access_log_off=$(QILNMP_security_access_log_off_sites)
  if [ -n "${access_log_off}" ]; then
    echo
    echo "The following vhost files disable access_log and will not contribute to auto-ban:"
    echo "${access_log_off}"
  fi
}

QILNMP_security_audit() {
  local msg="$1"
  if type QILNMP_security_log_event >/dev/null 2>&1; then
    QILNMP_security_log_event "${msg}"
  else
    local audit_log="${QILNMP_SECURITY_LOG:-/var/log/qilnmp_security.log}"
    touch "${audit_log}" 2>/dev/null
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ${msg}" >> "${audit_log}" 2>/dev/null
  fi
}

QILNMP_security_nginx_banned_ips() {
  local ban_ips_file
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  [ -s "${ban_ips_file}" ] || return 0
  awk '/^[[:space:]]*deny[[:space:]]+/{ip=$2; sub(/;$/, "", ip); if (ip != "" && ip != "all") print ip}' "${ban_ips_file}" | awk '!seen[$0]++'
}

QILNMP_security_fail2ban_jails() {
  local fail2ban_client
  fail2ban_client=$(Fail2ban_client_bin 2>/dev/null)
  [ -n "${fail2ban_client}" ] || return 0
  ${fail2ban_client} status 2>/dev/null | awk '
    /Jail list:/ {
      sub(/^.*Jail list:[ \t]*/, "");
      gsub(/,/, " ");
      n = split($0, a, /[ \t]+/);
      for (i = 1; i <= n; i++) if (a[i] != "") print a[i];
    }
  '
}

QILNMP_security_fail2ban_banned_ips() {
  local jail="${1:-${QILNMP_SECURITY_NAME}}"
  local fail2ban_client
  fail2ban_client=$(Fail2ban_client_bin 2>/dev/null)
  [ -n "${fail2ban_client}" ] || return 0
  ${fail2ban_client} status "${jail}" 2>/dev/null | awk '
    /Banned IP list:/ {
      sub(/^.*Banned IP list:[ \t]*/, "");
      n = split($0, a, /[ \t]+/);
      for (i = 1; i <= n; i++) if (a[i] != "") print a[i];
    }
  '
}

QILNMP_security_fail2ban_all_banned_pairs() {
  local jails jail ip
  jails=$(QILNMP_security_fail2ban_jails)
  [ -n "${jails}" ] || return 0
  for jail in ${jails}; do
    while IFS= read -r ip; do
      [ -n "${ip}" ] && printf '%s|%s\n' "${ip}" "${jail}"
    done < <(QILNMP_security_fail2ban_banned_ips "${jail}")
  done
}

QILNMP_security_fail2ban_ban_times() {
  local jails="$1"
  local fail2ban_client j
  fail2ban_client=$(Fail2ban_client_bin 2>/dev/null)
  [ -n "${fail2ban_client}" ] && [ -n "${jails}" ] || return 0
  for j in ${jails}; do
    ${fail2ban_client} get "${j}" banip --with-time 2>/dev/null || true
  done
}

QILNMP_security_ban_ip() {
  local ip="$1"
  QILNMP_security_is_valid_ip "${ip}" || {
    echo "${CFAILURE}Error: invalid IP address: ${ip}${CEND}" >&2
    return 1
  }
  if [ "${ip}" == "127.0.0.1" ] || [ "${ip}" == "::1" ] || [ "${ip}" == "0:0:0:0:0:0:0:1" ] || [ "${ip}" == "::ffff:127.0.0.1" ]; then
    echo "${CFAILURE}Error: refusing to ban loopback address: ${ip}${CEND}" >&2
    return 1
  fi

  QILNMP_security_require_nginx || return 1
  QILNMP_security_ensure_ban_ips_include || return 1
  local ban_ips_file lock_rc=0
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  mkdir -p "$(dirname "${ban_ips_file}")"
  touch "${ban_ips_file}"

  (
    if command -v flock >/dev/null 2>&1; then
      flock -w 10 9 || exit 1
    fi
    if ! grep -Fxq "deny ${ip};" "${ban_ips_file}"; then
      echo "deny ${ip};" >> "${ban_ips_file}"
      if QILNMP_security_test_nginx; then
        QILNMP_security_reload_nginx >/dev/null 2>&1 || true
      else
        sed -i "\|^deny ${ip};\$|d" "${ban_ips_file}"
        exit 2
      fi
    fi
  ) 9>"${ban_ips_file}.lock"
  lock_rc=$?
  if [ "${lock_rc}" -eq 2 ]; then
    echo "${CFAILURE}Error: nginx configuration test failed while banning ${ip}.${CEND}" >&2
    return 1
  elif [ "${lock_rc}" -ne 0 ]; then
    echo "${CFAILURE}Error: failed to acquire lock while banning ${ip}.${CEND}" >&2
    return 1
  fi

  local fail2ban_client
  fail2ban_client=$(Fail2ban_client_bin 2>/dev/null)
  if [ -n "${fail2ban_client}" ] && ${fail2ban_client} status "${QILNMP_SECURITY_NAME}" >/dev/null 2>&1; then
    ${fail2ban_client} set "${QILNMP_SECURITY_NAME}" banip "${ip}" >/dev/null 2>&1 || true
  fi

  QILNMP_security_audit "手动封禁 IP: ${ip}"
  echo "${CSUCCESS}IP ${ip} banned successfully.${CEND}"
}

QILNMP_security_unban_ip() {
  local ip="$1"
  QILNMP_security_is_valid_ip "${ip}" || {
    echo "${CFAILURE}Error: invalid IP address: ${ip}${CEND}" >&2
    return 1
  }

  local ban_ips_file
  ban_ips_file=$(QILNMP_security_ban_ips_file)
  if [ -f "${ban_ips_file}" ]; then
    (
      if command -v flock >/dev/null 2>&1; then
        flock -w 10 9 || exit 1
      fi
      if grep -Fxq "deny ${ip};" "${ban_ips_file}"; then
        sed -i "\|^deny ${ip};\$|d" "${ban_ips_file}"
        if QILNMP_security_test_nginx >/dev/null 2>&1; then
          QILNMP_security_reload_nginx >/dev/null 2>&1 || true
        fi
      fi
    ) 9>"${ban_ips_file}.lock" || true
  fi

  local fail2ban_client
  fail2ban_client=$(Fail2ban_client_bin 2>/dev/null)
  if [ -n "${fail2ban_client}" ] && ${fail2ban_client} ping >/dev/null 2>&1; then
    if ! ${fail2ban_client} unban "${ip}" >/dev/null 2>&1; then
      local j
      for j in $(QILNMP_security_fail2ban_jails); do
        ${fail2ban_client} set "${j}" unbanip "${ip}" >/dev/null 2>&1 || true
      done
    fi
  fi

  QILNMP_security_audit "手动解封 IP: ${ip}"
  echo "${CSUCCESS}IP ${ip} unbanned successfully.${CEND}"
}

QILNMP_security_sync_whitelist_dependents() {
  if [ "$(QILNMP_security_current_status)" == "enabled" ]; then
    QILNMP_security_enable >/dev/null || return 1
  fi
  if type QILNMP_custom_rules_refresh_all >/dev/null 2>&1; then
    QILNMP_custom_rules_refresh_all
  fi
  if type QILNMP_waf_load_defaults >/dev/null 2>&1; then
    QILNMP_waf_load_defaults
    if [ "${WAF_ENABLED:-0}" == "1" ] && [ "${WAF_MODE:-observe}" == "block" ] && [ "${WAF_F2B_ENABLED:-1}" == "1" ]; then
      QILNMP_waf_render_fail2ban >/dev/null 2>&1 || true
    fi
  fi
  if type QILNMP_panel_is_installed >/dev/null 2>&1 && QILNMP_panel_is_installed; then
    QILNMP_panel_load_conf
    if [ "${PANEL_ENABLED:-0}" == "1" ]; then
      QILNMP_panel_sync_fail2ban "enabled" >/dev/null 2>&1 || true
    fi
  fi
  if type QILNMP_hardening_sync_sshd_ignoreip >/dev/null 2>&1; then
    QILNMP_hardening_sync_sshd_ignoreip >/dev/null 2>&1 || true
  fi
  if type QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1; then
    QILNMP_realip_cdn_only_sync_all >/dev/null 2>&1 && QILNMP_security_test_nginx >/dev/null 2>&1 && QILNMP_security_reload_nginx >/dev/null 2>&1 || true
  fi
}

QILNMP_security_whitelist_add() {
  local raw="$1"
  local normalized
  normalized=$(QILNMP_security_validate_ignoreip "${raw}") || return 1

  local current_list=" ${QILNMP_SECURITY_IGNOREIP} "
  local token
  local updated=("${QILNMP_SECURITY_IGNOREIP}")
  for token in ${normalized}; do
    if [[ "${current_list}" != *" ${token} "* ]]; then
      updated+=("${token}")
      current_list="${current_list}${token} "
    fi
    if QILNMP_security_is_valid_ip "${token}"; then
      QILNMP_security_unban_ip "${token}" >/dev/null 2>&1 || true
    elif [[ "${token}" == */* ]] && command -v python3 >/dev/null 2>&1; then
      local matched_ip
      while IFS= read -r matched_ip; do
        [ -n "${matched_ip}" ] && QILNMP_security_unban_ip "${matched_ip}" >/dev/null 2>&1 || true
      done < <(
        python3 - "${token}" $(QILNMP_security_list_nginx_banned_ips) 2>/dev/null << 'PYEOF'
import ipaddress, sys
try:
    net = ipaddress.ip_network(sys.argv[1], strict=False)
except ValueError:
    sys.exit(0)
for raw_ip in sys.argv[2:]:
    try:
        if ipaddress.ip_address(raw_ip) in net:
            print(raw_ip)
    except ValueError:
        pass
PYEOF
      )
    fi
  done

  QILNMP_SECURITY_IGNOREIP=$(printf '%s\n' "${updated[@]}" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | paste -sd ' ' -)
  QILNMP_security_save_settings

  QILNMP_security_sync_whitelist_dependents || return 1

  QILNMP_security_audit "添加白名单 IP/网段: ${normalized}"
  echo "${CSUCCESS}Whitelist updated: ${QILNMP_SECURITY_IGNOREIP}${CEND}"
}

QILNMP_security_whitelist_del() {
  local target="$1"
  QILNMP_security_is_valid_ip_or_cidr "${target}" || {
    echo "${CFAILURE}Error: invalid IP/CIDR: ${target}${CEND}" >&2
    return 1
  }
  if [ "${target}" == "127.0.0.1/8" ] || [ "${target}" == "127.0.0.1" ]; then
    echo "${CFAILURE}Error: refusing to remove localhost from whitelist.${CEND}" >&2
    return 1
  fi

  local next_list=()
  local token
  for token in ${QILNMP_SECURITY_IGNOREIP}; do
    [ "${token}" == "${target}" ] && continue
    next_list+=("${token}")
  done
  if [ ${#next_list[@]} -eq 0 ]; then
    next_list=("127.0.0.1/8")
  fi
  QILNMP_SECURITY_IGNOREIP=$(printf '%s\n' "${next_list[@]}" | awk '!seen[$0]++' | paste -sd ' ' -)
  QILNMP_security_save_settings

  QILNMP_security_sync_whitelist_dependents || return 1

  QILNMP_security_audit "移除白名单 IP/网段: ${target}"
  echo "${CSUCCESS}Whitelist updated: ${QILNMP_SECURITY_IGNOREIP}${CEND}"
}

QILNMP_security_validate_and_save_settings() {
  QILNMP_security_is_valid_rate "${QILNMP_SECURITY_RATE}" || { echo "${CFAILURE}Error: invalid rate '${QILNMP_SECURITY_RATE}' (expected e.g. 15r/s)${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${QILNMP_SECURITY_BURST}" 1 10000 || { echo "${CFAILURE}Error: invalid burst '${QILNMP_SECURITY_BURST}' (1-10000)${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${QILNMP_SECURITY_CONN}" 1 10000 || { echo "${CFAILURE}Error: invalid conn '${QILNMP_SECURITY_CONN}' (1-10000)${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${QILNMP_SECURITY_FINDTIME}" 5 86400 || { echo "${CFAILURE}Error: invalid findtime '${QILNMP_SECURITY_FINDTIME}' (5-86400)${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${QILNMP_SECURITY_MAXRETRY}" 1 10000 || { echo "${CFAILURE}Error: invalid maxretry '${QILNMP_SECURITY_MAXRETRY}' (1-10000)${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_bantime "${QILNMP_SECURITY_BANTIME}" || { echo "${CFAILURE}Error: invalid bantime '${QILNMP_SECURITY_BANTIME}' (-1 or 10-31536000)${CEND}" >&2; return 1; }
  QILNMP_SECURITY_IGNOREIP=$(QILNMP_security_validate_ignoreip "${QILNMP_SECURITY_IGNOREIP}") || return 1
  QILNMP_SECURITY_LOGPATH=$(QILNMP_security_validate_logpath "${QILNMP_SECURITY_LOGPATH}") || return 1
  QILNMP_SECURITY_SENSITIVE_PATHS=$(QILNMP_security_validate_sensitive_paths "${QILNMP_SECURITY_SENSITIVE_PATHS}") || return 1
  QILNMP_security_is_valid_rate "${QILNMP_SECURITY_SENSITIVE_RATE}" || { echo "${CFAILURE}Error: invalid sensitive_rate '${QILNMP_SECURITY_SENSITIVE_RATE}'${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${QILNMP_SECURITY_SENSITIVE_BURST}" 1 1000 || { echo "${CFAILURE}Error: invalid sensitive_burst '${QILNMP_SECURITY_SENSITIVE_BURST}'${CEND}" >&2; return 1; }

  QILNMP_security_save_settings
}

QILNMP_security_apply_settings_update() {
  # Validate all current QILNMP_SECURITY_* variables, persist, and re-apply if enabled
  QILNMP_security_validate_and_save_settings || return 1
  if [ "$(QILNMP_security_current_status)" == "enabled" ]; then
    QILNMP_security_enable || return 1
  fi
  QILNMP_security_audit "更新防 CC 与日志监控配置 (rate=${QILNMP_SECURITY_RATE}, maxretry=${QILNMP_SECURITY_MAXRETRY}, bantime=${QILNMP_SECURITY_BANTIME}, logpath=${QILNMP_SECURITY_LOGPATH})"
  echo "${CSUCCESS}Security settings saved successfully.${CEND}"
}

QILNMP_security_status_json() {
  local cc_status ban_mode f2b_installed f2b_svc
  cc_status=$(QILNMP_security_current_status)
  ban_mode=$(QILNMP_security_resolve_ban_mode)
  if Fail2ban_server_installed; then
    f2b_installed="true"
  else
    f2b_installed="false"
  fi
  f2b_svc="unknown"
  if command -v systemctl >/dev/null 2>&1; then
    f2b_svc=$(systemctl is-active fail2ban 2>/dev/null || echo "inactive")
  fi

  local f2b_jails f2b_pairs f2b_ban_times l7_ips access_off_sites avail_logs
  f2b_jails=$(QILNMP_security_fail2ban_jails | paste -sd ',' -)
  f2b_pairs=$(QILNMP_security_fail2ban_all_banned_pairs)
  f2b_ban_times=$(QILNMP_security_fail2ban_ban_times "${f2b_jails//,/ }")
  l7_ips=$(QILNMP_security_nginx_banned_ips | paste -sd ',' -)
  access_off_sites=$(QILNMP_security_access_log_off_sites | awk -F: '{print $1}' | xargs -r -n1 basename 2>/dev/null | sed 's/\.conf$//' | awk '!seen[$0]++' | paste -sd ',' -)
  if [ -d "${wwwlogs_dir}" ]; then
    avail_logs=$(find "${wwwlogs_dir}" -maxdepth 1 -type f -name '*.log' 2>/dev/null | sort | paste -sd ',' -)
  fi

  local tamper_sites_lines=""
  if type QILNMP_tamper_get_domains >/dev/null 2>&1; then
    local domains=() d vhost_conf webroot ngx_iso locked m_active m_rem info_file current_ts cdn_only cdn_cap
    mapfile -t domains < <(QILNMP_tamper_get_domains)
    current_ts=$(date +%s)
    for d in "${domains[@]}"; do
      vhost_conf="${web_install_dir}/conf/vhost/${d}.conf"
      webroot=$(QILNMP_tamper_get_webroot "${d}")
      ngx_iso=0
      [ -f "${vhost_conf}" ] && grep -q 'QILNMP_TAMPER_BEGIN' "${vhost_conf}" && ngx_iso=1
      locked=0
      if [ -n "${webroot}" ] && type QILNMP_tamper_any_core_locked >/dev/null 2>&1 && QILNMP_tamper_any_core_locked "${webroot}"; then
        locked=1
      fi
      m_active=0
      m_rem=0
      info_file="${QILNMP_SECURITY_ROOT}/maintenance_${d}.info"
      if [ -f "${info_file}" ]; then
        local EXPIRE_TS=""
        . "${info_file}"
        if [ -n "${EXPIRE_TS}" ] && [ "${EXPIRE_TS}" -gt "${current_ts}" ]; then
          m_active=1
          m_rem=$((EXPIRE_TS - current_ts))
        fi
      fi
      cdn_only=0
      type QILNMP_realip_cdn_only_is_enabled >/dev/null 2>&1 && QILNMP_realip_cdn_only_is_enabled "${d}" && cdn_only=1
      cdn_cap=0
      type QILNMP_realip_site_cdn_capable >/dev/null 2>&1 && QILNMP_realip_site_cdn_capable "${d}" && cdn_cap=1
      tamper_sites_lines="${tamper_sites_lines}${d}|${webroot}|${ngx_iso}|${locked}|${m_active}|${m_rem}|${cdn_only}|${cdn_cap}"$'\n'
    done
  fi

  local realip_global_enabled="false" realip_global_provider="off" realip_global_header=""
  if type QILNMP_realip_global_status >/dev/null 2>&1 && [ "$(QILNMP_realip_global_status)" == "enabled" ]; then
    local PROVIDER="" HEADER=""
    . "${QILNMP_REALIP_GLOBAL_STATE}"
    realip_global_enabled="true"
    realip_global_provider="${PROVIDER}"
    realip_global_header="${HEADER}"
  fi

  local realip_sites_lines=""
  if [ -d "${QILNMP_REALIP_SITES_STATE_DIR:-/etc/qilnmp-security/realip_sites}" ]; then
    local sf
    for sf in "${QILNMP_REALIP_SITES_STATE_DIR:-/etc/qilnmp-security/realip_sites}"/*.conf; do
      [ -f "${sf}" ] || continue
      local PROVIDER="" HEADER="" MODE="" dom=""
      . "${sf}"
      dom=$(basename "${sf}" .conf)
      realip_sites_lines="${realip_sites_lines}${dom}|${MODE}|${PROVIDER}|${HEADER}"$'\n'
    done
  fi

  local panel_installed="false" panel_enabled="false" panel_running="false" panel_bind="" panel_port="0" panel_entry="" panel_timer_rem="0"
  if type QILNMP_panel_is_installed >/dev/null 2>&1 && QILNMP_panel_is_installed; then
    QILNMP_panel_load_conf
    panel_installed="true"
    [ "${PANEL_ENABLED}" == "1" ] && panel_enabled="true"
    QILNMP_panel_is_running && panel_running="true"
    panel_bind="${PANEL_BIND}"
    panel_port="${PANEL_PORT:-0}"
    panel_entry="${PANEL_ENTRY_PATH}"
    if [ -f "${QILNMP_PANEL_TIMER_INFO_FILE:-/etc/qilnmp-security/panel_timer.info}" ]; then
      local EXPIRE_TS=""
      . "${QILNMP_PANEL_TIMER_INFO_FILE:-/etc/qilnmp-security/panel_timer.info}"
      local now_ts
      now_ts=$(date +%s)
      if [ -n "${EXPIRE_TS}" ] && [ "${EXPIRE_TS}" -gt "${now_ts}" ]; then
        panel_timer_rem=$((EXPIRE_TS - now_ts))
      fi
    fi
  fi

  local custom_rules_lines=""
  if type QILNMP_custom_rules_list_lines >/dev/null 2>&1; then
    custom_rules_lines=$(QILNMP_custom_rules_list_lines)
  fi

  local waf_log_path="" waf_hit_count="0"
  if type QILNMP_waf_load_defaults >/dev/null 2>&1; then
    QILNMP_waf_load_defaults
    waf_log_path=$(QILNMP_waf_log_file)
    if [ -s "${waf_log_path}" ]; then
      waf_hit_count=$(wc -l < "${waf_log_path}" 2>/dev/null | tr -d ' ')
    fi
  fi

  local cidr_backend="nginx_only" cidr_ban_lines=""
  if type QILNMP_cidr_detect_fw_backend >/dev/null 2>&1; then
    cidr_backend=$(QILNMP_cidr_detect_fw_backend)
    if [ -s "${QILNMP_CIDR_BAN_LIST:-/etc/qilnmp-security/cidr_bans.list}" ]; then
      cidr_ban_lines=$(grep -vE '^\s*(#|$)' "${QILNMP_CIDR_BAN_LIST:-/etc/qilnmp-security/cidr_bans.list}" 2>/dev/null || true)
    fi
  fi

  local stealth_enabled="0" sshd_f2b_enabled="0"
  if type QILNMP_hardening_stealth_is_active >/dev/null 2>&1 && QILNMP_hardening_stealth_is_active; then
    stealth_enabled="1"
  fi
  if type QILNMP_hardening_sshd_is_active >/dev/null 2>&1 && QILNMP_hardening_sshd_is_active; then
    sshd_f2b_enabled="1"
  fi

  if command -v python3 >/dev/null 2>&1; then
    J_CC_STATUS="${cc_status}" \
    J_STEALTH_ENABLED="${stealth_enabled}" \
    J_SSHD_F2B_ENABLED="${sshd_f2b_enabled}" \
    J_CIDR_BACKEND="${cidr_backend}" \
    J_CIDR_BANS="${cidr_ban_lines}" \
    J_BAN_MODE="${ban_mode}" \
    J_F2B_INSTALLED="${f2b_installed}" \
    J_F2B_SVC="${f2b_svc}" \
    J_RATE="${QILNMP_SECURITY_RATE}" \
    J_BURST="${QILNMP_SECURITY_BURST}" \
    J_CONN="${QILNMP_SECURITY_CONN}" \
    J_FINDTIME="${QILNMP_SECURITY_FINDTIME}" \
    J_MAXRETRY="${QILNMP_SECURITY_MAXRETRY}" \
    J_BANTIME="${QILNMP_SECURITY_BANTIME}" \
    J_IGNOREIP="${QILNMP_SECURITY_IGNOREIP}" \
    J_LOGPATH="${QILNMP_SECURITY_LOGPATH}" \
    J_SENSITIVE_PATHS="${QILNMP_SECURITY_SENSITIVE_PATHS}" \
    J_SENSITIVE_RATE="${QILNMP_SECURITY_SENSITIVE_RATE}" \
    J_SENSITIVE_BURST="${QILNMP_SECURITY_SENSITIVE_BURST}" \
    J_F2B_JAILS="${f2b_jails}" \
    J_F2B_PAIRS="${f2b_pairs}" \
    J_F2B_BAN_TIMES="${f2b_ban_times}" \
    J_L7_IPS="${l7_ips}" \
    J_ACCESS_OFF="${access_off_sites}" \
    J_AVAIL_LOGS="${avail_logs}" \
    J_TAMPER_DIRS="${QILNMP_TAMPER_PROTECT_DIRS}" \
    J_TAMPER_SITES="${tamper_sites_lines}" \
    J_REALIP_G_ENABLED="${realip_global_enabled}" \
    J_REALIP_G_PROVIDER="${realip_global_provider}" \
    J_REALIP_G_HEADER="${realip_global_header}" \
    J_REALIP_SITES="${realip_sites_lines}" \
    J_PANEL_INSTALLED="${panel_installed}" \
    J_PANEL_ENABLED="${panel_enabled}" \
    J_PANEL_RUNNING="${panel_running}" \
    J_PANEL_BIND="${panel_bind}" \
    J_PANEL_PORT="${panel_port}" \
    J_PANEL_ENTRY="${panel_entry}" \
    J_PANEL_TIMER_REM="${panel_timer_rem}" \
    J_CUSTOM_RULES="${custom_rules_lines}" \
    J_WAF_ENABLED="${WAF_ENABLED:-0}" \
    J_WAF_MODE="${WAF_MODE:-observe}" \
    J_WAF_PROBES="${WAF_RULE_PROBES:-1}" \
    J_WAF_SCANNERS="${WAF_RULE_SCANNERS:-1}" \
    J_WAF_INJECTION="${WAF_RULE_INJECTION:-1}" \
    J_WAF_HEADERS="${WAF_RULE_HEADERS:-1}" \
    J_WAF_EMPTY_UA="${WAF_BLOCK_EMPTY_UA:-0}" \
    J_WAF_XMLRPC="${WAF_RULE_XMLRPC:-0}" \
    J_WAF_WP_ENUM="${WAF_RULE_WP_ENUM:-0}" \
    J_WAF_CUSTOM_UAS="${WAF_CUSTOM_UAS:-}" \
    J_WAF_CUSTOM_REFERERS="${WAF_CUSTOM_REFERERS:-}" \
    J_WAF_EXCLUDE="${WAF_EXCLUDE_PATHS:-}" \
    J_WAF_EXEMPT="${WAF_EXEMPT_SITES:-}" \
    J_WAF_F2B="${WAF_F2B_ENABLED:-1}" \
    J_WAF_FINDTIME="${WAF_FINDTIME:-60}" \
    J_WAF_MAXRETRY="${WAF_MAXRETRY:-3}" \
    J_WAF_BANTIME="${WAF_BANTIME:-3600}" \
    J_WAF_BAN_MODE="${WAF_BAN_MODE:-auto}" \
    J_WAF_LOG="${waf_log_path}" \
    J_WAF_HITS="${waf_hit_count:-0}" \
    python3 - << 'PYEOF'
import configparser, datetime, glob, gzip, ipaddress, json, os, re, sqlite3

def split_csv(val):
    return [x for x in val.split(',') if x]

def to_int(val, default=0):
    try:
        return int(val)
    except (TypeError, ValueError):
        return default

def norm_ip_str(raw_ip):
    s = (raw_ip or "").strip()
    try:
        return str(ipaddress.ip_address(s))
    except ValueError:
        return s

def resolve_f2b_dbfile():
    cp = configparser.ConfigParser(interpolation=None, strict=False)
    for cfg in ("/etc/fail2ban/fail2ban.conf", "/etc/fail2ban/fail2ban.local"):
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

def discover_f2b_logs(base_path="/var/log/fail2ban.log"):
    found = [p for p in glob.glob(base_path + "*") if os.path.isfile(p)]
    def sort_key(p):
        if p == base_path:
            return (2, 0, p)
        try:
            return (1, os.path.getmtime(p), p)
        except OSError:
            return (0, 0, p)
    ordered = sorted(found, key=sort_key)
    archives = [p for p in ordered if p != base_path][-6:]
    if os.path.isfile(base_path):
        archives.append(base_path)
    return archives

f2b_jails = split_csv(os.environ.get("J_F2B_JAILS", ""))
f2b_jail_map = {}
for line in os.environ.get("J_F2B_PAIRS", "").splitlines():
    if "|" not in line:
        continue
    ip_addr, jail_name = line.split("|", 1)
    ip_addr = ip_addr.strip()
    jail_name = jail_name.strip()
    if not ip_addr or not jail_name:
        continue
    jlist = f2b_jail_map.setdefault(ip_addr, [])
    if jail_name not in jlist:
        jlist.append(jail_name)

f2b_ips = list(f2b_jail_map.keys())
l7_ips = split_csv(os.environ.get("J_L7_IPS", ""))
merged_ips = list(dict.fromkeys(f2b_ips + l7_ips))

ban_times = {}
if merged_ips:
    norm_to_orig = {}
    for orig in merged_ips:
        norm_to_orig.setdefault(norm_ip_str(orig), []).append(orig)

    def record_ban_time(raw_hit, ts_str, allow_overwrite=True):
        if not ts_str:
            return
        targets = norm_to_orig.get(norm_ip_str(raw_hit))
        if not targets:
            return
        for orig_k in targets:
            if allow_overwrite or orig_k not in ban_times:
                ban_times[orig_k] = ts_str

    audit_times = {}
    audit_rx = re.compile(r"^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]\s*手动封禁 IP:\s*([^\s]+)")
    if os.path.isfile("/var/log/qilnmp_security.log"):
        try:
            with open("/var/log/qilnmp_security.log", "rb") as fp:
                fp.seek(0, os.SEEK_END)
                sz = fp.tell()
                fp.seek(max(0, sz - 524288), os.SEEK_SET)
                raw = fp.read().decode("utf-8", errors="replace")
            for ln in raw.splitlines():
                m_au = audit_rx.match(ln.strip())
                if m_au:
                    for orig_k in norm_to_orig.get(norm_ip_str(m_au.group(2)), []):
                        audit_times[orig_k] = m_au.group(1)
        except OSError:
            pass

    # 1. Fail2ban logs (including rotated & .gz archives)
    ban_iso_rx = re.compile(r"^(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})(?:[.,]\d+)?\b.*?\b(?:Restore\s+|Already\s+)?Ban\s+([^\s]+)")
    ban_sys_rx = re.compile(r"^([A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\b.*?\bfail2ban\b.*?\b(?:Restore\s+)?Ban\s+([^\s]+)")
    for log_path in discover_f2b_logs():
        try:
            if log_path.endswith(".gz"):
                with gzip.open(log_path, "rb") as fp:
                    raw_bytes = fp.read(2097152)
            else:
                max_b = 4194304 if log_path == "/var/log/fail2ban.log" else 1572864
                with open(log_path, "rb") as fp:
                    fp.seek(0, os.SEEK_END)
                    sz = fp.tell()
                    fp.seek(max(0, sz - max_b), os.SEEK_SET)
                    raw_bytes = fp.read()
            for ln in raw_bytes.decode("utf-8", errors="replace").splitlines():
                s_ln = ln.strip()
                m_ban = ban_iso_rx.match(s_ln)
                if m_ban:
                    record_ban_time(m_ban.group(2), m_ban.group(1).replace("T", " "), allow_overwrite=True)
                    continue
                m_sys = ban_sys_rx.match(s_ln)
                if m_sys:
                    record_ban_time(m_sys.group(2), m_sys.group(1), allow_overwrite=True)
        except OSError:
            pass

    # 2. Fail2ban SQLite DB (authoritative original timeofban, survives logrotate & restarts)
    db_path = resolve_f2b_dbfile()
    if db_path and os.path.isfile(db_path):
        conn = None
        try:
            try:
                conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
            except sqlite3.Error:
                conn = sqlite3.connect(db_path, timeout=1.0)
            cur = conn.cursor()
            tables = {r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            tbl = "bips" if "bips" in tables else ("bans" if "bans" in tables else "")
            if tbl:
                for row_ip, max_ts in cur.execute(f"SELECT ip, MAX(timeofban) FROM {tbl} GROUP BY ip"):
                    if not row_ip or max_ts is None:
                        continue
                    try:
                        ts_str = datetime.datetime.fromtimestamp(float(max_ts)).strftime("%Y-%m-%d %H:%M:%S")
                    except (TypeError, ValueError, OSError):
                        continue
                    record_ban_time(row_ip, ts_str, allow_overwrite=True)
        except sqlite3.Error:
            pass
        finally:
            if conn is not None:
                try:
                    conn.close()
                except sqlite3.Error:
                    pass

    # 3. Live fail2ban-client get <jail> banip --with-time (works even when dbfile = None)
    cli_time_rx = re.compile(r"^([^\s]+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})")
    cli_latest = {}
    for ln in os.environ.get("J_F2B_BAN_TIMES", "").splitlines():
        m_cli = cli_time_rx.match(ln.strip())
        if not m_cli:
            continue
        k_norm = norm_ip_str(m_cli.group(1))
        t_val = m_cli.group(2)
        if k_norm not in cli_latest or t_val > cli_latest[k_norm]:
            cli_latest[k_norm] = t_val
    for k_norm, t_val in cli_latest.items():
        record_ban_time(k_norm, t_val, allow_overwrite=True)

    # 4. Audit log manual bans (fills L7-only manual bans or newer manual bans)
    for orig_k, au_ts in audit_times.items():
        if orig_k not in ban_times or au_ts > ban_times[orig_k]:
            ban_times[orig_k] = au_ts

    def ban_sort_key(ip_addr):
        ts_val = ban_times.get(ip_addr, "").strip()
        if not ts_val:
            return (0, 0.0, "", ip_addr)
        try:
            dt = datetime.datetime.strptime(ts_val[:19], "%Y-%m-%d %H:%M:%S")
            return (1, dt.timestamp(), ts_val, ip_addr)
        except ValueError:
            return (1, 0.0, ts_val, ip_addr)

    merged_ips.sort(key=ban_sort_key, reverse=True)

tamper_sites = []
for line in os.environ.get("J_TAMPER_SITES", "").splitlines():
    if not line.strip():
        continue
    parts = line.split("|")
    if len(parts) >= 8:
        d, wr, iso, locked, m_act, m_rem, cdn_only, cdn_cap = parts[:8]
    else:
        d, wr, iso, locked, m_act, m_rem = parts[:6]
        cdn_only, cdn_cap = "0", "0"
    tamper_sites.append({
        "domain": d,
        "webroot": wr,
        "nginx_isolation": iso == "1",
        "core_locked": locked == "1",
        "maintenance_active": m_act == "1",
        "maintenance_remain_sec": to_int(m_rem, 0),
        "cdn_only": cdn_only == "1",
        "cdn_only_capable": cdn_cap == "1",
    })

realip_sites = []
for line in os.environ.get("J_REALIP_SITES", "").splitlines():
    if not line.strip():
        continue
    dom, mode, prov, hdr = line.split("|", 3)
    realip_sites.append({
        "domain": dom,
        "mode": mode,
        "provider": prov,
        "header": hdr,
    })

custom_rules = []
for line in os.environ.get("J_CUSTOM_RULES", "").splitlines():
    if not line.strip():
        continue
    parts = line.split("\t")
    if len(parts) < 13:
        continue
    rid, rname, ren, rlog, rpaths, rmethod, rstatus, rfind, rmax, rban, ribots, rbmode, bcnt = parts[:13]
    r_ref_mode = parts[13] if len(parts) > 13 and parts[13] else "any"
    r_ref_pats = parts[14] if len(parts) > 14 else ""
    r_ua_pats = parts[15] if len(parts) > 15 else ""
    r_excl_paths = parts[16] if len(parts) > 16 else ""
    custom_rules.append({
        "id": rid,
        "name": rname,
        "enabled": ren == "1",
        "logpath": rlog,
        "paths": split_csv(rpaths),
        "method": rmethod,
        "status": rstatus,
        "findtime": to_int(rfind, 60),
        "maxretry": to_int(rmax, 5),
        "bantime": to_int(rban, 3600),
        "ignore_bots": ribots == "1",
        "ban_mode": rbmode,
        "banned_count": to_int(bcnt, 0),
        "referer_mode": r_ref_mode,
        "referer_patterns": r_ref_pats,
        "ua_patterns": r_ua_pats,
        "exclude_paths": split_csv(r_excl_paths),
        "jail_name": f"qilnmp-rule-{rid}",
    })

cidr_ban_items = []
for line in os.environ.get("J_CIDR_BANS", "").splitlines():
    if not line.strip():
        continue
    parts = line.split("|", 2)
    c_cidr = parts[0].strip()
    if not c_cidr:
        continue
    cidr_ban_items.append({
        "cidr": c_cidr,
        "created_at": parts[1].strip() if len(parts) > 1 else "",
        "note": parts[2].strip() if len(parts) > 2 else "",
    })

f2b_conf_root = os.environ.get("J_F2B_CONF_ROOT", "/etc/fail2ban")
jail_ban_counts = {}
for _ip, _jlist in f2b_jail_map.items():
    for _j in _jlist:
        jail_ban_counts[_j] = jail_ban_counts.get(_j, 0) + 1

def safe_read_ini(cp_obj, path):
    if not path or not os.path.isfile(path):
        return False
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fp:
            cp_obj.read_file(fp, source=path)
        return True
    except (configparser.Error, OSError):
        return False

f2b_cp = configparser.ConfigParser(interpolation=None, strict=False)
base_jail_conf = os.path.join(f2b_conf_root, "jail.conf")
base_declared = set()
base_cp = configparser.ConfigParser(interpolation=None, strict=False)
if safe_read_ini(base_cp, base_jail_conf):
    safe_read_ini(f2b_cp, base_jail_conf)
    base_declared = set(base_cp.sections())

declared_sources = {}
user_jail_files = []
jail_d_dir = os.path.join(f2b_conf_root, "jail.d")
if os.path.isdir(jail_d_dir):
    user_jail_files.extend(sorted(glob.glob(os.path.join(jail_d_dir, "*.conf"))))
    user_jail_files.extend(sorted(glob.glob(os.path.join(jail_d_dir, "*.local"))))
local_jail_conf = os.path.join(f2b_conf_root, "jail.local")
if os.path.isfile(local_jail_conf):
    user_jail_files.append(local_jail_conf)

for jf in user_jail_files:
    sub_cp = configparser.ConfigParser(interpolation=None, strict=False)
    if not safe_read_ini(sub_cp, jf):
        continue
    safe_read_ini(f2b_cp, jf)
    for sec in sub_cp.sections():
        if sec.upper() in ("INCLUDES", "DEFAULT"):
            continue
        declared_sources[sec] = jf

active_jail_set = set(f2b_jails)
all_jail_names = list(dict.fromkeys(list(declared_sources.keys()) + f2b_jails))
system_f2b_jails = []
for jname in all_jail_names:
    if jname.upper() in ("INCLUDES", "DEFAULT"):
        continue
    sect = f2b_cp[jname] if f2b_cp.has_section(jname) else f2b_cp.defaults()
    src_path = declared_sources.get(jname, "")
    if not src_path and jname in base_declared:
        src_path = base_jail_conf
    if jname.startswith("qilnmp-rule-"):
        managed_by = "qilnmp-rule"
    elif jname in ("qilnmp-nginx-cc", "qilnmp-nginx-waf", "qilnmp-panel-auth"):
        managed_by = "qilnmp-core"
    else:
        managed_by = "external"
    lp_val = " ".join(re.split(r"[\r\n]+", sect.get("logpath", "") or "")).strip()
    filter_val = (sect.get("filter", jname) or jname).strip()
    if "%(" in filter_val:
        filter_val = jname
    system_f2b_jails.append({
        "name": jname,
        "managed_by": managed_by,
        "active": jname in active_jail_set,
        "enabled_cfg": (sect.get("enabled", "") or "").strip().lower(),
        "source_file": src_path,
        "filter": filter_val,
        "logpath": lp_val,
        "port": (sect.get("port", "") or "").strip(),
        "findtime": (sect.get("findtime", "") or "").strip(),
        "maxretry": (sect.get("maxretry", "") or "").strip(),
        "bantime": (sect.get("bantime", "") or "").strip(),
        "banaction": (sect.get("banaction", "") or "").strip(),
        "banned_count": jail_ban_counts.get(jname, 0),
    })

grp_rank = {"external": 0, "qilnmp-core": 1, "qilnmp-rule": 2}
system_f2b_jails.sort(key=lambda x: (0 if x["active"] else 1, grp_rank.get(x["managed_by"], 9), x["name"]))

payload = {
    "cc": {
        "status": os.environ.get("J_CC_STATUS", "unknown"),
        "ban_mode": os.environ.get("J_BAN_MODE", "auto"),
        "fail2ban_installed": os.environ.get("J_F2B_INSTALLED") == "true",
        "fail2ban_service": os.environ.get("J_F2B_SVC", "unknown"),
        "fail2ban_active_jails": f2b_jails,
        "settings": {
            "rate": os.environ.get("J_RATE", "15r/s"),
            "burst": to_int(os.environ.get("J_BURST"), 30),
            "conn": to_int(os.environ.get("J_CONN"), 30),
            "findtime": to_int(os.environ.get("J_FINDTIME"), 60),
            "maxretry": to_int(os.environ.get("J_MAXRETRY"), 20),
            "bantime": to_int(os.environ.get("J_BANTIME"), 3600),
            "ignoreip": [x for x in os.environ.get("J_IGNOREIP", "").split() if x],
            "logpath": os.environ.get("J_LOGPATH", ""),
            "sensitive_paths": split_csv(os.environ.get("J_SENSITIVE_PATHS", "")),
            "sensitive_rate": os.environ.get("J_SENSITIVE_RATE", "3r/s"),
            "sensitive_burst": to_int(os.environ.get("J_SENSITIVE_BURST"), 5),
        },
        "banned_ips": {
            "fail2ban": f2b_ips,
            "fail2ban_jails": f2b_jail_map,
            "ban_times": ban_times,
            "nginx_l7": l7_ips,
            "merged": merged_ips,
        },
        "access_log_off_sites": split_csv(os.environ.get("J_ACCESS_OFF", "")),
    },
    "tamper": {
        "protect_dirs": split_csv(os.environ.get("J_TAMPER_DIRS", "")),
        "sites": tamper_sites,
    },
    "realip": {
        "global": {
            "enabled": os.environ.get("J_REALIP_G_ENABLED") == "true",
            "provider": os.environ.get("J_REALIP_G_PROVIDER", "off"),
            "header": os.environ.get("J_REALIP_G_HEADER", ""),
        },
        "sites": realip_sites,
    },
    "panel": {
        "installed": os.environ.get("J_PANEL_INSTALLED") == "true",
        "enabled": os.environ.get("J_PANEL_ENABLED") == "true",
        "running": os.environ.get("J_PANEL_RUNNING") == "true",
        "bind": os.environ.get("J_PANEL_BIND", ""),
        "port": to_int(os.environ.get("J_PANEL_PORT"), 0),
        "entry_path": os.environ.get("J_PANEL_ENTRY", ""),
        "timer_remain_sec": to_int(os.environ.get("J_PANEL_TIMER_REM"), 0),
    },
    "custom_rules": custom_rules,
    "system_f2b_jails": system_f2b_jails,
    "waf": {
        "enabled": os.environ.get("J_WAF_ENABLED") == "1",
        "mode": os.environ.get("J_WAF_MODE", "observe"),
        "rules": {
            "probes": os.environ.get("J_WAF_PROBES") == "1",
            "scanners": os.environ.get("J_WAF_SCANNERS") == "1",
            "injection": os.environ.get("J_WAF_INJECTION") == "1",
            "headers": os.environ.get("J_WAF_HEADERS") == "1",
            "block_empty_ua": os.environ.get("J_WAF_EMPTY_UA") == "1",
            "xmlrpc": os.environ.get("J_WAF_XMLRPC") == "1",
            "wp_enum": os.environ.get("J_WAF_WP_ENUM") == "1",
        },
        "block_empty_ua": os.environ.get("J_WAF_EMPTY_UA") == "1",
        "xmlrpc": os.environ.get("J_WAF_XMLRPC") == "1",
        "wp_enum": os.environ.get("J_WAF_WP_ENUM") == "1",
        "custom_uas": split_csv(os.environ.get("J_WAF_CUSTOM_UAS", "")),
        "custom_referers": split_csv(os.environ.get("J_WAF_CUSTOM_REFERERS", "")),
        "exclude_paths": split_csv(os.environ.get("J_WAF_EXCLUDE", "")),
        "exempt_sites": split_csv(os.environ.get("J_WAF_EXEMPT", "")),
        "fail2ban": {
            "enabled": os.environ.get("J_WAF_F2B") == "1",
            "findtime": to_int(os.environ.get("J_WAF_FINDTIME"), 60),
            "maxretry": to_int(os.environ.get("J_WAF_MAXRETRY"), 3),
            "bantime": to_int(os.environ.get("J_WAF_BANTIME"), 3600),
            "ban_mode": os.environ.get("J_WAF_BAN_MODE", "auto"),
        },
        "log_path": os.environ.get("J_WAF_LOG", ""),
        "hit_count": to_int(os.environ.get("J_WAF_HITS"), 0),
    },
    "cidr_bans": {
        "backend": os.environ.get("J_CIDR_BACKEND", "nginx_only"),
        "items": cidr_ban_items,
    },
    "hardening": {
        "stealth_enabled": os.environ.get("J_STEALTH_ENABLED") == "1",
        "sshd_f2b_enabled": os.environ.get("J_SSHD_F2B_ENABLED") == "1",
    },
    "available_logs": split_csv(os.environ.get("J_AVAIL_LOGS", "")),
}
print(json.dumps(payload, ensure_ascii=False, indent=2))
PYEOF
  else
    printf '{"cc":{"status":"%s","ban_mode":"%s","fail2ban_installed":%s,"fail2ban_service":"%s"}}\n' \
      "${cc_status}" "${ban_mode}" "${f2b_installed}" "${f2b_svc}"
  fi
}
