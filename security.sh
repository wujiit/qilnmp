#!/bin/bash
# Author:  summer <iticu@qq.com>
# Notes:   QILNMP 系统与网站综合安全管理脚本 (Security Center)
#          整合功能：Nginx 限流 + Fail2ban 防 CC / 暴力破解 + 网站防篡改与木马隔离

export PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin

[ "$(id -u)" != '0' ] && { echo "Error: You must be root to run this script"; exit 1; }

oneinstack_dir=$(dirname "`readlink -f $0`")
pushd ${oneinstack_dir} > /dev/null

. ./versions.txt
. ./options.conf
. ./include/color.sh
QILNMP_SKIP_GCC_BOOTSTRAP=1
. ./include/check_os.sh
unset QILNMP_SKIP_GCC_BOOTSTRAP
. ./include/download.sh
. ./include/check_dir.sh
. ./include/fail2ban.sh
. ./include/nginx_security.sh
. ./include/tamper_security.sh
. ./include/realip_security.sh
. ./include/custom_rules_security.sh
. ./include/waf_security.sh
[ -f ./include/audit_security.sh ] && . ./include/audit_security.sh
[ -f ./include/webshell_scan.sh ] && . ./include/webshell_scan.sh
[ -f ./include/cidr_ban_security.sh ] && . ./include/cidr_ban_security.sh
[ -f ./include/hardening_security.sh ] && . ./include/hardening_security.sh
. ./include/panel_security.sh

# ==============================================================================
# 帮助信息输出 (命令行快捷参数)
# ==============================================================================
Show_Help() {
  echo
  echo "Usage: $0 [options]
  
  直接输入 ./security.sh 即可进入【极简中文安全中心菜单】。

【常用命令】:
  -h, --help                  显示帮助信息
  -m, --menu                  打开安全中心交互菜单
  --status                    查看综合安全状态报告
  --logs                      查看安全防御与拦截日志看板

  【CDN / 真实访问 IP & 防绕过回源】
  --realip-status             查看全局及各站点真实 IP 配置状态
  --realip-global <provider>  设置全局真实 IP (cloudflare|edgeone|aliyun|tencent|custom|compat|off)
  --realip-site <dom> <prov>  设置单站独立真实 IP (额外支持 direct 覆盖全局直连)
  --realip-header <header>    指定提取真实 IP 的请求头 (如 CF-Connecting-IP / X-Forwarded-For)
  --realip-ips <cidrs>        指定可信回源 IP/网段 (逗号或空格分隔)
  --realip-sync-cf            在线同步 Cloudflare 最新回源 IP 段
  --cdn-only <dom> <on|off>   开启/关闭单站「仅允许可信 CDN IP 回源」(防绕过直连)

  【系统与网站安全基线体检】
  --audit                     执行只读安全基线体检 (PHP/Nginx/站点防线)
  --audit-json                以 JSON 格式输出安全基线体检报告
  --stealth <on|off>          开启/关闭 Nginx 防 IP 直连及未知域名 444 静默拒接
  --sshd-f2b <on|off>         开启/关闭 SSH 登录 Fail2ban 防爆破保护
  --export-config [file.tar.gz] 导出安全规则打包备份 (自动剔除面板密码/密钥)
  --scan-webshell [domain|all] [--scan-days N] 按需只读快扫上传目录 PHP 与近期可疑后门 (默认近7天)
  --scan-webshell-json [domain|all] [--scan-days N] 以 JSON 输出 Webshell 快扫结果

  【网站防篡改】
  --tamper-lock <domain>      开启防篡改 (核心文件只读 + 上传目录隔离木马)
  --tamper-unlock <domain> [m]开启临时维护模式 (默认15分钟，到期自动重新上锁)
  --tamper-disable <domain>   关闭指定站点的防篡改保护
  --tamper-status [domain]    查看站点锁定状态

  【防 CC / 暴力破解 / 黑白名单】
  --enable,  --cc-enable      开启防 CC 模块 (Nginx限流 + Fail2ban拉黑)
  --disable, --cc-disable     暂停防 CC 模块
  --cc-status                 查看防 CC 配置与已拉黑的恶意 IP
  --status-json               以 JSON 格式输出全部安全状态与配置
  --ban-ip <ip>               手动封禁指定 IP
  --unban-ip <ip>             手动解封指定 IP
  --whitelist-add <ip/cidr>   将 IP 或网段加入白名单 (自动解封并跳过拉黑)
  --whitelist-del <ip/cidr>   从白名单移除 IP 或网段
  --cidr-list                 查看永久封禁的 IP 网段黑名单与系统防火墙后端
  --cidr-ban <cidr> [备注]    永久拉黑整段 IP (如 185.220.101.0/24 或 185.220.101.x，防火墙+Nginx双层)
  --cidr-unban <cidr>         解除封禁指定 IP 网段
  --cidr-sync                 将已保存的永久 IP 网段重新同步至 Nginx 与系统防火墙
  --cc-set [参数...]          持久化修改防 CC 与日志监控参数并热生效：
    --cc-rate <rate>            全局限流速率 (如 15r/s)
    --cc-burst <n>              全局突发请求缓冲 (1-10000)
    --cc-conn <n>               单 IP 最大并发连接数 (1-10000)
    --cc-findtime <sec>         统计时间窗口秒数 (5-86400)
    --cc-maxretry <n>           窗口内触发 429 多少次后拉黑 (1-10000)
    --cc-bantime <sec|-1>       封禁时长秒数 (-1 为永久)
    --cc-logpath <paths>        监控的日志路径 (多路径用空格或逗号分隔)
    --cc-ignoreip <cidrs>       覆盖白名单 IP/网段列表
    --cc-sensitive-paths <p>    高敏路径单独限速 (逗号分隔，如 /wp-login.php,/admin)
    --cc-sensitive-rate <rate>  高敏路径限速 (如 3r/s)
    --cc-sensitive-burst <n>    高敏路径突发缓冲 (1-1000)
  --tamper-dirs <dirs>        设置防篡改隔离的静态/上传目录 (逗号分隔)

  【Web 安全管理面板 (可选，默认不启用)】
  --with-panel                配合 --install 使用，同时初始化并开启 Web 面板
  --panel-install             安装并初始化 Web 安全面板 (随机端口+随机入口+HTTPS)
  --panel-enable [分钟]       开启 Web 面板 (传分钟数则到期自动关闭，平时零暴露)
  --panel-disable             暂停关闭 Web 面板 (保留底层防 CC 与防篡改)
  --panel-uninstall           彻底卸载 Web 面板
  --panel-status, --panel-info 查看 Web 面板访问地址与状态
  --panel-reset               重置随机安全入口路径与登录密码
  --panel-bind <public|local> 切换监听模式 (public=0.0.0.0, local=仅本机127.0.0.1)
  --panel-port <port>         修改 Web 面板监听端口 (1024-65535)
  --panel-password <pw>       设置新的 Web 面板登录密码 (至少 10 位)

  【自定义路径监控规则 (按不同站点/路径独立封禁)】
  --rule-list                 查看所有自定义路径监控规则
  --rule-save [参数...]       创建或更新一条自定义 Fail2ban 监控规则
  --rule-enable <id>          启用指定规则
  --rule-disable <id>         暂停指定规则
  --rule-delete <id>          删除指定规则

  【轻量 Nginx 规则防护 (敏感探针/扫描器/URL注入/响应头)】
  --waf-enable                开启轻量 Nginx 规则防护
  --waf-disable               关闭轻量 Nginx 规则防护
  --waf-status                查看轻量 WAF 当前配置与状态
  --waf-logs                  查看最近轻量 WAF 命中与观察日志
  --waf-set [参数...]         修改轻量 WAF 参数并生效:
    --waf-mode <observe|block>  运行模式 (observe=仅日志观察, block=403拦截)
    --waf-probes <0|1>          敏感文件/备份探针拦截
    --waf-scanners <0|1>        恶意扫描器 UA 与 TRACE/TRACK 拦截
    --waf-injection <0|1>       URL/Query 注入与目录穿越特征过滤
    --waf-headers <0|1>         注入基础 HTTP 安全响应头
    --waf-empty-ua <0|1>        拦截空 User-Agent 请求
    --waf-xmlrpc <0|1>          拦截 WordPress xmlrpc.php 入口
    --waf-wp-enum <0|1>         拦截 WordPress 用户枚举 (?author=N / wp/v2/users)
    --waf-custom-uas <csv>      自定义屏蔽 UA 关键字 (逗号分隔，留空清除)
    --waf-custom-referers <csv> 自定义屏蔽 Referer 关键字 (逗号分隔，留空清除)
    --waf-exclude-paths <csv>   排除 URI 前缀 (如 /wp-admin/,/wp-json/)
    --waf-exempt-sites <csv>    免检域名列表 (逗号分隔)
    --waf-f2b <0|1>             block 模式下联动 Fail2ban 自动拉黑
    --waf-findtime <sec>        Fail2ban 检测窗口秒数
    --waf-maxretry <n>          窗口内命中多少次 403 拉黑
    --waf-bantime <sec|-1>      封禁时长 (-1 永久)
    --waf-ban-mode <mode>       封禁执行方式 (auto|firewall|nginx|both)
  "
}

