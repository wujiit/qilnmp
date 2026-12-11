#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 系统与网站安全基线只读体检模块 (Security Baseline Auditor)
#          只做检查与风险提示，不修改业务配置或数据库

QILNMP_SECURITY_ROOT=${QILNMP_SECURITY_ROOT:-/etc/qilnmp-security}

QILNMP_audit_run_json() {
  local cc_status waf_enabled waf_mode waf_probes waf_scanners waf_injection waf_exempt
  cc_status=$(QILNMP_security_current_status)
  local f2b_svc="unknown"
  if command -v systemctl >/dev/null 2>&1; then
    f2b_svc=$(systemctl is-active fail2ban 2>/dev/null || echo "inactive")
  fi

  if type QILNMP_waf_load_defaults >/dev/null 2>&1; then
    QILNMP_waf_load_defaults
  fi
  waf_enabled="${WAF_ENABLED:-0}"
  waf_mode="${WAF_MODE:-observe}"
  waf_probes="${WAF_RULE_PROBES:-1}"
  waf_scanners="${WAF_RULE_SCANNERS:-1}"
  waf_injection="${WAF_RULE_INJECTION:-1}"
  waf_exempt="${WAF_EXEMPT_SITES:-}"

  local access_off_sites
  access_off_sites=$(QILNMP_security_access_log_off_sites | awk -F: '{print $1}' | xargs -r -n1 basename 2>/dev/null | sed 's/\.conf$//' | awk '!seen[$0]++' | paste -sd ',' -)

  local site_rows=""
  if type QILNMP_tamper_get_domains >/dev/null 2>&1; then
    local domains=() d vhost_conf webroot ngx_iso locked cdn_only cdn_capable is_proxy
    mapfile -t domains < <(QILNMP_tamper_get_domains)
    for d in "${domains[@]}"; do
      vhost_conf="${web_install_dir}/conf/vhost/${d}.conf"
      webroot=$(QILNMP_tamper_get_webroot "${d}")
      ngx_iso=0
      [ -f "${vhost_conf}" ] && grep -q 'QILNMP_TAMPER_BEGIN' "${vhost_conf}" && ngx_iso=1
      locked=0
      if [ -n "${webroot}" ] && type QILNMP_tamper_any_core_locked >/dev/null 2>&1 && QILNMP_tamper_any_core_locked "${webroot}"; then
        locked=1
      fi
      cdn_only=0
      type QILNMP_realip_cdn_only_is_enabled >/dev/null 2>&1 && QILNMP_realip_cdn_only_is_enabled "${d}" && cdn_only=1
      cdn_capable=0
      type QILNMP_realip_site_cdn_capable >/dev/null 2>&1 && QILNMP_realip_site_cdn_capable "${d}" && cdn_capable=1
      is_proxy=0
      if [ -f "${vhost_conf}" ] && grep -qE '^[[:space:]]*(proxy_pass|fastcgi_pass|uwsgi_pass|grpc_pass)' "${vhost_conf}"; then
        grep -qE '^[[:space:]]*proxy_pass[[:space:]]+' "${vhost_conf}" && [ -z "${webroot}" ] && is_proxy=1
      fi
      site_rows="${site_rows}${d}|${vhost_conf}|${webroot}|${ngx_iso}|${locked}|${cdn_only}|${cdn_capable}|${is_proxy}"$'\n'
    done
  fi

  local panel_running="0" panel_bind="" panel_timer_rem="0"
  if type QILNMP_panel_is_installed >/dev/null 2>&1 && QILNMP_panel_is_installed; then
    QILNMP_panel_load_conf
    QILNMP_panel_is_running && panel_running="1"
    panel_bind="${PANEL_BIND:-}"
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

  local stealth_active="0" sshd_f2b_active="0"
  if type QILNMP_hardening_stealth_is_active >/dev/null 2>&1 && QILNMP_hardening_stealth_is_active; then
    stealth_active="1"
  fi
  if type QILNMP_hardening_sshd_is_active >/dev/null 2>&1 && QILNMP_hardening_sshd_is_active; then
    sshd_f2b_active="1"
  elif command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then
    sshd_f2b_active="1"
  fi

  A_WEB_DIR="${web_install_dir:-/usr/local/nginx}" \
  A_PHP_DIR="${php_install_dir:-/usr/local/php}" \
  A_CC_STATUS="${cc_status}" \
  A_F2B_SVC="${f2b_svc}" \
  A_STEALTH_ACTIVE="${stealth_active}" \
  A_SSHD_F2B_ACTIVE="${sshd_f2b_active}" \
  A_WAF_ENABLED="${waf_enabled}" \
  A_WAF_MODE="${waf_mode}" \
  A_WAF_PROBES="${waf_probes}" \
  A_WAF_SCANNERS="${waf_scanners}" \
  A_WAF_INJECTION="${waf_injection}" \
  A_WAF_EXEMPT="${waf_exempt}" \
  A_ACCESS_OFF="${access_off_sites}" \
  A_SITE_ROWS="${site_rows}" \
  A_PANEL_RUNNING="${panel_running}" \
  A_PANEL_BIND="${panel_bind}" \
  A_PANEL_TIMER="${panel_timer_rem}" \
  python3 - << 'PYEOF'
import configparser, datetime, glob, json, os, re

items = []

def add_item(item_id, category, target, level, title, detail, fix_hint=""):
    items.append({
        "id": item_id,
        "category": category,
        "target": target,
        "level": level,  # pass | warn | high
        "title": title,
        "detail": detail,
        "fix_hint": fix_hint,
    })

# 1. Discover installed PHP php.ini files
php_candidates = []
default_php = os.environ.get("A_PHP_DIR", "/usr/local/php")
for pat in (
    os.path.join(default_php, "etc", "php.ini"),
    "/usr/local/php*/etc/php.ini",
    "/etc/php/*/fpm/php.ini",
    "/etc/php/*/cli/php.ini",
):
    for p in sorted(glob.glob(pat)):
        rp = os.path.realpath(p)
        if os.path.isfile(rp) and rp not in php_candidates:
            php_candidates.append(rp)

dangerous_funcs = ["exec", "shell_exec", "system", "passthru", "proc_open", "popen"]
php_inis_summary = []

if not php_candidates:
    add_item("php-none", "PHP 运行环境", "全局", "pass", "未检测到 PHP 配置文件", "若服务器只运行反向代理/静态/Python/Node 服务，可忽略 PHP 项")
else:
    for ini_path in php_candidates:
        cp = configparser.ConfigParser(interpolation=None, strict=False)
        raw_txt = ""
        try:
            with open(ini_path, "r", encoding="utf-8", errors="replace") as f:
                raw_txt = f.read()
        except OSError:
            continue

        def get_ini_val(key):
            m = re.search(rf"^[ \t]*{re.escape(key)}[ \t]*=[ \t]*(.*)$", raw_txt, re.M | re.I)
            if not m:
                return ""
            val = m.group(1).split(";")[0].strip()
            return val.strip('"\'')

        dis_raw = get_ini_val("disable_functions")
        disabled_set = {x.strip().lower() for x in dis_raw.split(",") if x.strip()}
        missing_danger = [fn for fn in dangerous_funcs if fn not in disabled_set]

        allow_url_inc = get_ini_val("allow_url_include").lower()
        expose_php = get_ini_val("expose_php").lower()
        open_basedir = get_ini_val("open_basedir")

        php_inis_summary.append({
            "path": ini_path,
            "missing_disable_functions": missing_danger,
            "allow_url_include": allow_url_inc or "off",
            "expose_php": expose_php or "off",
            "has_open_basedir": bool(open_basedir),
        })

        if missing_danger:
            add_item(
                f"php-disable-funcs-{len(php_inis_summary)}",
                "PHP 运行环境",
                ini_path,
                "high",
                "存在未禁用的高危系统命令执行函数",
                f"当前未禁用：{', '.join(missing_danger)}；一旦程序出现命令注入或写入 Webshell 可直接执行系统命令",
                "建议在 php.ini 的 disable_functions 中禁用以上函数并重启 php-fpm（若跑 Composer/CLI 可保留 cli 配置）",
            )
        else:
            add_item(
                f"php-disable-funcs-{len(php_inis_summary)}",
                "PHP 运行环境",
                ini_path,
                "pass",
                "PHP 高危命令执行函数已禁用",
                f"{', '.join(dangerous_funcs)} 均已加入 disable_functions",
            )

        if allow_url_inc in ("on", "1", "true", "yes"):
            add_item(
                f"php-url-include-{len(php_inis_summary)}",
                "PHP 运行环境",
                ini_path,
                "high",
                "allow_url_include 处于开启状态",
                "开启 allow_url_include 会显著放大远程文件包含 (RFI) 漏洞风险",
                "在 php.ini 中设置 allow_url_include = Off 并重载 php-fpm",
            )
        else:
            add_item(
                f"php-url-include-{len(php_inis_summary)}",
                "PHP 运行环境",
                ini_path,
                "pass",
                "远程文件包含开关已关闭 (allow_url_include=Off)",
                f"{ini_path} 已禁用远程 URL include",
            )

        if expose_php in ("on", "1", "true", "yes"):
            add_item(
                f"php-expose-{len(php_inis_summary)}",
                "PHP 运行环境",
                ini_path,
                "warn",
                "expose_php 未关闭",
                "HTTP 响应头 X-Powered-By 会暴露精确 PHP 版本号，方便自动化扫描器匹配历史漏洞",
                "在 php.ini 中设置 expose_php = Off",
            )

# 2. Nginx & Core Defense Baselines
web_dir = os.environ.get("A_WEB_DIR", "/usr/local/nginx")
nginx_conf = os.path.join(web_dir, "conf", "nginx.conf")
if os.path.isfile(nginx_conf):
    try:
        ntxt = open(nginx_conf, "r", encoding="utf-8", errors="replace").read()
        if re.search(r"^\s*server_tokens\s+off\s*;", ntxt, re.M):
            add_item("ngx-tokens", "Nginx 与基础防御", "全局 nginx.conf", "pass", "Nginx 版本号已隐藏 (server_tokens off)", "响应头不泄露精确 Nginx 版本")
        else:
            add_item("ngx-tokens", "Nginx 与基础防御", "全局 nginx.conf", "warn", "未检测到 server_tokens off;", "隐藏 Nginx 版本号可减少指纹识别信息泄露", "在 nginx.conf 的 http {} 中确认配置 server_tokens off;")
    except OSError:
        pass

cc_status = os.environ.get("A_CC_STATUS", "unknown")
f2b_svc = os.environ.get("A_F2B_SVC", "unknown")
if cc_status == "enabled" and f2b_svc == "active":
    add_item("cc-f2b", "Nginx 与基础防御", "全局", "pass", "防 CC 与 Fail2ban 自动拉黑运行中", "Nginx 限流与 Fail2ban 守护进程均处于活跃状态")
elif cc_status == "enabled":
    add_item("cc-f2b", "Nginx 与基础防御", "全局", "high", "防 CC 已配置但 Fail2ban 服务未运行", f"当前 Fail2ban 服务状态: {f2b_svc}，超频 IP 不会被自动拉黑", "运行 systemctl restart fail2ban 并检查 ./security.sh --cc-status")
else:
    add_item("cc-f2b", "Nginx 与基础防御", "全局", "warn", "基础防 CC 与自动拉黑尚未开启", "未启用全局限频与 429 自动拉黑策略", "建议在确认 CDN 真实 IP 配置后开启防 CC 防护")

waf_enabled = os.environ.get("A_WAF_ENABLED") == "1"
waf_mode = os.environ.get("A_WAF_MODE", "observe")
waf_exempt = {x.strip().lower() for x in os.environ.get("A_WAF_EXEMPT", "").split(",") if x.strip()}
if waf_enabled and waf_mode == "block":
    add_item("waf-global", "Nginx 与基础防御", "全局", "pass", "轻量 WAF 已处于 403 拦截模式", "敏感探针、恶意扫描器与 URL 注入特征检测均在工作")
elif waf_enabled:
    add_item("waf-global", "Nginx 与基础防御", "全局", "warn", "轻量 WAF 当前仅在观察模式 (不拦截)", "命中规则只写入 qilnmp_waf.log，不返回 403 且不触发拉黑", "观察日志确认无误报后，建议切换为 403 拦截模式")
else:
    add_item("waf-global", "Nginx 与基础防御", "全局", "warn", "轻量 WAF 规则防护尚未开启", "未前置拦截 /.env、/.git、sqlmap 扫描器与明显 URL 注入特征", "可在面板【轻量 WAF 防护】中先用观察模式试用")

if os.environ.get("A_PANEL_RUNNING") == "1":
    pbind = os.environ.get("A_PANEL_BIND", "")
    ptimer = int(os.environ.get("A_PANEL_TIMER", "0") or 0)
    if pbind == "0.0.0.0" and ptimer == 0:
        add_item("panel-exposure", "Nginx 与基础防御", "Web 安全面板", "warn", "Web 安全面板常驻公网监听中", "面板虽然有随机入口 + HTTPS + Fail2ban，但日常不用时建议设限时自动关闭或切回 127.0.0.1", "可在【拦截日志与面板安全】设置限时开启或不用时关闭")
    else:
        add_item("panel-exposure", "Nginx 与基础防御", "Web 安全面板", "pass", "Web 安全面板暴露面受控", f"监听方式: {pbind}（已设限时倒计时或仅本机监听）")

# 2b. Nginx Stealth (444 / ssl_reject_handshake) & SSH Security Baseline
if os.environ.get("A_STEALTH_ACTIVE") == "1":
    add_item("ngx-stealth", "Nginx 与基础防御", "IP 直连隐身", "pass", "已开启 Nginx 防 IP 直连与未知域名拒绝 (444)", "未匹配域名的 80 请求静默断开，443 拒绝 TLS 握手不泄露站点证书")
else:
    add_item("ngx-stealth", "Nginx 与基础防御", "IP 直连隐身", "warn", "未开启 Nginx 防 IP 直连隐身", "公网扫描器直接访问服务器 IP 的 80/443 端口时可能命中默认页或获取首站证书域名", "可在【安全总览】一键开启或运行 ./security.sh --stealth on")

ssh_cfg_path = os.environ.get("A_SSH_CFG", "/etc/ssh/sshd_config")
ssh_f2b = os.environ.get("A_SSHD_F2B_ACTIVE") == "1"
ssh_port = "22"
ssh_pass_auth = "yes"
ssh_root_login = ""
if ssh_cfg_path and os.path.isfile(ssh_cfg_path):
    cfg_files = [ssh_cfg_path]
    if ssh_cfg_path == "/etc/ssh/sshd_config" and os.path.isdir("/etc/ssh/sshd_config.d"):
        cfg_files.extend(sorted(glob.glob("/etc/ssh/sshd_config.d/*.conf")))
    for cf in cfg_files:
        try:
            stxt = open(cf, "r", encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        m_p = re.search(r"^[ \t]*Port[ \t]+(\d+)", stxt, re.M | re.I)
        if m_p:
            ssh_port = m_p.group(1)
        m_pa = re.search(r"^[ \t]*PasswordAuthentication[ \t]+(\S+)", stxt, re.M | re.I)
        if m_pa:
            ssh_pass_auth = m_pa.group(1).lower()
        m_rl = re.search(r"^[ \t]*PermitRootLogin[ \t]+(\S+)", stxt, re.M | re.I)
        if m_rl:
            ssh_root_login = m_rl.group(1).lower()

if ssh_f2b:
    add_item("ssh-f2b", "系统 SSH 安全", f"SSH (端口 {ssh_port})", "pass", "SSH Fail2ban 防爆破运行中", "连续输错 SSH 密码将自动触发 Fail2ban 封禁")
elif ssh_pass_auth != "no":
    add_item("ssh-f2b", "系统 SSH 安全", f"SSH (端口 {ssh_port})", "high", "SSH 允许密码登录且未开启 Fail2ban 防爆破", "公网服务器若未保护 sshd，极易遭自动化 SSH 字典爆破", "可在【安全总览】一键开启 SSH Fail2ban 防爆破，或改用密钥登录")
else:
    add_item("ssh-f2b", "系统 SSH 安全", f"SSH (端口 {ssh_port})", "pass", "SSH 已禁用密码登录 (仅公钥)", "PasswordAuthentication=no，抗暴力破解能力强")

if ssh_root_login == "yes" and ssh_pass_auth != "no":
    add_item("ssh-root-pw", "系统 SSH 安全", f"SSH (端口 {ssh_port})", "warn", "SSH 允许 Root 账号直接使用密码登录", "建议将 PermitRootLogin 设为 prohibit-password（仅限密钥）以降低爆破风险", "确认已配置 SSH 公钥并能正常登录后，再调整 /etc/ssh/sshd_config")

# 3. Per-Site Security Coverage
access_off_set = {x.strip() for x in os.environ.get("A_ACCESS_OFF", "").split(",") if x.strip()}
site_rows = [r for r in os.environ.get("A_SITE_ROWS", "").splitlines() if r.strip()]

for row in site_rows:
    parts = row.split("|", 7)
    if len(parts) < 8:
        continue
    dom, vconf, webroot, ngx_iso_s, locked_s, cdn_only_s, cdn_cap_s, is_proxy_s = parts
    ngx_iso = ngx_iso_s == "1"
    locked = locked_s == "1"
    cdn_only = cdn_only_s == "1"
    cdn_cap = cdn_cap_s == "1"
    is_proxy = is_proxy_s == "1"

    vtxt = ""
    if vconf and os.path.isfile(vconf):
        try:
            vtxt = open(vconf, "r", encoding="utf-8", errors="replace").read()
        except OSError:
            pass

    if not is_proxy and webroot:
        if ngx_iso and locked:
            add_item(f"site-tamper-{dom}", "站点防护", dom, "pass", "防篡改已完整开启", "静态上传目录已禁脚本执行，关键文件已锁定")
        elif ngx_iso or locked:
            add_item(f"site-tamper-{dom}", "站点防护", dom, "warn", "防篡改仅部分生效", f"上传目录隔离={ngx_iso}，核心只读锁={locked}", f"运行 ./security.sh --tamper-lock {dom} 补齐完整保护")
        else:
            add_item(f"site-tamper-{dom}", "站点防护", dom, "warn", "站点尚未开启防篡改与木马隔离", "上传目录未阻止 PHP 执行，且核心配置/入口文件无只读保护", f"可在【路径防护与防篡改】点击开启 [{dom}]")

        # WordPress DISALLOW_FILE_EDIT check
        wp_conf = os.path.join(webroot, "wp-config.php")
        if os.path.isfile(wp_conf):
            try:
                wtxt = open(wp_conf, "r", encoding="utf-8", errors="replace").read()
                if "DISALLOW_FILE_EDIT" in wtxt:
                    add_item(f"site-wp-edit-{dom}", "站点防护", dom, "pass", "WordPress 后台插件/主题文件编辑器已禁用", "wp-config.php 已配置 DISALLOW_FILE_EDIT")
                else:
                    add_item(f"site-wp-edit-{dom}", "站点防护", dom, "warn", "WordPress 后台仍允许在线修改 PHP 代码", "若后台管理员账号弱口令被撞破，攻击者可直接通过主题/插件编辑器写马", f"开启 [{dom}] 防篡改会自动注入 DISALLOW_FILE_EDIT")
            except OSError:
                pass

        # open_basedir check (.user.ini in webroot or PHP_ADMIN_VALUE in vhost)
        user_ini = os.path.join(webroot, ".user.ini")
        has_ob = bool(
            (os.path.isfile(user_ini) and "open_basedir" in open(user_ini, "r", encoding="utf-8", errors="replace").read())
            or "open_basedir" in vtxt
            or any(p["has_open_basedir"] for p in php_inis_summary)
        )
        if not has_ob:
            add_item(f"site-openbasedir-{dom}", "站点防护", dom, "warn", "未检测到 open_basedir 跨目录隔离", "一旦站点存在文件包含/读取漏洞，PHP 脚本可能跨站读取同机其他站点目录", "建议在该站点根目录 .user.ini 或 Nginx fastcgi_param 配置 open_basedir")

        # Webroot top-level leftover backup archives & diagnostic probes check (non-recursive)
        archive_exts = (".zip", ".tar.gz", ".tgz", ".tar.bz2", ".rar", ".7z", ".sql", ".sql.gz", ".bak")
        probe_names = {"phpinfo.php", "info.php", "pi.php", "tz.php", "probe.php", "p.php", "adminer.php", "phpmyadmin.php"}
        leftover_archives = []
        leftover_probes = []
        try:
            with os.scandir(webroot) as it:
                for entry in it:
                    if not entry.is_file(follow_symlinks=False):
                        continue
                    nl = entry.name.lower()
                    if nl.endswith(archive_exts):
                        leftover_archives.append(entry.name)
                    elif nl in probe_names:
                        leftover_probes.append(entry.name)
        except OSError:
            pass
        if leftover_archives:
            add_item(
                f"site-leftover-arch-{dom}",
                "站点防护",
                dom,
                "high",
                f"网站根目录疑似遗留 {len(leftover_archives)} 个备份/数据库文件",
                f"发现根目录一级文件：{', '.join(sorted(leftover_archives)[:6])}，一旦被扫描字典猜中可能直接整站下载泄露",
                f"请及时登录服务器将 {webroot} 下的压缩包/SQL 文件移出网站目录或删除",
            )
        if leftover_probes:
            add_item(
                f"site-leftover-probe-{dom}",
                "站点防护",
                dom,
                "warn",
                "网站根目录存在探针或临时数据库脚本",
                f"发现一级文件：{', '.join(sorted(leftover_probes)[:6])}，可能泄露 PHP 环境信息或暴露数据库登录入口",
                f"确认不再调试后请删除 {webroot} 下的对应探针脚本",
            )

    if dom in access_off_set:
        add_item(f"site-log-{dom}", "站点防护", dom, "warn", "站点配置了 access_log off;", "关闭访问日志后，该站点请求不会进入 Fail2ban 防 CC 与自定义路径统计", f"检查 {vconf} 是否误配置了 server 级 access_log off;")

    # .git/.env protection check (also recognizes wildcard dotfile blocks like: location ~ /\.(?!well-known).* { deny all; })
    has_hidden_deny = bool(re.search(r"\\\.git|\\\.env", vtxt)) or bool(
        re.search(
            r"location\s+~\*?\s+[\"']?(?:\^?/|\((?:\?:)?\^\|/\))\\\.(?:\(\?!well-known|\[\^|\.\*|\(|$|\s)[^\n]*\{[^}]{0,200}?(?:deny\s+all|return\s+(?:403|404|444))",
            vtxt,
            re.IGNORECASE,
        )
    )
    has_waf_for_site = waf_enabled and waf_mode == "block" and (dom.lower() not in waf_exempt)
    if has_waf_for_site or has_hidden_deny:
        add_item(f"site-leak-{dom}", "站点防护", dom, "pass", "敏感文件 (.git / .env) 访问已受拦截保护", "由轻量 WAF 拦截或站点 vhost 规则阻断")
    else:
        add_item(f"site-leak-{dom}", "站点防护", dom, "high", "站点缺乏 /.git / /.env 敏感文件拦截规则", "如果误传了 .env、.git 或数据库备份文件，可能被直接公开下载导致密钥泄露", "开启轻量 WAF（403 拦截模式）或在本站 vhost 中禁用隐藏文件访问")

    if cdn_cap:
        if cdn_only:
            add_item(f"site-cdn-{dom}", "站点防护", dom, "pass", "已启用仅 CDN 回源访问锁定", "非可信 CDN 节点直连源站 IP 将被直接拦截 (403)")
        else:
            add_item(f"site-cdn-{dom}", "站点防护", dom, "warn", "已配具体 CDN 网段，但尚未锁定仅允许 CDN 回源", "若源站真实 IP 泄露，攻击者可绕过 CDN WAF 直接攻击服务器", "可在【路径防护与防篡改】中为该站点开启【仅 CDN 回源】")

# Compute score
pass_cnt = sum(1 for it in items if it["level"] == "pass")
warn_cnt = sum(1 for it in items if it["level"] == "warn")
high_cnt = sum(1 for it in items if it["level"] == "high")
score = max(0, min(100, 100 - high_cnt * 12 - warn_cnt * 5))
grade = "优" if score >= 90 else ("良" if score >= 75 else ("中" if score >= 60 else "需加固"))

payload = {
    "generated_at": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
    "score": score,
    "grade": grade,
    "summary": {
        "pass": pass_cnt,
        "warn": warn_cnt,
        "high": high_cnt,
        "total": len(items),
    },
    "php_inis": php_inis_summary,
    "items": items,
}
print(json.dumps(payload, ensure_ascii=False, indent=2))
PYEOF
}

QILNMP_audit_run_text() {
  local json_out
  json_out=$(QILNMP_audit_run_json) || return 1
  AUDIT_JSON="${json_out}" python3 - << 'PYEOF'
import json, os

data = json.loads(os.environ["AUDIT_JSON"])
s = data["summary"]
print(f"\n=== QILNMP 服务器安全基线体检报告 ({data['generated_at']}) ===")
print(f"综合安全评分: {data['score']} 分 [{data['grade']}]  |  通过: {s['pass']}  提示/警告: {s['warn']}  高危: {s['high']}\n")

icons = {"high": "[高危!]", "warn": "[警告]", "pass": "[通过]"}
order = {"high": 0, "warn": 1, "pass": 2}
sorted_items = sorted(data["items"], key=lambda x: (order.get(x["level"], 9), x["category"], x["target"]))

for it in sorted_items:
    tag = icons.get(it["level"], "[INFO]")
    print(f"  {tag} [{it['category']} / {it['target']}] {it['title']}")
    print(f"         详情: {it['detail']}")
    if it.get("fix_hint"):
        print(f"         建议: {it['fix_hint']}")
print()
PYEOF
}
