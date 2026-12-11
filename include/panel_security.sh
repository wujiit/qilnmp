#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP Web 安全管理面板生命周期与安全底座管理模块
#          提供：按需可选安装、随机高位端口、随机安全入口、PBKDF2 强密码哈希、
#                自签名 HTTPS、本机/公网监听切换、限时自动关闭、Fail2ban 自保护联动

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_PANEL_CONF=${QILNMP_PANEL_CONF:-${QILNMP_SECURITY_ROOT}/panel.conf}
QILNMP_PANEL_CERT=${QILNMP_PANEL_CERT:-${QILNMP_SECURITY_ROOT}/panel.crt}
QILNMP_PANEL_KEY=${QILNMP_PANEL_KEY:-${QILNMP_SECURITY_ROOT}/panel.key}
QILNMP_PANEL_AUTH_LOG=${QILNMP_PANEL_AUTH_LOG:-/var/log/qilnmp_panel_auth.log}
QILNMP_PANEL_PID_FILE=${QILNMP_PANEL_PID_FILE:-${QILNMP_SECURITY_ROOT}/panel.pid}
QILNMP_PANEL_TIMER_PID_FILE=${QILNMP_PANEL_TIMER_PID_FILE:-${QILNMP_SECURITY_ROOT}/panel_timer.pid}
QILNMP_PANEL_TIMER_INFO_FILE=${QILNMP_PANEL_TIMER_INFO_FILE:-${QILNMP_SECURITY_ROOT}/panel_timer.info}
QILNMP_PANEL_SERVICE_NAME=${QILNMP_PANEL_SERVICE_NAME:-qilnmp-sec-panel}
QILNMP_PANEL_UNIT_FILE=${QILNMP_PANEL_UNIT_FILE:-/etc/systemd/system/${QILNMP_PANEL_SERVICE_NAME}.service}
QILNMP_PANEL_F2B_JAIL=${QILNMP_PANEL_F2B_JAIL:-/etc/fail2ban/jail.d/qilnmp-panel-auth.conf}
QILNMP_PANEL_F2B_FILTER=${QILNMP_PANEL_F2B_FILTER:-/etc/fail2ban/filter.d/qilnmp-panel-auth.conf}

QILNMP_panel_server_script() {
  echo "${oneinstack_dir}/tools/sec_panel/server.py"
}

QILNMP_panel_require_python3() {
  command -v python3 >/dev/null 2>&1 || {
    echo "${CFAILURE}【错误】未检测到 python3，Web 安全面板依赖 Python 3 运行环境。${CEND}" >&2
    return 1
  }
}

QILNMP_panel_load_conf() {
  PANEL_INSTALLED="0"
  PANEL_ENABLED="0"
  PANEL_BIND="0.0.0.0"
  PANEL_PORT=""
  PANEL_ENTRY_PATH=""
  PANEL_USER=""
  PANEL_PASS_HASH=""
  PANEL_CERT="${QILNMP_PANEL_CERT}"
  PANEL_KEY="${QILNMP_PANEL_KEY}"
  PANEL_AUTH_LOG="${QILNMP_PANEL_AUTH_LOG}"
  PANEL_SESSION_TTL="900"
  PANEL_QILNMP_DIR="${oneinstack_dir}"

  if [ -r "${QILNMP_PANEL_CONF}" ]; then
    . "${QILNMP_PANEL_CONF}"
  fi
}

QILNMP_panel_save_conf() {
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  cat > "${QILNMP_PANEL_CONF}" << EOF
# Managed by QILNMP security.sh. Do not share credentials.
PANEL_INSTALLED='${PANEL_INSTALLED}'
PANEL_ENABLED='${PANEL_ENABLED}'
PANEL_BIND='${PANEL_BIND}'
PANEL_PORT='${PANEL_PORT}'
PANEL_ENTRY_PATH='${PANEL_ENTRY_PATH}'
PANEL_USER='${PANEL_USER}'
PANEL_PASS_HASH='${PANEL_PASS_HASH}'
PANEL_CERT='${PANEL_CERT}'
PANEL_KEY='${PANEL_KEY}'
PANEL_AUTH_LOG='${PANEL_AUTH_LOG}'
PANEL_SESSION_TTL='${PANEL_SESSION_TTL}'
PANEL_QILNMP_DIR='${PANEL_QILNMP_DIR}'
EOF
  chmod 600 "${QILNMP_PANEL_CONF}" 2>/dev/null || true
}

QILNMP_panel_is_installed() {
  [ -f "${QILNMP_PANEL_CONF}" ] || return 1
  local PANEL_INSTALLED="0"
  . "${QILNMP_PANEL_CONF}"
  [ "${PANEL_INSTALLED}" == "1" ]
}