# ==============================================================================
# 智能站点选择与操作辅助函数 (简化交互逻辑)
# ==============================================================================
Select_Domain_And_Execute() {
  local action="$1"
  local domains=()
  mapfile -t domains < <(QILNMP_tamper_get_domains)

  if [ ${#domains[@]} -eq 0 ]; then
    echo "${CWARNING}【提示】当前服务器未发现任何网站，请先使用 ./vhost.sh 建站。${CEND}"
    return 1
  fi

  # 场景 1：如果服务器上只有 1 个网站，直接确认即可，省去选单步骤
  if [ ${#domains[@]} -eq 1 ]; then
    local single_domain="${domains[0]}"
    echo
    echo "${CMSG}检测到当前服务器仅有 1 个网站：[ ${single_domain} ]${CEND}"
    Apply_Tamper_Action "${action}" "${single_domain}"
    return 0
  fi

  # 场景 2：多个网站，展示极简数字列表
  echo
  echo "${CMSG}请选择要操作的网站：${CEND}"
  local idx=1
  for d in "${domains[@]}"; do
    echo "  ${idx}. ${d}"
    idx=$((idx + 1))
  done
  echo "  a. 全部网站 (一键操作全部站点)"
  echo "  q. 返回上一级"
  echo

  while :; do
    read -e -p "请输入序号 [1-${#domains[@]} / a 全部 / q 返回]: " d_choice
    case "${d_choice}" in
      q|Q)
        return 0
        ;;
      a|A)
        for target_d in "${domains[@]}"; do
          echo
          Apply_Tamper_Action "${action}" "${target_d}"
        done
        break
        ;;
      *)
        if [[ "${d_choice}" =~ ^[0-9]+$ ]] && [ "${d_choice}" -ge 1 ] && [ "${d_choice}" -le ${#domains[@]} ]; then
          local selected_domain="${domains[$((d_choice - 1))]}"
          echo
          Apply_Tamper_Action "${action}" "${selected_domain}"
          break
        else
          # 也支持直接敲域名
          local found=0
          for chk_d in "${domains[@]}"; do
            if [ "${chk_d}" == "${d_choice}" ]; then
              found=1
              break
            fi
          done
          if [ "${found}" -eq 1 ]; then
            echo
            Apply_Tamper_Action "${action}" "${d_choice}"
            break
          else
            echo "${CWARNING}输入有误，请输入序号 (如 1) 或 a 全部！${CEND}"
          fi
        fi
        ;;
    esac
  done
}

# ==============================================================================
# 执行具体防篡改动作
# ==============================================================================
Apply_Tamper_Action() {
  local action="$1"
  local domain="$2"

  case "${action}" in
    enable)
      echo "-----------------------------------------------------------------------"
      echo "${CMSG}【操作确认】为 [ ${domain} ] 开启防篡改：${CEND}"
      echo "  • 核心配置文件打上只读锁，防止被篡改挂马；"
      echo "  • 静态及上传目录禁止运行脚本，杜绝 Webshell 图片马；"
      echo "${CGREEN}  ✔ 正常用户发帖、评论上传图片 100% 正常，不受影响！${CEND}"
      echo "-----------------------------------------------------------------------"
      read -e -p "确认立即开启？[Y/n]: " confirm_action
      confirm_action=${confirm_action:-y}
      if [[ "${confirm_action}" =~ ^[yY]$ ]]; then
        QILNMP_tamper_enable "${domain}"
      else
        echo "${CYELLOW}操作已取消。${CEND}"
      fi
      ;;
    disable)
      read -e -p "确认解除 [ ${domain} ] 的防篡改保护？[y/N]: " confirm_action
      confirm_action=${confirm_action:-n}
      if [[ "${confirm_action}" =~ ^[yY]$ ]]; then
        QILNMP_tamper_disable "${domain}"
      else
        echo "${CYELLOW}操作已取消。${CEND}"
      fi
      ;;
    unlock)
      echo "-----------------------------------------------------------------------"
      echo "${CMSG}【临时维护模式说明】${CEND}"
      echo "  • 系统将临时解除锁定，方便您去后台在线安装插件、更换主题或升级系统；"
      echo "  • 倒计时结束后，系统会在后台【自动重新加锁】，无需担心遗忘开启。"
      echo "-----------------------------------------------------------------------"
      read -e -p "请输入维护时长（分钟）[直接回车默认 15 分钟]: " minutes_input
      minutes_input=${minutes_input:-15}
      QILNMP_tamper_unlock "${domain}" "${minutes_input}"
      ;;
  esac
}

