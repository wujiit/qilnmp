#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 网站防篡改与安全加固模块 (Website Anti-Tamper & Security Hardening)
#          包含：上传目录木马隔离、核心关键文件只读锁定、临时维护模式自动回锁

# 基础目录配置
QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}
QILNMP_TAMPER_BACKUP_DIR="${QILNMP_SECURITY_ROOT}/tamper_backups"
QILNMP_SECURITY_LOG="${QILNMP_SECURITY_LOG:-/var/log/qilnmp_security.log}"

# ==============================================================================
# 工具函数：记录安全审计操作日志
# ==============================================================================
QILNMP_security_log_event() {
  local msg="$1"
  touch "${QILNMP_SECURITY_LOG}" 2>/dev/null
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ${msg}" >> "${QILNMP_SECURITY_LOG}" 2>/dev/null
}

# ==============================================================================
# 工具函数：获取所有已配置的 Nginx 虚拟主机域名列表
# ==============================================================================
QILNMP_tamper_get_domains() {
  local vhost_dir="${web_install_dir}/conf/vhost"
  if [ -d "${vhost_dir}" ]; then
    ls "${vhost_dir}" 2>/dev/null | grep -E '\.conf$' | sed 's/\.conf$//' | grep -v '^0\.'
  fi
}

# ==============================================================================
# 工具函数：获取防篡改快速概览统计 (用于主菜单看板展示)
# ==============================================================================
QILNMP_tamper_summary() {
  local domains=()
  mapfile -t domains < <(QILNMP_tamper_get_domains)
  local total=${#domains[@]}
  if [ "${total}" -eq 0 ]; then
    echo "未创建任何网站"
    return 0
  fi
  local protected_cnt=0
  for d in "${domains[@]}"; do
    local vhost_conf="${web_install_dir}/conf/vhost/${d}.conf"
    if [ -f "${vhost_conf}" ] && grep -q 'QILNMP_TAMPER_BEGIN' "${vhost_conf}"; then
      protected_cnt=$((protected_cnt + 1))
    fi
  done
  if [ "${protected_cnt}" -eq 0 ]; then
    echo "${total} 个网站 (均未开启)"
  elif [ "${protected_cnt}" -eq "${total}" ]; then
    echo "全部已保护 (${protected_cnt}/${total})"
  else
    echo "${protected_cnt} / ${total} 个网站保护中"
  fi
}

# ==============================================================================
# 工具函数：获取指定域名的网站根目录 (WebRoot)
# ==============================================================================
QILNMP_tamper_get_webroot() {
  local domain="$1"
  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  local fallback_dir="${wwwroot_dir}/${domain}"
  local webroot=""

  if [ -f "${vhost_conf}" ] && command -v python3 >/dev/null 2>&1; then
    webroot=$(python3 - "${vhost_conf}" "${web_install_dir}/conf" "${fallback_dir}" << 'PYEOF'
import glob, os, re, sys

vhost_conf, conf_root, fallback_dir = sys.argv[1:4]
variables = {}
server_roots = []
loc_roots = []
any_roots = []
has_proxy = False

def strip_quotes(s):
    s = s.strip()
    if len(s) >= 2 and ((s[0] == '"' and s[-1] == '"') or (s[0] == "'" and s[-1] == "'")):
        return s[1:-1]
    return s

def expand_vars(val):
    def repl(m):
        name = m.group(1) or m.group(2)
        return variables.get(name, m.group(0))
    return re.sub(r'\$\{([A-Za-z0-9_]+)\}|\$([A-Za-z0-9_]+)', repl, val)

def parse_file(path, depth=0, visited=None):
    global has_proxy
    if visited is None:
        visited = set()
    real = os.path.realpath(path)
    if depth > 2 or real in visited or not os.path.isfile(real):
        return
    visited.add(real)
    try:
        with open(real, 'r', encoding='utf-8', errors='replace') as fp:
            raw = fp.read()
    except OSError:
        return

    brace_depth = 0
    in_well_known = False
    well_known_depth = -1

    for raw_line in raw.splitlines():
        line = re.sub(r'#.*$', '', raw_line.replace('\r', '')).strip()
        if not line:
            continue

        # Tokenize statements by ';' while tracking braces
        stmts = [p.strip() for p in re.split(r'(?<=[;{}])', line) if p.strip()]
        for st in stmts:
            if 'location' in st and ('well-known' in st or 'acme-challenge' in st) and '{' in st:
                in_well_known = True
                well_known_depth = brace_depth + 1

            opens = st.count('{')
            closes = st.count('}')

            m_set = re.match(r'^set\s+\$([A-Za-z0-9_]+)\s+([^;{}]+?)\s*;?$', st)
            if m_set:
                variables[m_set.group(1)] = strip_quotes(expand_vars(m_set.group(2)))

            if re.match(r'^proxy_pass\s+', st):
                has_proxy = True

            m_inc = re.match(r'^include\s+([^;{}]+?)\s*;?$', st)
            if m_inc:
                inc_pat = strip_quotes(m_inc.group(1))
                if not inc_pat.startswith('/'):
                    inc_pat = os.path.join(conf_root, inc_pat)
                for sub in sorted(glob.glob(inc_pat)):
                    parse_file(sub, depth + 1, visited)

            m_root = re.match(r'^root\s+([^;{}]+?)\s*;?$', st)
            if m_root:
                cand = strip_quotes(expand_vars(m_root.group(1))).rstrip('/') or '/'
                if '$' not in cand and not in_well_known:
                    any_roots.append(cand)
                    eff_depth = brace_depth + (1 if opens > closes and brace_depth == 0 else 0)
                    if eff_depth <= 1:
                        server_roots.append(cand)
                    else:
                        loc_roots.append(cand)

            brace_depth = max(0, brace_depth + opens - closes)
            if in_well_known and brace_depth < well_known_depth:
                in_well_known = False
                well_known_depth = -1

parse_file(vhost_conf)

for pool in (server_roots, loc_roots, any_roots):
    for p in pool:
        if os.path.isdir(p):
            print(p)
            sys.exit(0)

if server_roots:
    print(server_roots[0])
elif any_roots:
    print(any_roots[0])
elif os.path.isdir(fallback_dir):
    print(fallback_dir)
elif has_proxy:
    print('')
else:
    print(fallback_dir)
PYEOF
    )
  elif [ -f "${vhost_conf}" ]; then
    webroot=$(tr -d '\r' < "${vhost_conf}" | awk '
      {
        sub(/#.*$/, "")
        if ($0 ~ /(^|[[:space:];])root[[:space:]]+/) {
          sub(/^.*root[[:space:]]+/, "")
          sub(/[;[:space:]].*$/, "")
          gsub(/^["'\'']|["'\'']$/, "")
          if ($0 != "" && $0 !~ /\$/) { print $0; exit }
        }
      }
    ')
    if [ -z "${webroot}" ] || [ ! -d "${webroot}" ]; then
      if [ -d "${fallback_dir}" ]; then
        webroot="${fallback_dir}"
      elif grep -qE '^[[:space:]]*proxy_pass[[:space:]]+' "${vhost_conf}"; then
        webroot=""
      else
        webroot="${fallback_dir}"
      fi
    fi
  else
    webroot="${fallback_dir}"
  fi

  echo "${webroot}"
}

# ==============================================================================
# 工具函数：获取指定网站的核心保护文件清单
# ==============================================================================
QILNMP_tamper_get_core_files() {
  local webroot="$1"
  local file_list=()

  [ -n "${webroot}" ] && [ -d "${webroot}" ] || return 0

  # 1. 通用核心文件与入口
  [ -f "${webroot}/index.php" ] && file_list+=("${webroot}/index.php")
  [ ! -f "${webroot}/index.php" ] && [ -f "${webroot}/index.html" ] && file_list+=("${webroot}/index.html")
  [ -f "${webroot}/.user.ini" ] && file_list+=("${webroot}/.user.ini")
  [ -f "${webroot}/.htaccess" ] && file_list+=("${webroot}/.htaccess")

  # 2. WordPress 专有核心文件
  [ -f "${webroot}/wp-config.php" ] && file_list+=("${webroot}/wp-config.php")
  [ -f "${webroot}/wp-blog-header.php" ] && file_list+=("${webroot}/wp-blog-header.php")
  [ -f "${webroot}/wp-load.php" ] && file_list+=("${webroot}/wp-load.php")
  [ -f "${webroot}/wp-settings.php" ] && file_list+=("${webroot}/wp-settings.php")

  # 3. Typecho 专有核心文件
  [ -f "${webroot}/config.inc.php" ] && file_list+=("${webroot}/config.inc.php")

  # 4. ThinkPHP / Laravel 专有核心文件
  [ -f "${webroot}/.env" ] && file_list+=("${webroot}/.env")
  [ -f "${webroot}/public/index.php" ] && file_list+=("${webroot}/public/index.php")
  if [ "$(basename "${webroot}")" == "public" ]; then
    local parent_dir
    parent_dir=$(dirname "${webroot}")
    [ -f "${parent_dir}/.env" ] && file_list+=("${parent_dir}/.env")
  fi

  # 5. Discuz 专有核心文件
  [ -f "${webroot}/config/config_global.php" ] && file_list+=("${webroot}/config/config_global.php")

  echo "${file_list[@]}"
}

QILNMP_tamper_any_core_locked() {
  local webroot="$1"
  local core_files cfile
  core_files=$(QILNMP_tamper_get_core_files "${webroot}")
  for cfile in ${core_files}; do
    if [ -f "${cfile}" ] && lsattr "${cfile}" 2>/dev/null | awk '{print $1}' | grep -q 'i'; then
      return 0
    fi
  done
  return 1
}

QILNMP_tamper_default_protect_dirs() {
  echo "wp-content/uploads,uploads,upload,attachment,attachments,static,data/attachment,runtime"
}

QILNMP_tamper_validate_protect_dirs() {
  local raw="$1"
  local normalized token cleaned
  local tokens=()
  local list=()

  normalized=$(printf '%s' "${raw}" | tr ',;\r\n\t' '     ')
  IFS=' ' read -r -a tokens <<< "${normalized}"
  for token in "${tokens[@]}"; do
    [ -z "${token}" ] && continue
    cleaned="${token#/}"
    cleaned="${cleaned%/}"
    [ -z "${cleaned}" ] && continue
    if [[ "${cleaned}" == *".."* ]] || [[ ! "${cleaned}" =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]]; then
      echo "${CFAILURE}【错误】非法的防篡改隔离目录: ${token}${CEND}" >&2
      return 1
    fi
    list+=("${cleaned}")
  done

  if [ ${#list[@]} -eq 0 ]; then
    echo "${CFAILURE}【错误】至少需要保留一个防篡改隔离目录。${CEND}" >&2
    return 1
  fi
  printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | paste -sd ',' -
}

QILNMP_tamper_build_dir_pattern() {
  local raw_dirs="${QILNMP_TAMPER_PROTECT_DIRS:-$(QILNMP_tamper_default_protect_dirs)}"
  local validated item escaped
  local parts=()

  validated=$(QILNMP_tamper_validate_protect_dirs "${raw_dirs}" 2>/dev/null || QILNMP_tamper_default_protect_dirs)
  local old_ifs="${IFS}"
  IFS=','
  for item in ${validated}; do
    [ -z "${item}" ] && continue
    escaped="${item//./\\.}"
    parts+=("${escaped}")
  done
  IFS="${old_ifs}"

  (IFS='|'; echo "${parts[*]}")
}

QILNMP_tamper_timer_unit_name() {
  local domain="$1"
  local safe_dom
  safe_dom=$(printf '%s' "${domain}" | tr -c 'A-Za-z0-9_.-' '_')
  echo "qilnmp-tamper-timer-${safe_dom}"
}

QILNMP_tamper_cancel_timer() {
  local domain="$1"
  local pid_file="${QILNMP_SECURITY_ROOT}/maintenance_${domain}.pid"
  local info_file="${QILNMP_SECURITY_ROOT}/maintenance_${domain}.info"
  local unit_name
  unit_name=$(QILNMP_tamper_timer_unit_name "${domain}")

  if [ "${QILNMP_TAMPER_FROM_TIMER:-0}" != "1" ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl stop "${unit_name}.service" >/dev/null 2>&1 || true
    systemctl reset-failed "${unit_name}.service" >/dev/null 2>&1 || true
  fi
  if [ -f "${pid_file}" ]; then
    local tpid
    tpid=$(cat "${pid_file}" 2>/dev/null)
    if [[ "${tpid}" =~ ^[0-9]+$ ]] && [ "${tpid}" != "$$" ] && [ "${tpid}" != "${PPID:-0}" ] && [ "${QILNMP_TAMPER_FROM_TIMER:-0}" != "1" ]; then
      kill -9 "${tpid}" >/dev/null 2>&1 || true
    fi
  fi
  rm -f "${pid_file}" "${info_file}"
}

QILNMP_tamper_apply_vhost_rule() {
  local vhost_conf="$1"
  local dir_pattern
  dir_pattern=$(QILNMP_tamper_build_dir_pattern)

  local bak_conf tmp_conf
  bak_conf=$(mktemp /tmp/qilnmp-vhost-bak.XXXXXX)
  tmp_conf=$(mktemp /tmp/qilnmp-vhost.XXXXXX)
  cp -a "${vhost_conf}" "${bak_conf}"

  # 先清理旧块（需同时存在 BEGIN 和 END 才按范围删除），确保规则可幂等更新
  if grep -q '# QILNMP_TAMPER_BEGIN' "${vhost_conf}" && grep -q '# QILNMP_TAMPER_END' "${vhost_conf}"; then
    sed '/# QILNMP_TAMPER_BEGIN/,/# QILNMP_TAMPER_END/d' "${vhost_conf}" > "${tmp_conf}"
  else
    cp -a "${vhost_conf}" "${tmp_conf}"
  fi

  local out_conf
  out_conf=$(mktemp /tmp/qilnmp-vhost-out.XXXXXX)

  if command -v python3 >/dev/null 2>&1; then
    python3 - "${tmp_conf}" "${out_conf}" "${dir_pattern}" << 'PYEOF'
import re, sys

src_path, dst_path, dir_pattern = sys.argv[1:4]
raw = open(src_path, "r", encoding="utf-8", errors="replace").read()

def build_tamper_lines(indent):
    return [
        f"{indent}# QILNMP_TAMPER_BEGIN\n",
        f"{indent}# [QILNMP 防篡改] 严禁在静态及上传目录执行任何脚本（木马隔离规则）\n",
        f"{indent}# 说明：正常上传和浏览图片/附件 100% 正常，但任何脚本尝试在此目录执行都会被 403 阻断\n",
        f"{indent}location ~* ^/({dir_pattern})/.*\\.(php|php5|phps|phtml|sh|py|pl)$ {{\n",
        f"{indent}  deny all;\n",
        f"{indent}  return 403;\n",
        f"{indent}}}\n",
        f"{indent}# QILNMP_TAMPER_END\n",
    ]

def inject_server_tamper(block_lines, force_all=False):
    # Skip pure HTTP->HTTPS redirect blocks unless force_all=True
    body_text = "\n".join(re.sub(r'#.*$', '', ln) for ln in block_lines)
    has_root = bool(re.search(r'(?:^|[;{])\s*root\s+[^;]+;', body_text, re.M))
    has_handler = bool(re.search(r'(?:^|[;{])\s*(?:location|proxy_pass)\b', body_text, re.M))
    if not force_all and not has_root and not has_handler:
        return block_lines, False

    first = block_lines[0]
    srv_indent = re.match(r'^(\s*)', first).group(1)
    inner_indent = srv_indent + "  "

    if len(block_lines) == 1:
        m = re.match(r'^(.*?\bserver\s*\{)([ \t]*)(.*)$', first, re.S)
        if m:
            return [
                f"{m.group(1)}\n",
                *build_tamper_lines(inner_indent),
                f"{inner_indent}{m.group(3).rstrip(chr(13) + chr(10)).lstrip()}\n",
            ], True

    # Prefer placing right after top-level `root ...;` if it appears BEFORE any `location` block,
    # otherwise right after `server {` so regex order precedes `location ~ [^/]\.php`
    depth = 0
    for idx, ln in enumerate(block_lines):
        st = re.sub(r'#.*$', '', ln).strip()
        if idx == 0:
            depth += st.count('{') - st.count('}')
            continue
        if depth == 1:
            if re.match(r'^location\b', st):
                break
            if re.match(r'^root\s+[^;]+;', st):
                ln_indent = re.match(r'^(\s*)', ln).group(1)
                return [*block_lines[:idx + 1], *build_tamper_lines(ln_indent), *block_lines[idx + 1:]], True
        depth += st.count('{') - st.count('}')

    return [first, *build_tamper_lines(inner_indent), *block_lines[1:]], True

def process(text, force_all=False):
    out = []
    brace_depth = 0
    in_server = False
    server_depth = -1
    server_buf = []
    injected = 0
    for line in text.splitlines(keepends=True):
        stripped = re.sub(r'#.*$', '', line).strip()
        if not in_server and re.search(r'(?:^|\s)server\s*\{', stripped):
            opens = stripped.count('{')
            closes = stripped.count('}')
            next_depth = brace_depth + opens - closes
            if next_depth <= brace_depth:
                res_lines, did = inject_server_tamper([line], force_all=force_all)
                out.extend(res_lines)
                if did:
                    injected += 1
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
                res_lines, did = inject_server_tamper(server_buf, force_all=force_all)
                out.extend(res_lines)
                if did:
                    injected += 1
                server_buf = []
                in_server = False
                server_depth = -1
        else:
            out.append(line)
        brace_depth = next_depth
    if server_buf:
        out.extend(server_buf)
    return "".join(out), injected

result, cnt = process(raw, force_all=False)
if cnt == 0:
    result, cnt = process(raw, force_all=True)
open(dst_path, "w", encoding="utf-8", newline="\n").write(result)
PYEOF
  else
    awk -v pat="${dir_pattern}" '
      /^[[:space:]]*root[[:space:]]+.*;/ {
        print $0
        print "  # QILNMP_TAMPER_BEGIN"
        print "  # [QILNMP 防篡改] 严禁在静态及上传目录执行任何脚本（木马隔离规则）"
        print "  # 说明：正常上传和浏览图片/附件 100% 正常，但任何脚本尝试在此目录执行都会被 403 阻断"
        print "  location ~* ^/(" pat ")/.*\\.(php|php5|phps|phtml|sh|py|pl)$ {"
        print "    deny all;"
        print "    return 403;"
        print "  }"
        print "  # QILNMP_TAMPER_END"
        next
      }
      { print }
    ' "${tmp_conf}" > "${out_conf}"

    if ! grep -q 'QILNMP_TAMPER_BEGIN' "${out_conf}"; then
      awk -v pat="${dir_pattern}" '
        /^[[:space:]]*server[[:space:]]*{/ {
          print $0
          print "  # QILNMP_TAMPER_BEGIN"
          print "  # [QILNMP 防篡改] 严禁在静态及上传目录执行任何脚本（木马隔离规则）"
          print "  # 说明：正常上传和浏览图片/附件 100% 正常，但任何脚本尝试在此目录执行都会被 403 阻断"
          print "  location ~* ^/(" pat ")/.*\\.(php|php5|phps|phtml|sh|py|pl)$ {"
          print "    deny all;"
          print "    return 403;"
          print "  }"
          print "  # QILNMP_TAMPER_END"
          next
        }
        { print }
      ' "${tmp_conf}" > "${out_conf}"
    fi
  fi

  cat "${out_conf}" > "${vhost_conf}"
  rm -f "${tmp_conf}" "${out_conf}"

  if "${web_install_dir}/sbin/nginx" -t >/dev/null 2>&1; then
    rm -f "${bak_conf}"
    return 0
  else
    cp -a "${bak_conf}" "${vhost_conf}"
    rm -f "${bak_conf}"
    return 1
  fi
}

QILNMP_tamper_set_protect_dirs() {
  local raw="$1"
  local validated
  validated=$(QILNMP_tamper_validate_protect_dirs "${raw}") || return 1

  QILNMP_TAMPER_PROTECT_DIRS="${validated}"
  if type QILNMP_security_save_settings >/dev/null 2>&1; then
    QILNMP_security_save_settings
  fi

  local domains=() d vhost_conf reloaded=0
  mapfile -t domains < <(QILNMP_tamper_get_domains)
  for d in "${domains[@]}"; do
    vhost_conf="${web_install_dir}/conf/vhost/${d}.conf"
    if [ -f "${vhost_conf}" ] && grep -q 'QILNMP_TAMPER_BEGIN' "${vhost_conf}"; then
      if QILNMP_tamper_apply_vhost_rule "${vhost_conf}"; then
        reloaded=1
      else
        echo "${CFAILURE}【错误】更新站点 [${d}] 防篡改目录规则失败（Nginx 校验未通过），已自动回滚。${CEND}" >&2
        return 1
      fi
    fi
  done

  if [ "${reloaded}" -eq 1 ]; then
    "${web_install_dir}/sbin/nginx" -s reload >/dev/null 2>&1
  fi
  QILNMP_security_log_event "更新防篡改隔离目录列表: ${validated}"
  echo "${CSUCCESS}防篡改隔离目录已更新: ${validated}${CEND}"
}

# ==============================================================================
# 功能 1：为指定网站开启防篡改保护 (Lock / Enable)
# ==============================================================================
QILNMP_tamper_enable() {
  local domain="$1"
  [ -z "${domain}" ] && { echo "${CFAILURE}【错误】未指定目标域名！${CEND}"; return 1; }

  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  [ ! -f "${vhost_conf}" ] && {
    echo "${CFAILURE}【错误】未找到网站配置文件: ${vhost_conf}${CEND}"
    return 1
  }

  local webroot
  webroot=$(QILNMP_tamper_get_webroot "${domain}")
  local is_proxy=0
  if [ -z "${webroot}" ] && grep -qE '^[[:space:]]*proxy_pass[[:space:]]+' "${vhost_conf}"; then
    is_proxy=1
  elif [ -z "${webroot}" ] || [ ! -d "${webroot}" ]; then
    echo "${CFAILURE}【错误】网站根目录不存在: ${webroot:-未解析到}${CEND}"
    return 1
  fi

  echo "${CMSG}>>> 正在为站点 [${domain}] 开启防篡改与安全加固...${CEND}"

  # 1. 备份当前 Nginx 虚拟主机配置
  mkdir -p "${QILNMP_TAMPER_BACKUP_DIR}/${domain}"
  cp -a "${vhost_conf}" "${QILNMP_TAMPER_BACKUP_DIR}/${domain}/vhost_$(date +%Y%m%d_%H%M%S).conf"

  # 2. 在 Nginx 配置中注入或更新静态与上传目录脚本执行阻断规则
  if QILNMP_tamper_apply_vhost_rule "${vhost_conf}"; then
    "${web_install_dir}/sbin/nginx" -s reload >/dev/null 2>&1
    echo "${CSUCCESS}  [✓] Nginx 上传与静态目录木马隔离规则已生效${CEND}"
  else
    echo "${CFAILURE}  [✗] Nginx 语法检查失败，已自动回滚配置${CEND}"
    return 1
  fi

  if [ "${is_proxy}" -eq 1 ]; then
    mkdir -p "${QILNMP_SECURITY_ROOT}"
    echo "ENABLED" > "${QILNMP_SECURITY_ROOT}/tamper_${domain}.state"
    QILNMP_security_log_event "站点 [${domain}] 开启防篡改 (反向代理站点：已启用 Nginx 上传/静态目录隔离)"
    echo "${CYELLOW}  • 此站点为反向代理（无本地目录），仅启用 Nginx 路径隔离规则，无需文件加锁。${CEND}"
    return 0
  fi

  # 3. 规范常用可写目录权限（确保用户上传图片/缓存正常写入）
  local writable_dirs=("wp-content/uploads" "uploads" "upload" "data/attachment" "runtime" "cache" "storage")
  for udir in "${writable_dirs[@]}"; do
    if [ -d "${webroot}/${udir}" ]; then
      chown -R ${run_user}:${run_group} "${webroot}/${udir}" 2>/dev/null
      find "${webroot}/${udir}" -type d -exec chmod 755 {} \; 2>/dev/null
    fi
  done

  # 4. 如果是 WordPress，自动禁用后台高危的在线主题/插件代码编辑器
  if [ -f "${webroot}/wp-config.php" ]; then
    chattr -i "${webroot}/wp-config.php" 2>/dev/null
    if ! grep -q "DISALLOW_FILE_EDIT" "${webroot}/wp-config.php"; then
      if grep -q "stop editing" "${webroot}/wp-config.php"; then
        sed -i "/stop editing/i define('DISALLOW_FILE_EDIT', true); // QILNMP 安全防护: 禁用后台直接修改代码" "${webroot}/wp-config.php"
      elif command -v python3 >/dev/null 2>&1; then
        python3 - "${webroot}/wp-config.php" << 'PYEOF'
import re, sys

fp = sys.argv[1]
raw = open(fp, "r", encoding="utf-8", errors="replace").read()
stmt = "define('DISALLOW_FILE_EDIT', true); // QILNMP 安全防护: 禁用后台直接修改代码\n"

# Prefer inserting right before wp-settings.php require if present
m_req = re.search(r"^[ \t]*(?:require|include)(?:_once)?\b[^\n]*wp-settings\.php[^\n]*$", raw, re.M)
if m_req:
    updated = raw[:m_req.start()] + stmt + raw[m_req.start():]
else:
    # Skip leading <?php, BOM, declare(...), namespace ..., and leading comments
    pos = 0
    m_php = re.match(r"^\ufeff?\s*<\?(?:php)?[ \t]*\r?\n?", raw)
    if m_php:
        pos = m_php.end()
    while pos < len(raw):
        ws = re.match(r"[ \t\r\n]+", raw[pos:])
        if ws:
            pos += ws.end()
            continue
        if raw.startswith("/*", pos):
            end_c = raw.find("*/", pos + 2)
            if end_c == -1:
                break
            pos = end_c + 2
            continue
        if raw.startswith("//", pos) or raw.startswith("#", pos):
            nl = raw.find("\n", pos)
            pos = len(raw) if nl == -1 else nl + 1
            continue
        m_decl = re.match(r"(?:declare|namespace)\b[^;]*;", raw[pos:], re.I)
        if m_decl:
            pos += m_decl.end()
            continue
        break
    prefix = raw[:pos]
    if prefix and not prefix.endswith("\n"):
        prefix += "\n"
    updated = prefix + stmt + raw[pos:]

if updated != raw:
    open(fp, "w", encoding="utf-8", newline="\n").write(updated)
PYEOF
      elif grep -q "wp-settings\.php" "${webroot}/wp-config.php"; then
        sed -i "/wp-settings\.php/i define('DISALLOW_FILE_EDIT', true); // QILNMP 安全防护: 禁用后台直接修改代码" "${webroot}/wp-config.php"
      fi
      echo "${CSUCCESS}  [✓] WordPress 后台在线代码修改漏洞已封堵 (已启用 DISALLOW_FILE_EDIT)${CEND}"
    fi
  fi

  # 5. 核心关键文件加锁 (chattr +i)
  local core_files
  core_files=$(QILNMP_tamper_get_core_files "${webroot}")
  local locked_count=0
  for cfile in ${core_files}; do
    if [ -f "${cfile}" ]; then
      chattr +i "${cfile}" 2>/dev/null
      locked_count=$((locked_count + 1))
    fi
  done
  echo "${CSUCCESS}  [✓] 已将 ${locked_count} 个关键核心文件打上底层只读锁 (防止被挂马与篡改)${CEND}"

  # 6. 清理可能存在的维护模式倒计时锁（定时器到期自调用时跳过自杀，留给定时器收尾记录日志）
  QILNMP_tamper_cancel_timer "${domain}"

  # 7. 记录状态
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  echo "ENABLED" > "${QILNMP_SECURITY_ROOT}/tamper_${domain}.state"
  if [ "${QILNMP_TAMPER_FROM_TIMER:-0}" == "1" ]; then
    QILNMP_security_log_event "站点 [${domain}] 临时维护模式到期，系统已自动重新上锁！(锁定 ${locked_count} 个核心文件)"
  else
    QILNMP_security_log_event "站点 [${domain}] 开启防篡改 (锁定 ${locked_count} 个核心文件 + Nginx 静态目录脚本隔离生效)"
  fi

  echo
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "${CSUCCESS} 站点 [${domain}] 防篡改保护已成功开启！${CEND}"
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "${CMSG}【安全收益】${CEND}"
  echo "  1. 静态及上传目录已被隔离，即便有后门文件被偷传，也绝无法在浏览器中运行。"
  echo "  2. 网站主入口与数据库配置文件被设为底层不可修改，黑客无法篡改首页或窃取凭据。"
  echo "${CYELLOW}【温馨提示】${CEND}"
  echo "  • 访客正常发帖、发表评论、上传图片/头像完全不受影响。"
  echo "  • 若管理员需在后台安装新插件或在线升级程序，请使用【临时维护模式】快速解锁。"
  echo
}

# ==============================================================================
# 功能 2：为指定网站关闭防篡改保护 (Unlock All / Disable)
# ==============================================================================
QILNMP_tamper_disable() {
  local domain="$1"
  [ -z "${domain}" ] && { echo "${CFAILURE}【错误】未指定目标域名！${CEND}"; return 1; }

  local vhost_conf="${web_install_dir}/conf/vhost/${domain}.conf"
  local webroot
  webroot=$(QILNMP_tamper_get_webroot "${domain}")

  echo "${CMSG}>>> 正在关闭站点 [${domain}] 的防篡改保护...${CEND}"

  # 1. 解除所有核心文件的只读锁
  local core_files
  core_files=$(QILNMP_tamper_get_core_files "${webroot}")
  for cfile in ${core_files}; do
    [ -f "${cfile}" ] && chattr -i "${cfile}" 2>/dev/null
  done
  echo "${CSUCCESS}  [✓] 关键文件只读锁定已解除${CEND}"

  # 2. 移除 Nginx 上传与静态目录隔离规则（先备份再校验，失败回滚）
  if [ -f "${vhost_conf}" ] && grep -q '# QILNMP_TAMPER_BEGIN' "${vhost_conf}" && grep -q '# QILNMP_TAMPER_END' "${vhost_conf}"; then
    local bak_conf
    bak_conf=$(mktemp /tmp/qilnmp-tamper-dis.XXXXXX)
    cp -a "${vhost_conf}" "${bak_conf}"
    sed -i '/# QILNMP_TAMPER_BEGIN/,/# QILNMP_TAMPER_END/d' "${vhost_conf}"
    if "${web_install_dir}/sbin/nginx" -t >/dev/null 2>&1; then
      "${web_install_dir}/sbin/nginx" -s reload >/dev/null 2>&1 || true
      rm -f "${bak_conf}"
      echo "${CSUCCESS}  [✓] Nginx 静态目录脚本限制规则已移除${CEND}"
    else
      cp -a "${bak_conf}" "${vhost_conf}"
      rm -f "${bak_conf}"
      echo "${CFAILURE}  [✗] 移除防篡改 Nginx 规则后校验失败，已自动回滚${CEND}" >&2
      return 1
    fi
  fi

  # 3. 清理维护模式与状态文件
  QILNMP_tamper_cancel_timer "${domain}"
  rm -f "${QILNMP_SECURITY_ROOT}/tamper_${domain}.state"
  QILNMP_security_log_event "站点 [${domain}] 关闭防篡改保护 (恢复默认可写权限)"

  echo "${CSUCCESS}站点 [${domain}] 防篡改防护已彻底关闭，文件已恢复系统默认读写权限。${CEND}"
}

# ==============================================================================
# 功能 3：开启临时维护模式（解锁指定分钟，到期自动重新上锁）
# ==============================================================================
QILNMP_tamper_unlock() {
  local domain="$1"
  local minutes="${2:-15}"

  [ -z "${domain}" ] && { echo "${CFAILURE}【错误】未指定目标域名！${CEND}"; return 1; }

  # 验证输入是否为正整数
  if ! [[ "${minutes}" =~ ^[0-9]+$ ]] || [ "${minutes}" -le 0 ]; then
    minutes=15
  fi

  local webroot
  webroot=$(QILNMP_tamper_get_webroot "${domain}")
  [ -n "${webroot}" ] && [ -d "${webroot}" ] || { echo "${CFAILURE}【错误】网站根目录不存在或为反代站点: ${webroot:-无本地目录}${CEND}"; return 1; }

  echo "${CMSG}>>> 正在为站点 [${domain}] 开启临时维护模式（时效: ${minutes} 分钟）...${CEND}"

  # 1. 解除关键核心文件的只读锁
  local core_files
  core_files=$(QILNMP_tamper_get_core_files "${webroot}")
  for cfile in ${core_files}; do
    [ -f "${cfile}" ] && chattr -i "${cfile}" 2>/dev/null
  done

  # 2. 清理可能遗留的旧后台任务
  local pid_file="${QILNMP_SECURITY_ROOT}/maintenance_${domain}.pid"
  local info_file="${QILNMP_SECURITY_ROOT}/maintenance_${domain}.info"
  QILNMP_tamper_cancel_timer "${domain}"

  # 3. 记录维护模式到期时间
  mkdir -p "${QILNMP_SECURITY_ROOT}"
  local start_ts
  start_ts=$(date +%s)
  local expire_ts=$((start_ts + minutes * 60))
  cat > "${info_file}" << EOF
DOMAIN='${domain}'
MINUTES='${minutes}'
START_TS='${start_ts}'
EXPIRE_TS='${expire_ts}'
EOF

  local script_dir timer_started=0 unit_name
  script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  unit_name=$(QILNMP_tamper_timer_unit_name "${domain}")
  QILNMP_security_log_event "站点 [${domain}] 开启临时维护模式 (时效: ${minutes} 分钟)"

  # 4. 启动后台守护任务：等待指定时间后自动执行重新加锁
  if command -v systemd-run >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl stop "${unit_name}.service" >/dev/null 2>&1 || true
    systemctl reset-failed "${unit_name}.service" >/dev/null 2>&1 || true
    if systemd-run --quiet --no-block --unit="${unit_name}" \
      /bin/bash -c 'sleep "$1"; export QILNMP_TAMPER_FROM_TIMER=1; "$2/security.sh" --tamper-lock "$3" >/dev/null 2>&1; rm -f "$4" "$5"' \
      _ "$((minutes * 60))" "${script_dir}" "${domain}" "${pid_file}" "${info_file}" >/dev/null 2>&1; then
      timer_started=1
    fi
  fi
  if [ "${timer_started}" != "1" ]; then
    (
      sleep $((minutes * 60))
      QILNMP_TAMPER_FROM_TIMER=1 "${script_dir}/security.sh" --tamper-lock "${domain}" >/dev/null 2>&1
      rm -f "${pid_file}" "${info_file}"
    ) >/dev/null 2>&1 &
    echo $! > "${pid_file}"
  fi

  echo
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "${CSUCCESS} 站点 [${domain}] 已进入【临时维护模式】！${CEND}"
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "  • 核心代码只读锁定已解除，您现在可以在 WordPress/程序后台进行："
  echo "    ${CGREEN}✔ 在线安装新插件${CEND}"
  echo "    ${CGREEN}✔ 在线更新主题与系统核心${CEND}"
  echo "    ${CGREEN}✔ 修改系统设置与配置文件${CEND}"
  echo
  echo "${CYELLOW}  • 维护倒计时：[ ${minutes} 分钟 ]${CEND}"
  echo "${CYELLOW}  • 时间到期后，系统将在后台自动重新上锁加固，无需手动操作！${CEND}"
  echo
}

# ==============================================================================
# 功能 4：查看站点防篡改状态
# ==============================================================================
QILNMP_tamper_status() {
  local target_domain="$1"
  local domains=()

  if [ -n "${target_domain}" ]; then
    domains=("${target_domain}")
  else
    mapfile -t domains < <(QILNMP_tamper_get_domains)
  fi

  if [ ${#domains[@]} -eq 0 ]; then
    echo "${CYELLOW}当前服务器未发现任何 Nginx 虚拟主机站点。${CEND}"
    return 0
  fi

  echo "-----------------------------------------------------------------------"
  printf "%-25s %-16s %-16s %-18s\n" "域名 (Domain)" "上传目录隔离" "核心文件只读锁" "维护模式状态"
  echo "-----------------------------------------------------------------------"

  local current_ts
  current_ts=$(date +%s)

  for d in "${domains[@]}"; do
    local vhost_conf="${web_install_dir}/conf/vhost/${d}.conf"
    local webroot
    webroot=$(QILNMP_tamper_get_webroot "${d}")

    # 1. 检查上传隔离规则
    local ngx_rule="未启用"
    if [ -f "${vhost_conf}" ] && grep -q 'QILNMP_TAMPER_BEGIN' "${vhost_conf}"; then
      ngx_rule="${CGREEN}已启用 (403)${CEND}"
    fi

    # 2. 检查核心文件锁定状态
    local lock_status="未锁定"
    if [ -z "${webroot}" ]; then
      lock_status="反代无本地目录"
    elif QILNMP_tamper_any_core_locked "${webroot}"; then
      lock_status="${CGREEN}已锁定 (+i)${CEND}"
    fi

    # 3. 检查维护模式倒计时
    local m_status="正常防护中"
    local info_file="${QILNMP_SECURITY_ROOT}/maintenance_${d}.info"
    if [ -f "${info_file}" ]; then
      . "${info_file}"
      if [ -n "${EXPIRE_TS}" ] && [ "${EXPIRE_TS}" -gt "${current_ts}" ]; then
        local remain_sec=$((EXPIRE_TS - current_ts))
        local remain_min=$((remain_sec / 60))
        m_status="${CYELLOW}维护中 (余${remain_min}分)${CEND}"
      fi
    fi

    printf "%-25s %-25b %-25b %-28b\n" "${d}" "${ngx_rule}" "${lock_status}" "${m_status}"
  done
  echo "-----------------------------------------------------------------------"
}

# ==============================================================================
# 功能 5：查看安全综合日志与防御记录看板
# ==============================================================================
QILNMP_show_security_logs() {
  local fail2ban_log="/var/log/fail2ban.log"
  local audit_log="${QILNMP_SECURITY_LOG:-/var/log/qilnmp_security.log}"

  echo
  echo "${CSUCCESS}=======================================================================${CEND}"
  echo "${CSUCCESS}                    QILNMP 安全防御与操作日志看板                      ${CEND}"
  echo "${CSUCCESS}=======================================================================${CEND}"

  # 1. 恶意 IP 自动拉黑记录 (Fail2ban)
  echo "${CMSG}【1. 最近恶意 IP 封禁与解封记录 (Fail2ban)】:${CEND}"
  if [ -f "${fail2ban_log}" ]; then
    local ban_logs
    ban_logs=$(grep -E 'Ban|Unban' "${fail2ban_log}" 2>/dev/null | tail -n 8)
    if [ -n "${ban_logs}" ]; then
      echo "${ban_logs}"
    else
      echo "  (暂无 IP 被封禁记录，当前网络环境安全)"
    fi
  else
    echo "  (Fail2ban 尚未产生日志)"
  fi
  echo

  # 2. 防篡改与加固运维日志
  echo "${CMSG}【2. 网站防篡改操作与自动回锁记录】:${CEND}"
  if [ -f "${audit_log}" ]; then
    local audit_records
    audit_records=$(tail -n 8 "${audit_log}" 2>/dev/null)
    if [ -n "${audit_records}" ]; then
      echo "${audit_records}"
    else
      echo "  (暂无操作日志)"
    fi
  else
    echo "  (暂无操作日志)"
  fi
  echo

  # 3. 上传目录木马隔离拦截 (403 Forbidden)
  echo "${CMSG}【3. 最近木马脚本访问被拦截记录 (Nginx 403 阻断)】:${CEND}"
  local blocked_logs=""
  if [ -d "${wwwlogs_dir}" ]; then
    blocked_logs=$(grep -Rns ' 403 ' "${wwwlogs_dir}"/*nginx.log 2>/dev/null | grep -E '\.(php|phtml|sh|py)' | tail -n 5)
  fi
  if [ -n "${blocked_logs}" ]; then
    echo "${blocked_logs}"
  else
    echo "  (暂无木马访问触发，静态目录隔离运行正常)"
  fi
  echo
  echo "${CYELLOW}【提示】如需实时滚动监控黑客拦截，可在终端执行：tail -f /var/log/fail2ban.log${CEND}"
  echo "${CSUCCESS}=======================================================================${CEND}"
}