QILNMP_panel_is_valid_port() {
  local port="$1"
  [[ "${port}" =~ ^[0-9]+$ ]] && [ "${port}" -ge 1024 ] && [ "${port}" -le 65535 ]
}

QILNMP_panel_is_port_free() {
  local port="$1"
  python3 - "$port" << 'PYEOF'
import socket, sys
port = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
try:
    s.bind(("0.0.0.0", port))
    sys.exit(0)
except OSError:
    sys.exit(1)
finally:
    s.close()
PYEOF
}

QILNMP_panel_pick_free_port() {
  python3 - << 'PYEOF'
import secrets, socket, sys
for _ in range(80):
    port = 20000 + secrets.randbelow(40000)
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.bind(("0.0.0.0", port))
        print(port)
        sys.exit(0)
    except OSError:
        pass
    finally:
        s.close()
sys.exit(1)
PYEOF
}

QILNMP_panel_gen_entry_path() {
  python3 - << 'PYEOF'
import secrets, string
alphabet = string.ascii_letters + string.digits
token = ''.join(secrets.choice(alphabet) for _ in range(12))
print('/qsec_' + token)
PYEOF
}

QILNMP_panel_gen_username() {
  python3 - << 'PYEOF'
import secrets, string
alphabet = string.ascii_lowercase + string.digits
print('qadmin_' + ''.join(secrets.choice(alphabet) for _ in range(4)))
PYEOF
}

QILNMP_panel_gen_password() {
  python3 - << 'PYEOF'
import secrets, string
alphabet = string.ascii_letters + string.digits + '@#%^&_-'
print(''.join(secrets.choice(alphabet) for _ in range(16)))
PYEOF
}

QILNMP_panel_hash_password() {
  local raw_pw="$1"
  QILNMP_PW_INPUT="${raw_pw}" python3 - << 'PYEOF'
import hashlib, os, secrets
pw = os.environ['QILNMP_PW_INPUT'].encode('utf-8')
salt = secrets.token_bytes(16)
iters = 200000
dk = hashlib.pbkdf2_hmac('sha256', pw, salt, iters)
print(f"pbkdf2_sha256${iters}${salt.hex()}${dk.hex()}")
PYEOF
}

QILNMP_panel_ensure_tls_cert() {
  local force="${1:-0}"
  if [ "${force}" != "1" ] && [ -s "${QILNMP_PANEL_CERT}" ] && [ -s "${QILNMP_PANEL_KEY}" ]; then
    return 0
  fi
  if ! command -v openssl >/dev/null 2>&1; then
    echo "${CFAILURE}【错误】未检测到 openssl，无法生成面板 HTTPS 证书。请先安装 openssl。${CEND}" >&2
    return 1
  fi
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -subj "/CN=QILNMP-Security-Panel" \
    -keyout "${QILNMP_PANEL_KEY}" \
    -out "${QILNMP_PANEL_CERT}" >/dev/null 2>&1 || {
    echo "${CFAILURE}【错误】生成自签名 HTTPS 证书失败。${CEND}" >&2
    return 1
  }
  chmod 600 "${QILNMP_PANEL_KEY}" 2>/dev/null || true
  chmod 644 "${QILNMP_PANEL_CERT}" 2>/dev/null || true
}

QILNMP_panel_write_systemd_unit() {
  local tpl="${oneinstack_dir}/init.d/${QILNMP_PANEL_SERVICE_NAME}.service.tpl"
  [ -f "${tpl}" ] || {
    echo "${CFAILURE}【错误】缺少 systemd 服务模板: ${tpl}${CEND}" >&2
    return 1
  }
  if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
    sed \
      -e "s|@QILNMP_DIR@|${oneinstack_dir}|g" \
      -e "s|@PANEL_CONF@|${QILNMP_PANEL_CONF}|g" \
      "${tpl}" > "${QILNMP_PANEL_UNIT_FILE}"
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
}