Prompt_Optional_Panel_Install() {
  if QILNMP_panel_is_installed; then
    return 0
  fi
  echo
  read -e -p "是否顺便开启【Web 安全管理面板】（可选，适合新手可视化管理，老手可直接回车跳过）？[y/N]: " opt_panel
  opt_panel=${opt_panel:-n}
  if [[ "${opt_panel}" =~ ^[yY]$ ]]; then
    echo "  1. 公网随机高位端口 + 随机安全入口 + HTTPS（小白推荐）"
    echo "  2. 仅本机 127.0.0.1 监听（高安全模式，需 SSH 隧道访问）"
    read -e -p "请选择监听模式 [1/2, 默认 1]: " bind_pick
    bind_pick=${bind_pick:-1}
    if [ "${bind_pick}" == "2" ]; then
      QILNMP_panel_install "127.0.0.1" "" "0"
    else
      QILNMP_panel_install "0.0.0.0" "" "0"
    fi
  fi
}

# ==============================================================================
# 防 CC / 暴力破解一键智能切换开关
# ==============================================================================
Toggle_CC_Protection() {
  local cc_status
  cc_status=$(QILNMP_security_current_status)

  echo
  if [ "${cc_status}" == "enabled" ]; then
    echo "当前防 CC 模块状态：${CGREEN}【已开启 / 保护中】${CEND}"
    read -e -p "是否暂停防 CC 保护？[y/N]: " confirm_toggle
    confirm_toggle=${confirm_toggle:-n}
    if [[ "${confirm_toggle}" =~ ^[yY]$ ]]; then
      echo "${CMSG}>>> 正在暂停防 CC 模块...${CEND}"
      QILNMP_security_disable
    fi
  else
    echo "当前防 CC 模块状态：${CYELLOW}【未启用 / 暂停中】${CEND}"
    if ! QILNMP_realip_any_active; then
      echo
      echo "${CYELLOW}【重要提醒】当前尚未配置任何 CDN 真实访问 IP 规则。${CEND}"
      local domains=()
      mapfile -t domains < <(QILNMP_tamper_get_domains)
      local d det_res det_p det_m
      for d in "${domains[@]}"; do
        det_res=$(QILNMP_realip_detect_domain_cdn "${d}")
        det_p="${det_res%%|*}"
        det_m="${det_res#*|}"
        if [ "${det_p}" != "none" ]; then
          echo -e "  • ${CYELLOW}${d}: ${det_m}${CEND}"
        fi
      done
      echo "  如果服务器前面套了 CDN 而未先配置真实 IP，防 CC 可能会把 CDN 节点当成攻击者拉黑！"
      echo "  1. 确认未套 CDN（纯直连服务器），直接开启防 CC"
      echo "  2. 网站用了 CDN，先配置真实访问 IP（推荐）"
      echo "  q. 取消返回"
      read -e -p "请选择 [1 / 2 / q]: " pre_cc_choice
      case "${pre_cc_choice}" in
        2)
          QILNMP_realip_interactive_menu
          echo
          read -e -p "是否现在立即开启防 CC 与暴力破解保护？[Y/n]: " confirm_toggle
          confirm_toggle=${confirm_toggle:-y}
          if [[ "${confirm_toggle}" =~ ^[yY]$ ]]; then
            echo "${CMSG}>>> 正在开启防 CC 模块...${CEND}"
            QILNMP_security_enable && Prompt_Optional_Panel_Install
          fi
          return 0
          ;;
        1)
          ;;
        *)
          echo "${CYELLOW}操作已取消。${CEND}"
          return 0
          ;;
      esac
    else
      echo "${CGREEN}  ✔ 已配置 CDN 真实 IP，将自动启用 Nginx 7层 + 防火墙联动封禁。${CEND}"
    fi
    read -e -p "是否立即开启防 CC 与暴力破解保护？[Y/n]: " confirm_toggle
    confirm_toggle=${confirm_toggle:-y}
    if [[ "${confirm_toggle}" =~ ^[yY]$ ]]; then
      echo "${CMSG}>>> 正在开启防 CC 模块...${CEND}"
      QILNMP_security_enable && Prompt_Optional_Panel_Install
    fi
  fi
}

