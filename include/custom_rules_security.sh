#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 自定义多路径 Fail2ban 监控规则管理模块
#          支持按不同站点日志、不同 URI 路径、HTTP 方法与状态码创建独立自动封禁规则

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_CUSTOM_RULES_DIR=${QILNMP_CUSTOM_RULES_DIR:-${QILNMP_SECURITY_ROOT}/custom_rules}

QILNMP_custom_rule_conf_file() {
  local rule_id="$1"
  echo "${QILNMP_CUSTOM_RULES_DIR}/${rule_id}.conf"
}

QILNMP_custom_rule_jail_name() {
  local rule_id="$1"
  echo "qilnmp-rule-${rule_id}"
}

QILNMP_custom_rule_filter_file() {
  local rule_id="$1"
  echo "/etc/fail2ban/filter.d/$(QILNMP_custom_rule_jail_name "${rule_id}").conf"
}

QILNMP_custom_rule_jail_file() {
  local rule_id="$1"
  echo "/etc/fail2ban/jail.d/$(QILNMP_custom_rule_jail_name "${rule_id}").conf"
}

QILNMP_custom_rule_is_valid_id() {
  local rule_id="$1"
  [[ "${rule_id}" =~ ^[a-z0-9][a-z0-9_-]{1,30}$ ]] || return 1
  [ "${rule_id}" != "nginx-cc" ] && [ "${rule_id}" != "panel-auth" ]
}

QILNMP_custom_rule_validate_name() {
  local raw="$1"
  local cleaned
  cleaned=$(printf '%s' "${raw}" | tr -d "\r\n'\"\\\`\$" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -n "${cleaned}" ] && [ ${#cleaned} -le 48 ] || {
    echo "${CFAILURE}Error: rule name must be 1-48 safe characters.${CEND}" >&2
    return 1
  }
  echo "${cleaned}"
}

QILNMP_custom_rule_validate_method() {
  local m="${1^^}"
  case "${m}" in
    ALL|GET|POST) echo "${m}" ;;
    *)
      echo "${CFAILURE}Error: method must be ALL, GET, or POST.${CEND}" >&2
      return 1
      ;;
  esac
}

QILNMP_custom_rule_validate_status() {
  local raw="${1^^}"
  local normalized token
  local tokens=()
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  if [ -z "${normalized}" ] || [ "${normalized}" == "ANY" ]; then
    echo "ANY"
    return 0
  fi

  IFS=' ' read -r -a tokens <<< "${normalized}"
  for token in "${tokens[@]}"; do
    [ -z "${token}" ] && continue
    if [[ ! "${token}" =~ ^[1-5][0-9]{2}$ ]]; then
      echo "${CFAILURE}Error: invalid HTTP status code: ${token}${CEND}" >&2
      return 1
    fi
    list+=("${token}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    echo "ANY"
    return 0
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_custom_rule_validate_paths() {
  local raw="$1"
  local trimmed
  trimmed=$(printf '%s' "${raw}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  case "${trimmed^^}" in
    ""|"*"|"ALL"|"ANY")
      echo "*"
      return 0
      ;;
  esac
  local validated
  validated=$(QILNMP_security_validate_sensitive_paths "${trimmed}") || return 1
  if [ -z "${validated}" ]; then
    echo "*"
    return 0
  fi
  echo "${validated}"
}

QILNMP_custom_rule_validate_referer_mode() {
  local raw="${1,,}"
  case "${raw}" in
    ""|"any") echo "any" ;;
    "empty"|"match"|"exclude") echo "${raw}" ;;
    *)
      echo "${CFAILURE}Error: referer mode must be any, empty, match, or exclude.${CEND}" >&2
      return 1
      ;;
  esac
}