QILNMP_panel_sync_fail2ban() {
  local mode="$1" # enabled | disabled | remove
  local filter_tpl="${oneinstack_dir}/config/security/fail2ban-qilnmp-panel.filter"
  local jail_tpl="${oneinstack_dir}/config/security/fail2ban-qilnmp-panel.conf.tpl"

  if [ "${mode}" == "remove" ]; then
    rm -f "${QILNMP_PANEL_F2B_JAIL}" "${QILNMP_PANEL_F2B_FILTER}"
    if Fail2ban_server_installed && Test_fail2ban_config; then
      Restart_fail2ban_service >/dev/null 2>&1 || true
    fi
    return 0
  fi

  Fail2ban_server_installed || return 0
  [ -f "${filter_tpl}" ] && [ -f "${jail_tpl}" ] || return 0

  QILNMP_panel_load_conf
  local enabled_flag=false
  [ "${mode}" == "enabled" ] && enabled_flag=true

  local banaction
  banaction=$(QILNMP_security_detect_banaction 2>/dev/null) || return 0

  touch "${QILNMP_PANEL_AUTH_LOG}" 2>/dev/null
  chmod 600 "${QILNMP_PANEL_AUTH_LOG}" 2>/dev/null || true

  local bak_jail bak_filter
  bak_jail=$(mktemp /tmp/qilnmp-panel-jail.XXXXXX)
  bak_filter=$(mktemp /tmp/qilnmp-panel-filter.XXXXXX)
  [ -f "${QILNMP_PANEL_F2B_JAIL}" ] && cp -a "${QILNMP_PANEL_F2B_JAIL}" "${bak_jail}"
  [ -f "${QILNMP_PANEL_F2B_FILTER}" ] && cp -a "${QILNMP_PANEL_F2B_FILTER}" "${bak_filter}"

  mkdir -p "$(dirname "${QILNMP_PANEL_F2B_JAIL}")" "$(dirname "${QILNMP_PANEL_F2B_FILTER}")"
  cp -f "${filter_tpl}" "${QILNMP_PANEL_F2B_FILTER}"

  local port_val="${PANEL_PORT:-18080}"
  local ignoreip_val="${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}"

  awk \
    -v enabled="${enabled_flag}" \
    -v port="${port_val}" \
    -v logpath="${QILNMP_PANEL_AUTH_LOG}" \
    -v ignoreip="${ignoreip_val}" \
    -v banaction="${banaction}" \
    '{
      gsub("@ENABLED@", enabled);
      gsub("@PORT@", port);
      gsub("@LOGPATH@", logpath);
      gsub("@IGNOREIP@", ignoreip);
      gsub("@BANACTION@", banaction);
      print;
    }' "${jail_tpl}" > "${QILNMP_PANEL_F2B_JAIL}"

  if Test_fail2ban_config; then
    Restart_fail2ban_service >/dev/null 2>&1 || true
    rm -f "${bak_jail}" "${bak_filter}"
    return 0
  else
    [ -s "${bak_jail}" ] && cp -a "${bak_jail}" "${QILNMP_PANEL_F2B_JAIL}" || rm -f "${QILNMP_PANEL_F2B_JAIL}"
    [ -s "${bak_filter}" ] && cp -a "${bak_filter}" "${QILNMP_PANEL_F2B_FILTER}" || rm -f "${QILNMP_PANEL_F2B_FILTER}"
    rm -f "${bak_jail}" "${bak_filter}"
    return 1
  fi
}