# ==============================================================================
# 极简交互式中文主菜单
# ==============================================================================
Interactive_Menu() {
  while :; do
    clear
    # 动态抓取当前实时状态
    local cc_status
    cc_status=$(QILNMP_security_current_status)
    local cc_tag="${CYELLOW}未启用${CEND}"
    local cc_btn="开启"
    if [ "${cc_status}" == "enabled" ]; then
      cc_tag="${CGREEN}● 已开启 (Nginx限速 + 自动拉黑恶毒IP)${CEND}"
      cc_btn="暂停"
    fi

    local tamper_tag
    tamper_tag=$(QILNMP_tamper_summary)
    local realip_tag
    realip_tag=$(QILNMP_realip_summary)
    local waf_tag
    waf_tag=$(QILNMP_waf_summary)
    local panel_tag
    panel_tag=$(QILNMP_panel_summary)

    printf "
${CMSG}#######################################################################${CEND}
${CSUCCESS}#                  QILNMP 安全防护中心 (Security)                     #${CEND}
${CMSG}#         Official Site: https://qiling.jingxialai.com                #${CEND}
${CMSG}#######################################################################${CEND}

  ${CGREEN}【当前系统防护状态】${CEND}
    • 防 CC / 暴力破解 : ${cc_tag}
    • 轻量规则防护 WAF : ${CMSG}${waf_tag}${CEND}
    • 网站防篡改保护   : ${CGREEN}● ${tamper_tag}${CEND}
    • CDN / 真实 IP    : ${CMSG}${realip_tag}${CEND}
    • Web 管理面板     : ${CMSG}${panel_tag}${CEND}

-----------------------------------------------------------------------
  ${CMSG}1.${CEND} 开启网站防篡改      ${CGREEN}[推荐]${CEND} 核心文件锁定 + 上传目录木马隔离
  ${CMSG}2.${CEND} 临时维护模式 (15分) 后台装插件/换主题专用，到期自动重新上锁
  ${CMSG}3.${CEND} 关闭网站防篡改      解除只读锁定，恢复正常读写
  ${CMSG}4.${CEND} 防 CC 攻击开关      一键 ${cc_btn} (当前: ${cc_status})
  ${CMSG}5.${CEND} 轻量 WAF 防护       扫描器/敏感探针/URL注入拦截 (含观察模式)
  ${CMSG}6.${CEND} CDN 真实 IP 配置    多 CDN 适配（全局/单站独立），防误封 CDN
  ${CMSG}7.${CEND} 安全基线一键体检    只读检查 PHP 高危函数、open_basedir 与站点盲区
  ${CMSG}8.${CEND} 查看安全日志与状态  查看站点锁定、真实IP、WAF及黑名单状态
  ${CMSG}9.${CEND} Web 安全面板 (可选) 可视化管理设置、防篡改与黑名单 (默认关闭)
  ${CMSG}q.${CEND} 退出
-----------------------------------------------------------------------
"
    read -e -p "请选择操作 [1-9, 或 q 退出]: " menu_choice
    case "${menu_choice}" in
      1)
        Select_Domain_And_Execute "enable"
        ;;
      2)
        Select_Domain_And_Execute "unlock"
        ;;
      3)
        Select_Domain_And_Execute "disable"
        ;;
      4)
        Toggle_CC_Protection
        ;;
      5)
        QILNMP_waf_interactive_menu
        ;;
      6)
        QILNMP_realip_interactive_menu
        ;;
      7)
        QILNMP_audit_run_text
        ;;
      8)
        echo
        echo "${CSUCCESS}==================== 1. 网站防篡改加固状态 ====================${CEND}"
        QILNMP_tamper_status
        echo
        echo "${CSUCCESS}==================== 2. CDN / 真实访问 IP 状态 ====================${CEND}"
        QILNMP_realip_status
        echo
        echo "${CSUCCESS}==================== 3. 防 CC 与暴力破解状态 ====================${CEND}"
        QILNMP_security_status
        echo
        echo "${CSUCCESS}==================== 4. 轻量 Nginx WAF 状态 ====================${CEND}"
        QILNMP_waf_status
        echo
        echo "${CSUCCESS}==================== 5. Web 安全管理面板状态 ====================${CEND}"
        QILNMP_panel_status
        # 显示安全防御与操作日志看板
        QILNMP_show_security_logs
        ;;
      9)
        QILNMP_panel_interactive_menu
        ;;
      q|Q)
        echo "${CMSG}已退出 QILNMP 安全中心。${CEND}"
        break
        ;;
      *)
        echo "${CWARNING}输入无效，请输入数字 1-9 或 q 退出！${CEND}"
        ;;
    esac
    echo
    read -e -p "按回车键 [Enter] 返回主菜单..." dummy
  done
}