QILNMP_custom_rule_validate_patterns() {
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
    if [ ${#list[@]} -gt 30 ]; then
      echo "${CFAILURE}Error: too many ${label} entries (max 30).${CEND}" >&2
      return 1
    fi
  done < <(printf '%s\n' "${raw}" | tr ',\r\n' '\n\n\n')

  if [ ${#list[@]} -eq 0 ]; then
    echo ""
    return 0
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_custom_rule_escape_regex_alt() {
  local csv="$1"
  local parts=()
  local item esc
  local old_ifs="${IFS}"
  IFS=','
  for item in ${csv}; do
    [ -z "${item}" ] && continue
    esc="${item//./\\.}"
    esc="${esc//+/\\+}"
    parts+=("${esc}")
  done
  IFS="${old_ifs}"
  (IFS='|'; echo "${parts[*]}")
}

QILNMP_custom_rule_validate_exclude_paths() {
  local raw="$1"
  local trimmed
  trimmed=$(printf '%s' "${raw}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  if [ -z "${trimmed}" ]; then
    echo ""
    return 0
  fi
  QILNMP_security_validate_sensitive_paths "${trimmed}" || return 1
}

QILNMP_custom_rule_render_fail2ban() {
  local rule_id="$1"
  local rule_conf
  rule_conf=$(QILNMP_custom_rule_conf_file "${rule_id}")
  [ -f "${rule_conf}" ] || return 1

  local RULE_ID="" RULE_NAME="" RULE_ENABLED="1" RULE_LOGPATH="" RULE_PATHS=""
  local RULE_METHOD="ALL" RULE_STATUS="ANY" RULE_FINDTIME="60" RULE_MAXRETRY="5"
  local RULE_BANTIME="3600" RULE_IGNORE_BOTS="1" RULE_BAN_MODE="auto"
  local RULE_REFERER_MODE="any" RULE_REFERER_PATTERNS="" RULE_UA_PATTERNS="" RULE_EXCLUDE_PATHS=""
  . "${rule_conf}"

  local filter_file jail_file jail_name
  jail_name=$(QILNMP_custom_rule_jail_name "${rule_id}")
  filter_file=$(QILNMP_custom_rule_filter_file "${rule_id}")
  jail_file=$(QILNMP_custom_rule_jail_file "${rule_id}")

  local method_rx="(?:GET|POST|HEAD|PUT|DELETE|OPTIONS|PATCH)"
  [ "${RULE_METHOD}" == "GET" ] && method_rx="GET"
  [ "${RULE_METHOD}" == "POST" ] && method_rx="POST"

  local status_rx="[0-9]{3}"
  if [ -n "${RULE_STATUS}" ] && [ "${RULE_STATUS}" != "ANY" ]; then
    status_rx="(?:${RULE_STATUS//,/|})"
  fi

  local ref_mode="${RULE_REFERER_MODE:-any}"
  local ref_pats="${RULE_REFERER_PATTERNS:-}"
  local ua_pats="${RULE_UA_PATTERNS:-}"
  local excl_paths="${RULE_EXCLUDE_PATHS:-}"

  local req_part=""
  if [ -z "${RULE_PATHS}" ] || [ "${RULE_PATHS}" == "*" ]; then
    req_part="${method_rx} [^\"]*"
  else
    local path_parts=()
    local item escaped
    local old_ifs="${IFS}"
    IFS=','
    for item in ${RULE_PATHS}; do
      [ -z "${item}" ] && continue
      escaped="${item//./\\.}"
      if [ "${item}" == "/" ]; then
        path_parts+=("/(?=[ ?\"])")
      elif [[ "${item}" == */ ]]; then
        path_parts+=("${escaped}")
      else
        path_parts+=("${escaped}(?=[/? \"])")
      fi
    done
    IFS="${old_ifs}"
    local path_rx
    path_rx=$(IFS='|'; echo "${path_parts[*]}")
    req_part="${method_rx} (?:${path_rx})[^\"]*"
  fi

  local ref_field='[^"]*'
  local ref_ignore_rx=""
  case "${ref_mode}" in
    empty)
      ref_field='-'
      ;;
    match)
      if [ -n "${ref_pats}" ]; then
        local ref_alt
        ref_alt=$(QILNMP_custom_rule_escape_regex_alt "${ref_pats}")
        [ -n "${ref_alt}" ] && ref_field="[^\"]*(?:${ref_alt})[^\"]*"
      fi
      ;;
    exclude)
      if [ -n "${ref_pats}" ]; then
        local ref_ex_alt
        ref_ex_alt=$(QILNMP_custom_rule_escape_regex_alt "${ref_pats}")
        [ -n "${ref_ex_alt}" ] && ref_ignore_rx="^[^\"]*\"[A-Z]+ [^\"]*\" [0-9]{3} (?:[0-9]+|-) \"[^\"]*(?:${ref_ex_alt})[^\"]*\""
      fi
      ;;
  esac

  local ua_field='[^"]*'
  if [ -n "${ua_pats}" ]; then
    local ua_alt
    ua_alt=$(QILNMP_custom_rule_escape_regex_alt "${ua_pats}")
    [ -n "${ua_alt}" ] && ua_field="[^\"]*(?:${ua_alt})[^\"]*"
  fi

  local failregex_line=""
  if [ "${ref_mode}" == "any" ] && [ -z "${ua_pats}" ]; then
    failregex_line="^<HOST> - .*\"${req_part}\" ${status_rx} (?:[0-9]+|-)"
  else
    failregex_line="^<HOST> - \\S+ \\[[^\\]]*\\] \"${req_part}\" ${status_rx} (?:[0-9]+|-) \"${ref_field}\" \"${ua_field}\""
  fi

  local ignore_parts=()
  if [ "${RULE_IGNORE_BOTS}" == "1" ]; then
    local cc_filter_tpl="${oneinstack_dir}/config/security/fail2ban-qilnmp-nginx-cc.filter"
    if [ -f "${cc_filter_tpl}" ]; then
      local bot_ig
      bot_ig=$(grep '^ignoreregex' "${cc_filter_tpl}" | head -n 1 | sed 's/^ignoreregex[[:space:]]*=[[:space:]]*//')
      [ -n "${bot_ig}" ] && ignore_parts+=("${bot_ig}")
    fi
  fi
  if [ -n "${excl_paths}" ]; then
    local ex_parts=()
    local ex_item ex_esc
    local old_ifs2="${IFS}"
    IFS=','
    for ex_item in ${excl_paths}; do
      [ -z "${ex_item}" ] && continue
      ex_esc="${ex_item//./\\.}"
      if [ "${ex_item}" == "/" ]; then
        ex_parts+=("/(?=[ ?\"])")
      elif [[ "${ex_item}" == */ ]]; then
        ex_parts+=("${ex_esc}")
      else
        ex_parts+=("${ex_esc}(?=[/? \"])")
      fi
    done
    IFS="${old_ifs2}"
    if [ ${#ex_parts[@]} -gt 0 ]; then
      local ex_joined
      ex_joined=$(IFS='|'; echo "${ex_parts[*]}")
      ignore_parts+=("^[^\"]*\"[A-Z]+ (?:${ex_joined})[^\"]*\"")
    fi
  fi
  [ -n "${ref_ignore_rx}" ] && ignore_parts+=("${ref_ignore_rx}")

  local ignore_rx="ignoreregex ="
  if [ ${#ignore_parts[@]} -gt 0 ]; then
    local joined_ig
    joined_ig=$(IFS='|'; echo "${ignore_parts[*]}")
    ignore_rx="ignoreregex = ${joined_ig}"
  fi

  local mode="disabled"
  local enabled_flag="false"
  if [ "${RULE_ENABLED}" == "1" ]; then
    mode="enabled"
    enabled_flag="true"
    Ensure_fail2ban_installed || {
      echo "${CFAILURE}Error: fail2ban is not available on this server.${CEND}" >&2
      return 1
    }
  else
    Fail2ban_server_installed || return 0
  fi

  local resolved_ban_mode banaction action_val
  local saved_ban_mode="${QILNMP_SECURITY_BAN_MODE}"
  QILNMP_SECURITY_BAN_MODE="${RULE_BAN_MODE:-auto}"
  resolved_ban_mode=$(QILNMP_security_resolve_ban_mode)
  banaction=$(QILNMP_security_resolve_banaction "${mode}" "${resolved_ban_mode}")
  local rc=$?
  QILNMP_SECURITY_BAN_MODE="${saved_ban_mode}"
  [ "${rc}" -eq 0 ] || return 1

  case "${resolved_ban_mode}" in
    nginx)
      QILNMP_security_render_fail2ban_action || return 1
      action_val="qilnmp-nginx-ban"
      ;;
    both)
      QILNMP_security_render_fail2ban_action || return 1
      action_val="%(action_)s\n         qilnmp-nginx-ban"
      ;;
    firewall|*)
      action_val="%(action_)s"
      ;;
  esac

  local bak_filter bak_jail
  bak_filter=$(mktemp /tmp/qilnmp-crule-f.XXXXXX)
  bak_jail=$(mktemp /tmp/qilnmp-crule-j.XXXXXX)
  [ -f "${filter_file}" ] && cp -a "${filter_file}" "${bak_filter}"
  [ -f "${jail_file}" ] && cp -a "${jail_file}" "${bak_jail}"

  mkdir -p "$(dirname "${filter_file}")" "$(dirname "${jail_file}")"

  cat > "${filter_file}" << EOF
# Managed by QILNMP custom_rules_security.sh (${RULE_ID})
[Definition]
failregex = ${failregex_line}
${ignore_rx}
EOF

  local action_line="${action_val//\\n/$'\n'}"
  cat > "${jail_file}" << EOF
# Managed by QILNMP custom_rules_security.sh (${RULE_ID})
[${jail_name}]
enabled = ${enabled_flag}
filter = ${jail_name}
port = http,https
logpath = ${RULE_LOGPATH}
backend = auto
findtime = ${RULE_FINDTIME}
maxretry = ${RULE_MAXRETRY}
bantime = ${RULE_BANTIME}
ignoreip = ${QILNMP_SECURITY_IGNOREIP:-127.0.0.1/8}
banaction = ${banaction}
action = ${action_line}
EOF

  if Test_fail2ban_config; then
    Restart_fail2ban_service >/dev/null 2>&1 || {
      echo "${CFAILURE}Error: failed to reload fail2ban for rule ${rule_id}.${CEND}" >&2
      [ -s "${bak_filter}" ] && cp -a "${bak_filter}" "${filter_file}" || rm -f "${filter_file}"
      [ -s "${bak_jail}" ] && cp -a "${bak_jail}" "${jail_file}" || rm -f "${jail_file}"
      Restart_fail2ban_service >/dev/null 2>&1 || true
      rm -f "${bak_filter}" "${bak_jail}"
      return 1
    }
    rm -f "${bak_filter}" "${bak_jail}"
    return 0
  else
    echo "${CFAILURE}Error: fail2ban config test failed for rule ${rule_id}, rolled back.${CEND}" >&2
    [ -s "${bak_filter}" ] && cp -a "${bak_filter}" "${filter_file}" || rm -f "${filter_file}"
    [ -s "${bak_jail}" ] && cp -a "${bak_jail}" "${jail_file}" || rm -f "${jail_file}"
    rm -f "${bak_filter}" "${bak_jail}"
    return 1
  fi
}

QILNMP_custom_rule_save() {
  local rule_id="$1"
  local rule_name="$2"
  local enabled="$3"
  local logpath="$4"
  local paths="$5"
  local method="${6:-ALL}"
  local status_codes="${7:-ANY}"
  local findtime="${8:-60}"
  local maxretry="${9:-5}"
  local bantime="${10:-3600}"
  local ignore_bots="${11:-1}"
  local ban_mode="${12:-auto}"
  local referer_mode="${13:-any}"
  local referer_patterns="${14:-}"
  local ua_patterns="${15:-}"
  local exclude_paths="${16:-}"

  QILNMP_custom_rule_is_valid_id "${rule_id}" || {
    echo "${CFAILURE}Error: invalid rule ID '${rule_id}' (2-31 lowercase letters/digits/-/_).${CEND}" >&2
    return 1
  }
  rule_name=$(QILNMP_custom_rule_validate_name "${rule_name}") || return 1
  [ "${enabled}" == "0" ] || enabled="1"
  logpath=$(QILNMP_security_validate_logpath "${logpath}") || return 1
  paths=$(QILNMP_custom_rule_validate_paths "${paths}") || return 1
  method=$(QILNMP_custom_rule_validate_method "${method}") || return 1
  status_codes=$(QILNMP_custom_rule_validate_status "${status_codes}") || return 1
  QILNMP_security_is_valid_int_range "${findtime}" 5 86400 || { echo "${CFAILURE}Error: invalid findtime.${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_int_range "${maxretry}" 1 10000 || { echo "${CFAILURE}Error: invalid maxretry.${CEND}" >&2; return 1; }
  QILNMP_security_is_valid_bantime "${bantime}" || { echo "${CFAILURE}Error: invalid bantime.${CEND}" >&2; return 1; }
  [ "${ignore_bots}" == "0" ] || ignore_bots="1"
  case "${ban_mode}" in
    auto|firewall|nginx|both) ;;
    *) ban_mode="auto" ;;
  esac
  referer_mode=$(QILNMP_custom_rule_validate_referer_mode "${referer_mode}") || return 1
  referer_patterns=$(QILNMP_custom_rule_validate_patterns "${referer_patterns}" "referer") || return 1
  ua_patterns=$(QILNMP_custom_rule_validate_patterns "${ua_patterns}" "ua") || return 1
  exclude_paths=$(QILNMP_custom_rule_validate_exclude_paths "${exclude_paths}") || return 1
  if [ "${referer_mode}" == "match" ] || [ "${referer_mode}" == "exclude" ]; then
    [ -n "${referer_patterns}" ] || {
      echo "${CFAILURE}Error: referer patterns required when referer mode is ${referer_mode}.${CEND}" >&2
      return 1
    }
  fi

  mkdir -p "${QILNMP_CUSTOM_RULES_DIR}"
  local rule_conf bak_conf
  rule_conf=$(QILNMP_custom_rule_conf_file "${rule_id}")
  bak_conf=$(mktemp /tmp/qilnmp-crule-conf.XXXXXX)
  [ -f "${rule_conf}" ] && cp -a "${rule_conf}" "${bak_conf}"

  cat > "${rule_conf}" << EOF
RULE_ID='${rule_id}'
RULE_NAME='${rule_name}'
RULE_ENABLED='${enabled}'
RULE_LOGPATH='${logpath}'
RULE_PATHS='${paths}'
RULE_METHOD='${method}'
RULE_STATUS='${status_codes}'
RULE_FINDTIME='${findtime}'
RULE_MAXRETRY='${maxretry}'
RULE_BANTIME='${bantime}'
RULE_IGNORE_BOTS='${ignore_bots}'
RULE_BAN_MODE='${ban_mode}'
RULE_REFERER_MODE='${referer_mode}'
RULE_REFERER_PATTERNS='${referer_patterns}'
RULE_UA_PATTERNS='${ua_patterns}'
RULE_EXCLUDE_PATHS='${exclude_paths}'
EOF
  chmod 600 "${rule_conf}" 2>/dev/null || true

  if QILNMP_custom_rule_render_fail2ban "${rule_id}"; then
    rm -f "${bak_conf}"
    QILNMP_security_audit "保存自定义监控规则 [${rule_id}] (${rule_name}: paths=${paths}, method=${method}, status=${status_codes}, ${findtime}s/${maxretry}次)"
    echo "${CSUCCESS}Custom rule '${rule_id}' saved successfully.${CEND}"
  else
    [ -s "${bak_conf}" ] && cp -a "${bak_conf}" "${rule_conf}" || rm -f "${rule_conf}"
    rm -f "${bak_conf}"
    return 1
  fi
}

QILNMP_custom_rule_toggle() {
  local rule_id="$1"
  local target_enabled="$2"
  QILNMP_custom_rule_is_valid_id "${rule_id}" || { echo "${CFAILURE}Error: invalid rule ID.${CEND}" >&2; return 1; }

  local rule_conf
  rule_conf=$(QILNMP_custom_rule_conf_file "${rule_id}")
  [ -f "${rule_conf}" ] || { echo "${CFAILURE}Error: rule '${rule_id}' not found.${CEND}" >&2; return 1; }

  [ "${target_enabled}" == "1" ] && target_enabled="1" || target_enabled="0"
  sed -i "s/^RULE_ENABLED=.*/RULE_ENABLED='${target_enabled}'/" "${rule_conf}"
  QILNMP_custom_rule_render_fail2ban "${rule_id}" || return 1

  local action_word="启用"
  [ "${target_enabled}" == "0" ] && action_word="暂停"
  QILNMP_security_audit "${action_word}自定义监控规则 [${rule_id}]"
  echo "${CSUCCESS}Custom rule '${rule_id}' ${action_word}成功。${CEND}"
}

QILNMP_custom_rule_delete() {
  local rule_id="$1"
  QILNMP_custom_rule_is_valid_id "${rule_id}" || { echo "${CFAILURE}Error: invalid rule ID.${CEND}" >&2; return 1; }

  local rule_conf filter_file jail_file
  rule_conf=$(QILNMP_custom_rule_conf_file "${rule_id}")
  filter_file=$(QILNMP_custom_rule_filter_file "${rule_id}")
  jail_file=$(QILNMP_custom_rule_jail_file "${rule_id}")

  rm -f "${rule_conf}" "${filter_file}" "${jail_file}"
  if Fail2ban_server_installed && Test_fail2ban_config; then
    Restart_fail2ban_service >/dev/null 2>&1 || true
  fi
  QILNMP_security_audit "删除自定义监控规则 [${rule_id}]"
  echo "${CSUCCESS}Custom rule '${rule_id}' deleted successfully.${CEND}"
}

QILNMP_custom_rules_refresh_all() {
  [ -d "${QILNMP_CUSTOM_RULES_DIR}" ] || return 0
  local rf rid
  for rf in "${QILNMP_CUSTOM_RULES_DIR}"/*.conf; do
    [ -f "${rf}" ] || continue
    rid=$(basename "${rf}" .conf)
    QILNMP_custom_rule_is_valid_id "${rid}" && QILNMP_custom_rule_render_fail2ban "${rid}" >/dev/null 2>&1 || true
  done
}

QILNMP_custom_rules_list_lines() {
  [ -d "${QILNMP_CUSTOM_RULES_DIR}" ] || return 0
  local rf
  for rf in "${QILNMP_CUSTOM_RULES_DIR}"/*.conf; do
    [ -f "${rf}" ] || continue
    local RULE_ID="" RULE_NAME="" RULE_ENABLED="1" RULE_LOGPATH="" RULE_PATHS=""
    local RULE_METHOD="ALL" RULE_STATUS="ANY" RULE_FINDTIME="60" RULE_MAXRETRY="5"
    local RULE_BANTIME="3600" RULE_IGNORE_BOTS="1" RULE_BAN_MODE="auto"
    local RULE_REFERER_MODE="any" RULE_REFERER_PATTERNS="" RULE_UA_PATTERNS="" RULE_EXCLUDE_PATHS=""
    . "${rf}"
    [ -n "${RULE_ID}" ] || continue
    local jail_name ban_cnt=0
    jail_name=$(QILNMP_custom_rule_jail_name "${RULE_ID}")
    if [ "${RULE_ENABLED}" == "1" ]; then
      ban_cnt=$(QILNMP_security_fail2ban_banned_ips "${jail_name}" | wc -l | tr -d ' ')
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "${RULE_ID}" "${RULE_NAME}" "${RULE_ENABLED}" "${RULE_LOGPATH}" "${RULE_PATHS}" \
      "${RULE_METHOD}" "${RULE_STATUS}" "${RULE_FINDTIME}" "${RULE_MAXRETRY}" "${RULE_BANTIME}" \
      "${RULE_IGNORE_BOTS}" "${RULE_BAN_MODE}" "${ban_cnt}" \
      "${RULE_REFERER_MODE:-any}" "${RULE_REFERER_PATTERNS}" "${RULE_UA_PATTERNS}" "${RULE_EXCLUDE_PATHS}"
  done
}

QILNMP_custom_rules_list_text() {
  local lines
  lines=$(QILNMP_custom_rules_list_lines)
  if [ -z "${lines}" ]; then
    echo "暂无自定义路径监控规则。"
    return 0
  fi
  printf "%-18s %-8s %-8s %-14s %-28s %s\n" "规则ID" "状态" "方法" "状态码" "监控路径" "封禁IP数"
  echo "--------------------------------------------------------------------------------"
  while IFS=$'\t' read -r rid rname ren rlog rpaths rmethod rstatus rfind rmax rban ribots rbmode bcnt _rest; do
    local st_txt="已暂停"
    [ "${ren}" == "1" ] && st_txt="运行中"
    printf "%-18s %-8s %-8s %-14s %-28s %s\n" "${rid}" "${st_txt}" "${rmethod}" "${rstatus}" "${rpaths}" "${bcnt}"
  done <<< "${lines}"
}