QILNMP_panel_cancel_timer() {
  if [ "${QILNMP_PANEL_FROM_TIMER:-0}" != "1" ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl stop qilnmp-sec-panel-timer.service >/dev/null 2>&1 || true
    systemctl reset-failed qilnmp-sec-panel-timer.service >/dev/null 2>&1 || true
  fi
  if [ -f "${QILNMP_PANEL_TIMER_PID_FILE}" ]; then
    local tpid
    tpid=$(cat "${QILNMP_PANEL_TIMER_PID_FILE}" 2>/dev/null)
    if [ -n "${tpid}" ] && [ "${tpid}" != "$$" ] && [ "${tpid}" != "${PPID:-0}" ]; then
      kill -9 "${tpid}" >/dev/null 2>&1 || true
    fi
  fi
  rm -f "${QILNMP_PANEL_TIMER_PID_FILE}" "${QILNMP_PANEL_TIMER_INFO_FILE}"
}

QILNMP_panel_is_running() {
  if command -v systemctl >/dev/null 2>&1 && [ -f "${QILNMP_PANEL_UNIT_FILE}" ]; then
    systemctl is-active "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 && return 0
  fi
  if [ -f "${QILNMP_PANEL_PID_FILE}" ]; then
    local pid
    pid=$(cat "${QILNMP_PANEL_PID_FILE}" 2>/dev/null)
    [ -n "${pid}" ] && kill -0 "${pid}" >/dev/null 2>&1 && return 0
  fi
  return 1
}

QILNMP_panel_start_service() {
  local srv_script
  srv_script=$(QILNMP_panel_server_script)
  if [ ! -f "${srv_script}" ]; then
    echo "${CYELLOW}【提示】Web 面板配置与安全底座已就绪（服务端文件 ${srv_script} 待下一步生成后自动拉起）。${CEND}"
    return 0
  fi

  if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
    QILNMP_panel_write_systemd_unit || return 1
    systemctl restart "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || systemctl start "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || {
      echo "${CFAILURE}【错误】启动 systemd 服务 ${QILNMP_PANEL_SERVICE_NAME} 失败。${CEND}" >&2
      return 1
    }
  else
    QILNMP_panel_stop_process_only
    nohup python3 "${srv_script}" --config "${QILNMP_PANEL_CONF}" >/dev/null 2>&1 &
    echo $! > "${QILNMP_PANEL_PID_FILE}"
  fi
}

QILNMP_panel_stop_process_only() {
  if command -v systemctl >/dev/null 2>&1 && [ -f "${QILNMP_PANEL_UNIT_FILE}" ]; then
    systemctl stop "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || true
  fi
  if [ -f "${QILNMP_PANEL_PID_FILE}" ]; then
    local pid i
    pid=$(cat "${QILNMP_PANEL_PID_FILE}" 2>/dev/null)
    if [ -n "${pid}" ] && kill -0 "${pid}" >/dev/null 2>&1; then
      kill "${pid}" >/dev/null 2>&1 || true
      for i in $(seq 1 30); do
        kill -0 "${pid}" >/dev/null 2>&1 || break
        sleep 0.1
      done
      kill -0 "${pid}" >/dev/null 2>&1 && kill -9 "${pid}" >/dev/null 2>&1 || true
    fi
    rm -f "${QILNMP_PANEL_PID_FILE}"
  fi
}

QILNMP_panel_public_ip() {
  local ip=""
  if command -v ip >/dev/null 2>&1; then
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
  fi
  if [ -z "${ip}" ] && command -v hostname >/dev/null 2>&1; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  fi
  echo "${ip:-<服务器IP>}"
}

QILNMP_panel_print_access_info() {
  local plain_password="${1:-}"
  QILNMP_panel_load_conf
  local host_ip
  host_ip=$(QILNMP_panel_public_ip)

  echo
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "${CSUCCESS}                QILNMP Web 安全管理面板访问信息                        ${CEND}"
  echo "${CSUCCESS}=======================================================================${CEND}"
  if [ "${PANEL_BIND}" == "127.0.0.1" ]; then
    echo "  • 监听模式   : ${CGREEN}仅本机 127.0.0.1（最安全，不暴露公网端口）${CEND}"
    echo "  • 面板地址   : ${CMSG}https://127.0.0.1:${PANEL_PORT}${PANEL_ENTRY_PATH}${CEND}"
    echo "  • SSH 隧道   : ${CYELLOW}ssh -L ${PANEL_PORT}:127.0.0.1:${PANEL_PORT} root@${host_ip}${CEND}"
  else
    echo "  • 监听模式   : ${CMSG}公网访问 (0.0.0.0:${PANEL_PORT}) + HTTPS + 随机安全入口${CEND}"
    echo "  • 面板地址   : ${CMSG}https://${host_ip}:${PANEL_PORT}${PANEL_ENTRY_PATH}${CEND}"
    echo "  • 端口放行   : ${CYELLOW}请确保云服务器安全组/防火墙已放行 TCP ${PANEL_PORT}${CEND}"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -wq active; then
      echo "                 (检测到 UFW 开启，可执行: ufw allow ${PANEL_PORT}/tcp)"
    elif command -v firewall-cmd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 && systemctl is-active firewalld >/dev/null 2>&1; then
      echo "                 (检测到 firewalld 开启，可执行: firewall-cmd --add-port=${PANEL_PORT}/tcp --permanent && firewall-cmd --reload)"
    fi
  fi
  echo "  • 登录账号   : ${CMSG}${PANEL_USER}${CEND}"
  if [ -n "${plain_password}" ]; then
    echo "  • 登录密码   : ${CGREEN}${plain_password}${CEND}  ${CYELLOW}(仅本次明文显示，请妥善保存！)${CEND}"
  else
    echo "  • 登录密码   : (已加密存储；如忘记请执行 ./security.sh --panel-reset 重置)"
  fi
  echo "  • TLS 证书   : 自签名 HTTPS（首次打开浏览器点击“高级 -> 继续访问”即可）"
  if [ -f "${QILNMP_PANEL_TIMER_INFO_FILE}" ]; then
    local EXPIRE_TS="" MINUTES=""
    . "${QILNMP_PANEL_TIMER_INFO_FILE}"
    local now_ts
    now_ts=$(date +%s)
    if [ -n "${EXPIRE_TS}" ] && [ "${EXPIRE_TS}" -gt "${now_ts}" ]; then
      local rem_min=$(((EXPIRE_TS - now_ts + 59) / 60))
      echo "  • 限时状态   : ${CYELLOW}临时开启中，约 ${rem_min} 分钟后自动关闭面板端口${CEND}"
    fi
  fi
  echo "  • 应急命令   : ./security.sh --panel-disable | --panel-reset | --panel-info"
  echo "${CSUCCESS}=======================================================================${CEND}"
}

QILNMP_panel_install() {
  local bind_mode="${1:-0.0.0.0}"
  local custom_port="${2:-}"
  local minutes="${3:-0}"

  QILNMP_panel_require_python3 || return 1

  if QILNMP_panel_is_installed; then
    echo "${CYELLOW}【提示】Web 安全面板此前已初始化，将为您直接开启服务。${CEND}"
    QILNMP_panel_enable "${minutes}"
    return $?
  fi

  local port=""
  if [ -n "${custom_port}" ]; then
    QILNMP_panel_is_valid_port "${custom_port}" || {
      echo "${CFAILURE}【错误】端口无效（需在 1024-65535 之间）: ${custom_port}${CEND}" >&2
      return 1
    }
    QILNMP_panel_is_port_free "${custom_port}" || {
      echo "${CFAILURE}【错误】端口 ${custom_port} 已被占用。${CEND}" >&2
      return 1
    }
    port="${custom_port}"
  else
    port=$(QILNMP_panel_pick_free_port) || {
      echo "${CFAILURE}【错误】未能分配空闲高位端口。${CEND}" >&2
      return 1
    }
  fi

  [ "${bind_mode}" == "local" ] && bind_mode="127.0.0.1"
  [ "${bind_mode}" == "public" ] && bind_mode="0.0.0.0"
  if [ "${bind_mode}" != "127.0.0.1" ] && [ "${bind_mode}" != "0.0.0.0" ]; then
    bind_mode="0.0.0.0"
  fi

  QILNMP_panel_ensure_tls_cert 0 || return 1

  local entry_path username plain_pw pass_hash
  entry_path=$(QILNMP_panel_gen_entry_path)
  username=$(QILNMP_panel_gen_username)
  plain_pw=$(QILNMP_panel_gen_password)
  pass_hash=$(QILNMP_panel_hash_password "${plain_pw}")

  PANEL_INSTALLED="1"
  PANEL_ENABLED="1"
  PANEL_BIND="${bind_mode}"
  PANEL_PORT="${port}"
  PANEL_ENTRY_PATH="${entry_path}"
  PANEL_USER="${username}"
  PANEL_PASS_HASH="${pass_hash}"
  PANEL_CERT="${QILNMP_PANEL_CERT}"
  PANEL_KEY="${QILNMP_PANEL_KEY}"
  PANEL_AUTH_LOG="${QILNMP_PANEL_AUTH_LOG}"
  PANEL_SESSION_TTL="900"
  PANEL_QILNMP_DIR="${oneinstack_dir}"
  QILNMP_panel_save_conf

  touch "${QILNMP_PANEL_AUTH_LOG}" 2>/dev/null
  chmod 600 "${QILNMP_PANEL_AUTH_LOG}" 2>/dev/null || true

  QILNMP_panel_enable "${minutes}" "${plain_pw}"
}

QILNMP_panel_enable() {
  local minutes="${1:-0}"
  local plain_pw="${2:-}"

  QILNMP_panel_require_python3 || return 1
  if ! QILNMP_panel_is_installed; then
    QILNMP_panel_install "0.0.0.0" "" "${minutes}"
    return $?
  fi

  QILNMP_panel_load_conf
  QILNMP_panel_ensure_tls_cert 0 || return 1

  PANEL_ENABLED="1"
  PANEL_QILNMP_DIR="${oneinstack_dir}"
  QILNMP_panel_save_conf

  QILNMP_panel_cancel_timer
  if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
    QILNMP_panel_write_systemd_unit || return 1
    if [[ "${minutes}" =~ ^[0-9]+$ ]] && [ "${minutes}" -gt 0 ]; then
      systemctl disable "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || true
    else
      systemctl enable "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || true
    fi
  fi
  QILNMP_panel_sync_fail2ban "enabled" || true

  if [[ "${minutes}" =~ ^[0-9]+$ ]] && [ "${minutes}" -gt 0 ]; then
    local start_ts expire_ts timer_started=0
    start_ts=$(date +%s)
    expire_ts=$((start_ts + minutes * 60))
    cat > "${QILNMP_PANEL_TIMER_INFO_FILE}" << EOF
MINUTES='${minutes}'
START_TS='${start_ts}'
EXPIRE_TS='${expire_ts}'
EOF
    if command -v systemd-run >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl stop qilnmp-sec-panel-timer.service >/dev/null 2>&1 || true
      systemctl reset-failed qilnmp-sec-panel-timer.service >/dev/null 2>&1 || true
      if systemd-run --quiet --no-block --unit="qilnmp-sec-panel-timer" \
        /bin/bash -c 'sleep "$1"; export QILNMP_PANEL_FROM_TIMER=1; "$2/security.sh" --panel-disable >/dev/null 2>&1; rm -f "$3" "$4"' \
        _ "$((minutes * 60))" "${oneinstack_dir}" "${QILNMP_PANEL_TIMER_PID_FILE}" "${QILNMP_PANEL_TIMER_INFO_FILE}" >/dev/null 2>&1; then
        timer_started=1
      fi
    fi
    if [ "${timer_started}" != "1" ]; then
      (
        sleep $((minutes * 60))
        QILNMP_PANEL_FROM_TIMER=1 "${oneinstack_dir}/security.sh" --panel-disable >/dev/null 2>&1
        rm -f "${QILNMP_PANEL_TIMER_PID_FILE}" "${QILNMP_PANEL_TIMER_INFO_FILE}"
      ) >/dev/null 2>&1 &
      echo $! > "${QILNMP_PANEL_TIMER_PID_FILE}"
    fi
    QILNMP_security_audit "临时开启 Web 安全面板 (${minutes} 分钟, 端口 ${PANEL_PORT})"
  else
    QILNMP_security_audit "开启 Web 安全面板 (监听 ${PANEL_BIND}:${PANEL_PORT})"
  fi

  QILNMP_panel_start_service || return 1
  QILNMP_panel_print_access_info "${plain_pw}"
}

QILNMP_panel_disable() {
  QILNMP_panel_cancel_timer
  if command -v systemctl >/dev/null 2>&1 && [ -f "${QILNMP_PANEL_UNIT_FILE}" ]; then
    systemctl disable "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || true
  fi

  if QILNMP_panel_is_installed; then
    QILNMP_panel_load_conf
    PANEL_ENABLED="0"
    QILNMP_panel_save_conf
  fi

  QILNMP_panel_sync_fail2ban "disabled" || true
  if [ "${QILNMP_PANEL_FROM_TIMER:-0}" == "1" ]; then
    QILNMP_security_audit "Web 安全面板临时开启到期，已自动关闭"
  else
    QILNMP_security_audit "关闭 Web 安全面板服务（底层防 CC/防篡改继续生效）"
  fi
  QILNMP_panel_stop_process_only
  echo "${CSUCCESS}Web 安全面板已关闭。服务器底层防 CC 与防篡改保护仍保持运行。${CEND}"
}

QILNMP_panel_uninstall() {
  QILNMP_panel_cancel_timer
  QILNMP_panel_stop_process_only

  if command -v systemctl >/dev/null 2>&1 && [ -f "${QILNMP_PANEL_UNIT_FILE}" ]; then
    systemctl disable "${QILNMP_PANEL_SERVICE_NAME}" >/dev/null 2>&1 || true
    rm -f "${QILNMP_PANEL_UNIT_FILE}"
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi

  QILNMP_panel_sync_fail2ban "remove" || true
  rm -f "${QILNMP_PANEL_CONF}" "${QILNMP_PANEL_CERT}" "${QILNMP_PANEL_KEY}" "${QILNMP_PANEL_PID_FILE}" "${QILNMP_PANEL_AUTH_LOG}"
  QILNMP_security_audit "彻底卸载 Web 安全面板模块"
  echo "${CSUCCESS}Web 安全面板已彻底卸载，所有面板配置与临时凭证已清理。${CEND}"
}

QILNMP_panel_reset() {
  QILNMP_panel_require_python3 || return 1
  if ! QILNMP_panel_is_installed; then
    echo "${CYELLOW}【提示】Web 安全面板尚未安装，请先执行 ./security.sh --panel-install。${CEND}"
    return 1
  fi

  QILNMP_panel_load_conf
  local new_entry new_pw new_hash
  new_entry=$(QILNMP_panel_gen_entry_path)
  new_pw=$(QILNMP_panel_gen_password)
  new_hash=$(QILNMP_panel_hash_password "${new_pw}")

  PANEL_ENTRY_PATH="${new_entry}"
  PANEL_PASS_HASH="${new_hash}"
  QILNMP_panel_save_conf

  if [ "${PANEL_ENABLED}" == "1" ] || QILNMP_panel_is_running; then
    QILNMP_panel_start_service || return 1
  fi
  QILNMP_security_audit "重置 Web 安全面板安全入口与管理员密码"
  QILNMP_panel_print_access_info "${new_pw}"
}

QILNMP_panel_set_bind() {
  local mode="$1"
  if ! QILNMP_panel_is_installed; then
    echo "${CFAILURE}【错误】Web 安全面板尚未安装。${CEND}" >&2
    return 1
  fi

  local target_bind=""
  case "${mode}" in
    local|127.0.0.1) target_bind="127.0.0.1" ;;
    public|0.0.0.0)  target_bind="0.0.0.0" ;;
    *)
      echo "${CFAILURE}【错误】监听模式仅支持 local (127.0.0.1) 或 public (0.0.0.0)。${CEND}" >&2
      return 1
      ;;
  esac

  QILNMP_panel_load_conf
  PANEL_BIND="${target_bind}"
  QILNMP_panel_save_conf
  QILNMP_security_audit "修改 Web 安全面板监听地址为: ${target_bind}"
  if [ "${PANEL_ENABLED}" == "1" ] || QILNMP_panel_is_running; then
    QILNMP_panel_start_service || return 1
  fi
  QILNMP_panel_print_access_info
}