# ==============================================================================
# 命令行参数解析 (无需交互时的快捷方式)
# ==============================================================================

# 如果没有任何参数，直接进入极简交互式中文菜单
if [ $# -eq 0 ]; then
  Interactive_Menu
  popd > /dev/null
  exit 0
fi

security_action=""
target_domain=""
target_ip=""
target_dirs=""
cc_settings_dirty=0
with_panel=0
panel_bind_arg=""
panel_port_arg=""
panel_password_arg=""
panel_minutes=0
custom_minutes=15
realip_scope=""
realip_provider=""
realip_header=""
realip_ips=""
rule_id_arg=""
rule_name_arg=""
rule_enabled_arg="1"
rule_logpath_arg=""
rule_paths_arg=""
rule_method_arg="ALL"
rule_status_arg="ANY"
rule_findtime_arg="60"
rule_maxretry_arg="5"
rule_bantime_arg="3600"
rule_ignore_bots_arg="1"
rule_ban_mode_arg="auto"
rule_referer_mode_arg="any"
rule_referer_arg=""
rule_ua_arg=""
rule_exclude_paths_arg=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      Show_Help
      popd > /dev/null
      exit 0
      ;;
    -m|--menu)
      Interactive_Menu
      popd > /dev/null
      exit 0
      ;;
    --install|--cc-install)
      security_action="cc_install"
      shift 1
      ;;
    --enable|--cc-enable)
      security_action="cc_enable"
      shift 1
      ;;
    --disable|--cc-disable)
      security_action="cc_disable"
      shift 1
      ;;
    --status)
      security_action="all_status"
      shift 1
      ;;
    --status-json)
      security_action="status_json"
      shift 1
      ;;
    --logs)
      security_action="show_logs"
      shift 1
      ;;
    --cc-status)
      security_action="cc_status"
      shift 1
      ;;
    --uninstall|--cc-uninstall)
      security_action="cc_uninstall"
      shift 1
      ;;
    --ban-ip)
      if [ $# -lt 2 ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--ban-ip 必须指定 IP 地址${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="ban_ip"
      target_ip="$2"
      shift 2
      ;;
    --unban-ip)
      if [ $# -lt 2 ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--unban-ip 必须指定 IP 地址${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="unban_ip"
      target_ip="$2"
      shift 2
      ;;
    --whitelist-add)
      if [ $# -lt 2 ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--whitelist-add 必须指定 IP 或网段${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="whitelist_add"
      target_ip="$2"
      shift 2
      ;;
    --whitelist-del)
      if [ $# -lt 2 ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--whitelist-del 必须指定 IP 或网段${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="whitelist_del"
      target_ip="$2"
      shift 2
      ;;
    --cc-set)
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 1
      ;;
    --cc-rate)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-rate 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_RATE="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-burst)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-burst 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_BURST="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-conn)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-conn 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_CONN="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-findtime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-findtime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_FINDTIME="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-maxretry)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-maxretry 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_MAXRETRY="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-bantime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-bantime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_BANTIME="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-logpath)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-logpath 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_LOGPATH="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-ignoreip)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-ignoreip 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_IGNOREIP="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-sensitive-paths)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-sensitive-paths 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_SENSITIVE_PATHS="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-sensitive-rate)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-sensitive-rate 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_SENSITIVE_RATE="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --cc-sensitive-burst)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cc-sensitive-burst 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      QILNMP_SECURITY_SENSITIVE_BURST="$2"
      cc_settings_dirty=1
      [ -z "${security_action}" ] && security_action="cc_set"
      shift 2
      ;;
    --tamper-dirs)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--tamper-dirs 必须指定目录列表${CEND}"; popd > /dev/null; exit 1; }
      security_action="tamper_dirs"
      target_dirs="$2"
      shift 2
      ;;
    --realip-status)
      security_action="realip_status"
      shift 1
      ;;
    --realip-sync-cf)
      security_action="realip_sync_cf"
      shift 1
      ;;
    --realip-global)
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--realip-global 必须指定模式 (如 cloudflare/edgeone/aliyun/tencent/custom/compat/off)${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="realip_set"
      realip_scope="global"
      realip_provider="$2"
      shift 2
      ;;
    --realip-site)
      if [ -z "$2" ] || [[ "$2" =~ ^- ]] || [ -z "$3" ] || [[ "$3" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--realip-site 必须指定 <域名> <模式>，例如: ./security.sh --realip-site domain.com cloudflare${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="realip_set"
      realip_scope="$2"
      realip_provider="$3"
      shift 3
      ;;
    --realip-header)
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--realip-header 必须指定请求头名称${CEND}"
        popd > /dev/null
        exit 1
      fi
      realip_header="$2"
      shift 2
      ;;
    --realip-ips)
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--realip-ips 必须指定可信回源 IP/网段${CEND}"
        popd > /dev/null
        exit 1
      fi
      realip_ips="$2"
      shift 2
      ;;
    --tamper-lock|--tamper-enable)
      security_action="tamper_lock"
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--tamper-lock 必须指定目标域名！例如: ./security.sh --tamper-lock domain.com${CEND}"
        popd > /dev/null
        exit 1
      fi
      target_domain="$2"
      shift 2
      ;;
    --tamper-unlock)
      security_action="tamper_unlock"
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--tamper-unlock 必须指定目标域名！例如: ./security.sh --tamper-unlock domain.com 15${CEND}"
        popd > /dev/null
        exit 1
      fi
      target_domain="$2"
      if [ -n "$3" ] && [[ "$3" =~ ^[0-9]+$ ]]; then
        custom_minutes="$3"
        shift 3
      else
        shift 2
      fi
      ;;
    --tamper-disable)
      security_action="tamper_disable"
      if [ -z "$2" ] || [[ "$2" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--tamper-disable 必须指定目标域名！例如: ./security.sh --tamper-disable domain.com${CEND}"
        popd > /dev/null
        exit 1
      fi
      target_domain="$2"
      shift 2
      ;;
    --tamper-status)
      security_action="tamper_status"
      if [ -n "$2" ] && [[ ! "$2" =~ ^- ]]; then
        target_domain="$2"
        shift 2
      else
        shift 1
      fi
      ;;
    --with-panel)
      with_panel=1
      shift 1
      ;;
    --panel-install)
      security_action="panel_install"
      shift 1
      ;;
    --panel-enable)
      security_action="panel_enable"
      if [ -n "$2" ] && [[ "$2" =~ ^[0-9]+$ ]]; then
        panel_minutes="$2"
        shift 2
      else
        shift 1
      fi
      ;;
    --panel-disable)
      security_action="panel_disable"
      shift 1
      ;;
    --panel-uninstall)
      security_action="panel_uninstall"
      shift 1
      ;;
    --panel-status|--panel-info)
      security_action="panel_status"
      shift 1
      ;;
    --panel-reset)
      security_action="panel_reset"
      shift 1
      ;;
    --panel-bind)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--panel-bind 必须指定 public 或 local${CEND}"; popd > /dev/null; exit 1; }
      panel_bind_arg="$2"
      [ -z "${security_action}" ] && security_action="panel_bind"
      shift 2
      ;;
    --panel-port)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--panel-port 必须指定端口号${CEND}"; popd > /dev/null; exit 1; }
      panel_port_arg="$2"
      [ -z "${security_action}" ] && security_action="panel_port"
      shift 2
      ;;
    --panel-password)
      [ $# -lt 2 ] && { echo "${CFAILURE}【错误】--panel-password 缺少密码参数${CEND}"; popd > /dev/null; exit 1; }
      panel_password_arg="$2"
      security_action="panel_password"
      shift 2
      ;;
    --rule-list)
      security_action="rule_list"
      shift 1
      ;;
    --rule-save)
      security_action="rule_save"
      shift 1
      ;;
    --rule-enable)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-enable 必须指定规则 ID${CEND}"; popd > /dev/null; exit 1; }
      security_action="rule_enable"
      rule_id_arg="$2"
      shift 2
      ;;
    --rule-disable)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-disable 必须指定规则 ID${CEND}"; popd > /dev/null; exit 1; }
      security_action="rule_disable"
      rule_id_arg="$2"
      shift 2
      ;;
    --rule-delete)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-delete 必须指定规则 ID${CEND}"; popd > /dev/null; exit 1; }
      security_action="rule_delete"
      rule_id_arg="$2"
      shift 2
      ;;
    --rule-id)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-id 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_id_arg="$2"
      shift 2
      ;;
    --rule-name)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-name 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_name_arg="$2"
      shift 2
      ;;
    --rule-enabled)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-enabled 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_enabled_arg="$2"
      shift 2
      ;;
    --rule-logpath)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-logpath 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_logpath_arg="$2"
      shift 2
      ;;
    --rule-paths)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-paths 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_paths_arg="$2"
      shift 2
      ;;
    --rule-method)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-method 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_method_arg="$2"
      shift 2
      ;;
    --rule-status)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-status 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_status_arg="$2"
      shift 2
      ;;
    --rule-findtime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-findtime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_findtime_arg="$2"
      shift 2
      ;;
    --rule-maxretry)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-maxretry 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_maxretry_arg="$2"
      shift 2
      ;;
    --rule-bantime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-bantime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_bantime_arg="$2"
      shift 2
      ;;
    --rule-ignore-bots)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-ignore-bots 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_ignore_bots_arg="$2"
      shift 2
      ;;
    --rule-ban-mode)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-ban-mode 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_ban_mode_arg="$2"
      shift 2
      ;;
    --rule-referer-mode)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-referer-mode 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_referer_mode_arg="$2"
      shift 2
      ;;
    --rule-referer)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-referer 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_referer_arg="$2"
      shift 2
      ;;
    --rule-ua)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-ua 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_ua_arg="$2"
      shift 2
      ;;
    --rule-exclude-paths)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--rule-exclude-paths 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      rule_exclude_paths_arg="$2"
      shift 2
      ;;
    --waf-enable)
      security_action="waf_enable"
      shift 1
      ;;
    --waf-disable)
      security_action="waf_disable"
      shift 1
      ;;
    --waf-status)
      security_action="waf_status"
      shift 1
      ;;
    --waf-logs)
      security_action="waf_logs"
      shift 1
      ;;
    --waf-set)
      security_action="waf_set"
      shift 1
      ;;
    --waf-mode)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-mode 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_MODE="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-probes)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-probes 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_PROBES="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-scanners)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-scanners 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_SCANNERS="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-injection)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-injection 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_INJECTION="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-headers)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-headers 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_HEADERS="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-exclude-paths)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-exclude-paths 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_EXCLUDE_PATHS="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-exempt-sites)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-exempt-sites 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_EXEMPT_SITES="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-f2b)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-f2b 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_F2B_ENABLED="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-findtime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-findtime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_FINDTIME="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-maxretry)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-maxretry 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_MAXRETRY="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-bantime)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-bantime 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_BANTIME="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-ban-mode)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-ban-mode 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_BAN_MODE="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-empty-ua)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-empty-ua 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_BLOCK_EMPTY_UA="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-custom-uas)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-custom-uas 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_CUSTOM_UAS="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-custom-referers)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-custom-referers 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_CUSTOM_REFERERS="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-xmlrpc)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-xmlrpc 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_XMLRPC="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --waf-wp-enum)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--waf-wp-enum 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      WAF_RULE_WP_ENUM="$2"
      [ -z "${security_action}" ] && security_action="waf_set"
      shift 2
      ;;
    --audit)
      security_action="audit_text"
      shift 1
      ;;
    --audit-json)
      security_action="audit_json"
      shift 1
      ;;
    --scan-webshell)
      security_action="webshell_text"
      if [ $# -ge 2 ] && [[ ! "$2" =~ ^- ]]; then
        scan_scope_arg="$2"
        shift 2
      else
        scan_scope_arg="all"
        shift 1
      fi
      ;;
    --scan-webshell-json)
      security_action="webshell_json"
      if [ $# -ge 2 ] && [[ ! "$2" =~ ^- ]]; then
        scan_scope_arg="$2"
        shift 2
      else
        scan_scope_arg="all"
        shift 1
      fi
      ;;
    --scan-days)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--scan-days 缺少参数${CEND}"; popd > /dev/null; exit 1; }
      scan_days_arg="$2"
      shift 2
      ;;
    --cidr-list)
      security_action="cidr_list"
      shift 1
      ;;
    --cidr-sync)
      security_action="cidr_sync"
      shift 1
      ;;
    --cidr-ban)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cidr-ban 缺少网段参数${CEND}"; popd > /dev/null; exit 1; }
      security_action="cidr_ban"
      cidr_target_arg="$2"
      if [ $# -ge 3 ] && [[ ! "$3" =~ ^- ]]; then
        cidr_note_arg="$3"
        shift 3
      else
        shift 2
      fi
      ;;
    --cidr-note)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cidr-note 缺少备注参数${CEND}"; popd > /dev/null; exit 1; }
      cidr_note_arg="$2"
      shift 2
      ;;
    --cidr-unban)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--cidr-unban 缺少网段参数${CEND}"; popd > /dev/null; exit 1; }
      security_action="cidr_unban"
      cidr_target_arg="$2"
      shift 2
      ;;
    --stealth)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--stealth 必须指定 on 或 off${CEND}"; popd > /dev/null; exit 1; }
      security_action="stealth_set"
      stealth_arg="$2"
      shift 2
      ;;
    --sshd-f2b)
      [ $# -lt 2 ] || [[ "$2" =~ ^-- ]] && { echo "${CFAILURE}【错误】--sshd-f2b 必须指定 on 或 off${CEND}"; popd > /dev/null; exit 1; }
      security_action="sshd_f2b_set"
      sshd_f2b_arg="$2"
      shift 2
      ;;
    --export-config)
      security_action="export_config"
      if [ $# -ge 2 ] && [[ ! "$2" =~ ^- ]]; then
        export_file_arg="$2"
        shift 2
      else
        export_file_arg=""
        shift 1
      fi
      ;;
    --cdn-only)
      if [ $# -lt 3 ] || [[ "$2" =~ ^- ]] || [[ "$3" =~ ^- ]]; then
        echo "${CFAILURE}【错误】--cdn-only 必须指定 <域名> <on|off>，例如: ./security.sh --cdn-only www.example.com on${CEND}"
        popd > /dev/null
        exit 1
      fi
      security_action="cdn_only"
      target_domain="$2"
      cdn_only_arg="$3"
      shift 3
      ;;
    *)
      echo "${CWARNING}【错误】未知参数: $1${CEND}"
      Show_Help
      popd > /dev/null
      exit 1
      ;;
  esac