QILNMP_panel_set_port() {
  local new_port="$1"
  QILNMP_panel_require_python3 || return 1
  if ! QILNMP_panel_is_installed; then
    echo "${CFAILURE}【错误】Web 安全面板尚未安装。${CEND}" >&2
    return 1
  fi
  QILNMP_panel_is_valid_port "${new_port}" || {
    echo "${CFAILURE}【错误】端口无效（需在 1024-65535 之间）: ${new_port}${CEND}" >&2
    return 1
  }

  QILNMP_panel_load_conf
  if [ "${new_port}" != "${PANEL_PORT}" ]; then
    QILNMP_panel_is_port_free "${new_port}" || {
      echo "${CFAILURE}【错误】端口 ${new_port} 已被占用。${CEND}" >&2
      return 1
    }
    PANEL_PORT="${new_port}"
    QILNMP_panel_save_conf
    if [ "${PANEL_ENABLED}" == "1" ] || QILNMP_panel_is_running; then
      QILNMP_panel_sync_fail2ban "enabled" || true
    fi
    QILNMP_security_audit "修改 Web 安全面板端口为: ${new_port}"
    if [ "${PANEL_ENABLED}" == "1" ] || QILNMP_panel_is_running; then
      QILNMP_panel_start_service || return 1
    fi
  fi
  QILNMP_panel_print_access_info
}