done

case "${security_action}" in
  cc_install|cc_enable)
    if [ "${cc_settings_dirty}" -eq 1 ]; then
      QILNMP_security_validate_and_save_settings || { popd > /dev/null; exit 1; }
    fi
    if ! QILNMP_realip_any_active; then
      echo "${CYELLOW}【提示】当前未配置 CDN 真实访问 IP。如站点前端使用了 CDN，请运行 ./security.sh 或 --realip-global / --realip-site 配置真实 IP，避免误封 CDN 节点。${CEND}"
    fi
    QILNMP_security_enable || { popd > /dev/null; exit 1; }
    if [ "${with_panel}" -eq 1 ]; then
      QILNMP_panel_install "${panel_bind_arg:-0.0.0.0}" "${panel_port_arg}" "${panel_minutes}"
    elif [ "${security_action}" == "cc_install" ] && ! QILNMP_panel_is_installed; then
      echo "${CMSG}【可选】如需为新手开启可视化 Web 安全面板，可执行: ./security.sh --panel-install${CEND}"
    fi
    ;;
  cc_set)
    QILNMP_security_apply_settings_update
    ;;
  cc_disable)
    QILNMP_security_disable
    ;;
  cc_status)
    QILNMP_security_status
    ;;
  status_json)
    QILNMP_security_status_json
    ;;
  cc_uninstall)
    QILNMP_security_uninstall
    ;;
  ban_ip)
    QILNMP_security_ban_ip "${target_ip}"
    ;;
  unban_ip)
    QILNMP_security_unban_ip "${target_ip}"
    ;;
  whitelist_add)
    QILNMP_security_whitelist_add "${target_ip}"
    ;;
  whitelist_del)
    QILNMP_security_whitelist_del "${target_ip}"
    ;;
  realip_status)
    QILNMP_realip_status
    ;;
  realip_sync_cf)
    QILNMP_realip_sync_cloudflare && QILNMP_realip_refresh_cloudflare_if_used
    ;;
  realip_set)
    QILNMP_realip_apply "${realip_scope}" "${realip_provider}" "${realip_header}" "${realip_ips}" "y"
    ;;
  tamper_lock)
    QILNMP_tamper_enable "${target_domain}"
    ;;
  tamper_unlock)
    QILNMP_tamper_unlock "${target_domain}" "${custom_minutes}"
    ;;
  tamper_disable)
    QILNMP_tamper_disable "${target_domain}"
    ;;
  tamper_status)
    QILNMP_tamper_status "${target_domain}"
    ;;
  tamper_dirs)
    QILNMP_tamper_set_protect_dirs "${target_dirs}"
    ;;
  panel_install)
    QILNMP_panel_install "${panel_bind_arg:-0.0.0.0}" "${panel_port_arg}" "${panel_minutes}"
    ;;
  panel_enable)
    QILNMP_panel_enable "${panel_minutes}"
    ;;
  panel_disable)
    QILNMP_panel_disable
    ;;
  panel_uninstall)
    QILNMP_panel_uninstall
    ;;
  panel_status)
    QILNMP_panel_status
    ;;
  panel_reset)
    QILNMP_panel_reset
    ;;
  panel_bind)
    QILNMP_panel_set_bind "${panel_bind_arg}"
    ;;
  panel_port)
    QILNMP_panel_set_port "${panel_port_arg}"
    ;;
  panel_password)
    QILNMP_panel_set_password "${panel_password_arg}"
    ;;
  rule_list)
    QILNMP_custom_rules_list_text
    ;;
  rule_save)
    QILNMP_custom_rule_save \
      "${rule_id_arg}" "${rule_name_arg}" "${rule_enabled_arg}" "${rule_logpath_arg}" \
      "${rule_paths_arg}" "${rule_method_arg}" "${rule_status_arg}" "${rule_findtime_arg}" \
      "${rule_maxretry_arg}" "${rule_bantime_arg}" "${rule_ignore_bots_arg}" "${rule_ban_mode_arg}" \
      "${rule_referer_mode_arg}" "${rule_referer_arg}" "${rule_ua_arg}" "${rule_exclude_paths_arg}"
    ;;
  rule_enable)
    QILNMP_custom_rule_toggle "${rule_id_arg}" "1"
    ;;
  rule_disable)
    QILNMP_custom_rule_toggle "${rule_id_arg}" "0"
    ;;
  rule_delete)
    QILNMP_custom_rule_delete "${rule_id_arg}"
    ;;
  waf_enable)
    QILNMP_waf_enable
    ;;
  waf_disable)
    QILNMP_waf_disable
    ;;
  waf_status)
    QILNMP_waf_status
    ;;
  waf_logs)
    QILNMP_waf_logs
    ;;
  waf_set)
    QILNMP_waf_apply_settings_update
    ;;
  audit_text)
    QILNMP_audit_run_text
    ;;
  audit_json)
    QILNMP_audit_run_json
    ;;
  webshell_text)
    QILNMP_webshell_scan_text "${scan_scope_arg:-all}" "${scan_days_arg:-7}"
    ;;
  webshell_json)
    QILNMP_webshell_scan_json "${scan_scope_arg:-all}" "${scan_days_arg:-7}"
    ;;
  cidr_list)
    QILNMP_cidr_list
    ;;
  cidr_ban)
    QILNMP_cidr_ban "${cidr_target_arg}" "${cidr_note_arg:-}"
    ;;
  cidr_unban)
    QILNMP_cidr_unban "${cidr_target_arg}"
    ;;
  cidr_sync)
    QILNMP_cidr_sync
    ;;
  stealth_set)
    QILNMP_hardening_set_stealth "${stealth_arg}"
    ;;
  sshd_f2b_set)
    QILNMP_hardening_set_sshd_f2b "${sshd_f2b_arg}"
    ;;
  export_config)
    QILNMP_hardening_export_config "${export_file_arg}"
    ;;
  cdn_only)
    QILNMP_realip_cdn_only_set "${target_domain}" "${cdn_only_arg}"
    ;;
  all_status)
    echo "${CSUCCESS}==================== 1. 网站防篡改加固状态 ====================${CEND}"
    QILNMP_tamper_status
    echo
    echo "${CSUCCESS}==================== 2. CDN / 真实访问 IP 状态 ====================${CEND}"
    QILNMP_realip_status
    echo
    echo "${CSUCCESS}==================== 3. 防 CC 与暴力破解状态 ====================${CEND}"
    QILNMP_security_status
    echo
    echo "${CSUCCESS}==================== 4. 轻量 Nginx WAF 状态 ====================${CEND}"
    QILNMP_waf_status
    echo
    echo "${CSUCCESS}==================== 5. Web 安全管理面板状态 ====================${CEND}"
    QILNMP_panel_status
    ;;
  show_logs)
    QILNMP_show_security_logs
    ;;
  *)
    Show_Help
    ;;
esac

action_status=$?
popd > /dev/null
exit ${action_status}