QILNMP_panel_set_password() {
  local raw_pw="$1"
  QILNMP_panel_require_python3 || return 1
  if ! QILNMP_panel_is_installed; then
    echo "${CFAILURE}【错误】Web 安全面板尚未安装。${CEND}" >&2
    return 1
  fi
  if [ ${#raw_pw} -lt 10 ]; then
    echo "${CFAILURE}【错误】面板密码长度至少需要 10 位。${CEND}" >&2
    return 1
  fi

  QILNMP_panel_load_conf
  PANEL_PASS_HASH=$(QILNMP_panel_hash_password "${raw_pw}")
  QILNMP_panel_save_conf
  if [ "${PANEL_ENABLED}" == "1" ] || QILNMP_panel_is_running; then
    QILNMP_panel_start_service || return 1
  fi
  QILNMP_security_audit "更新 Web 安全面板登录密码"
  echo "${CSUCCESS}Web 安全面板密码已更新并生效。${CEND}"
}

QILNMP_panel_summary() {
  if ! QILNMP_panel_is_installed; then
    echo "未安装 (可选，仅新手按需开启)"
    return 0
  fi
  QILNMP_panel_load_conf
  local bind_label="公网+随机入口"
  [ "${PANEL_BIND}" == "127.0.0.1" ] && bind_label="仅本机127.0.0.1"
  if QILNMP_panel_is_running; then
    echo "运行中 (端口 ${PANEL_PORT}, ${bind_label})"
  elif [ "${PANEL_ENABLED}" == "1" ]; then
    echo "已配置待启动 (端口 ${PANEL_PORT}, ${bind_label})"
  else
    echo "已暂停 (端口 ${PANEL_PORT}, 零端口暴露)"
  fi
}

QILNMP_panel_status() {
  if ! QILNMP_panel_is_installed; then
    echo "QILNMP Web Panel: not-installed"
    echo "Tip: Run './security.sh --panel-install' only if you want an optional beginner-friendly web UI."
    return 0
  fi

  QILNMP_panel_load_conf
  local running="no"
  QILNMP_panel_is_running && running="yes"
  echo "QILNMP Web Panel installed: yes"
  echo "Panel enabled: ${PANEL_ENABLED}"
  echo "Panel running: ${running}"
  echo "Listen bind: ${PANEL_BIND}:${PANEL_PORT}"
  echo "Entry path: ${PANEL_ENTRY_PATH}"
  echo "Admin user: ${PANEL_USER}"
  echo "Auth log: ${PANEL_AUTH_LOG}"
  QILNMP_panel_print_access_info
}

QILNMP_panel_interactive_menu() {
  while :; do
    echo
    echo "${CSUCCESS}=======================================================================${CEND}"
    echo "${CSUCCESS}                QILNMP Web 安全管理面板 (可选模块)                     ${CEND}"
    echo "${CSUCCESS}=======================================================================${CEND}"
    echo "  当前状态: $(QILNMP_panel_summary)"
    echo "  安全机制: 随机高位端口 + 随机入口路径 + HTTPS + Fail2ban 防爆破联动"
    echo "-----------------------------------------------------------------------"
    if ! QILNMP_panel_is_installed; then
      echo "  1. 安装并启用 Web 面板 (默认：公网随机端口 + 随机入口 + HTTPS)"
      echo "  2. 安装并启用 Web 面板 (高安全模式：仅本机 127.0.0.1 监听)"
      echo "  3. 安装并限时开启 Web 面板 (如 60 分钟后自动关闭端口)"
    else
      echo "  1. 开启 Web 面板（常驻运行）"
      echo "  2. 临时限时开启 Web 面板（到期自动关闭端口，平时零暴露）"
      echo "  3. 暂停关闭 Web 面板（保留底层防 CC/防篡改）"
      echo "  4. 查看当前面板访问地址与状态"
      echo "  5. 重置安全入口路径与登录密码"
      echo "  6. 切换监听模式（公网访问 0.0.0.0 <-> 仅本机 127.0.0.1）"
      echo "  7. 修改面板端口"
      echo "  8. 彻底卸载 Web 面板"
    fi
    echo "  q. 返回主菜单"
    echo "-----------------------------------------------------------------------"

    read -e -p "请选择操作: " p_choice
    if ! QILNMP_panel_is_installed; then
      case "${p_choice}" in
        1)
          QILNMP_panel_install "0.0.0.0" "" "0"
          ;;
        2)
          QILNMP_panel_install "127.0.0.1" "" "0"
          ;;
        3)
          read -e -p "请输入临时开启时长（分钟）[默认 60]: " p_min
          p_min=${p_min:-60}
          QILNMP_panel_install "0.0.0.0" "" "${p_min}"
          ;;
        q|Q)
          break
          ;;
        *)
          echo "${CWARNING}输入无效，请选择 1-3 或 q 返回。${CEND}"
          ;;
      esac
    else
      case "${p_choice}" in
        1)
          QILNMP_panel_enable "0"
          ;;
        2)
          read -e -p "请输入临时开启时长（分钟）[默认 60]: " p_min
          p_min=${p_min:-60}
          QILNMP_panel_enable "${p_min}"
          ;;
        3)
          QILNMP_panel_disable
          ;;
        4)
          QILNMP_panel_status
          ;;
        5)
          read -e -p "确认重置随机安全入口和登录密码？[y/N]: " confirm_rst
          confirm_rst=${confirm_rst:-n}
          [[ "${confirm_rst}" =~ ^[yY]$ ]] && QILNMP_panel_reset
          ;;
        6)
          QILNMP_panel_load_conf
          if [ "${PANEL_BIND}" == "127.0.0.1" ]; then
            read -e -p "当前为仅本机 127.0.0.1，是否切换为公网 0.0.0.0（随机入口+HTTPS）？[y/N]: " sw
            [[ "${sw}" =~ ^[yY]$ ]] && QILNMP_panel_set_bind "public"
          else
            read -e -p "当前为公网 0.0.0.0，是否切换为仅本机 127.0.0.1（需 SSH 隧道访问）？[y/N]: " sw
            [[ "${sw}" =~ ^[yY]$ ]] && QILNMP_panel_set_bind "local"
          fi
          ;;
        7)
          read -e -p "请输入新的面板端口 (1024-65535): " new_port
          [ -n "${new_port}" ] && QILNMP_panel_set_port "${new_port}"
          ;;
        8)
          read -e -p "确认彻底卸载 Web 安全面板（不影响防 CC 与防篡改）？[y/N]: " confirm_un
          confirm_un=${confirm_un:-n}
          if [[ "${confirm_un}" =~ ^[yY]$ ]]; then
            QILNMP_panel_uninstall
          fi
          ;;
        q|Q)
          break
          ;;
        *)
          echo "${CWARNING}输入无效，请选择 1-8 或 q 返回。${CEND}"
          ;;
      esac
    fi
  done
}
