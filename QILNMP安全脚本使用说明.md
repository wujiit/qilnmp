# QILNMP 安全脚本使用说明

这份文档是给服务器使用者看的，不是给开发者看的。

如果你只想知道怎么用，最简单的方式是直接运行：

```bash
cd qilnmp
./security.sh
```

**直接运行会打开【全中文交互式彩色菜单】**，你可以直接按数字键选择配置，不需要记忆任何复杂的命令行参数！

如果你习惯命令行快捷操作，记住这两条就够了：

```bash
./security.sh --install                   # 开启防 CC 与自动拉黑恶毒 IP
./security.sh --tamper-lock domain.com    # 开启网站防篡改（核心加锁 + 上传目录隔离）
./security.sh --status                    # 查看全站安全综合报告
./security.sh --logs                      # 查看恶意IP封禁与防篡改操作日志
```

---

## 这是什么

`security.sh` 是 QILNMP 提供的基础安全脚本，适用于：

- `Nginx / Tengine / OpenResty`
- `PHP` 网站
- 普通博客、企业站、CMS 站点

它做的事情很简单：

1. 用 `Nginx` 对访问过快的请求做限速
2. 对持续异常的 IP 返回 `429`
3. 用 `Fail2ban` 读取日志，把反复触发异常的 IP 自动拉黑

它适合做基础防护，比如：

- 简单 `CC`
- 扫描型访问
- 短时间高频刷站

它不是专业 `WAF`，也不是高防，不负责拦截复杂注入攻击或大流量 `DDoS`。

---

## 使用前先看

运行这个脚本前，请先确认：

- 你已经安装好了 `QILNMP`
- 当前服务器用的是 `Nginx`
- 你是 `root` 用户

这个脚本只考虑 `Nginx`，不考虑 `Apache`、`Caddy`。

---

## 一分钟上手

### 第一步：进入脚本目录

```bash
cd qilnmp
```

如果你的 `qilnmp` 不在当前目录，就先进入你实际的安装目录。

### 第二步：执行安装

```bash
./security.sh --install
```

这个命令会自动完成下面这些事：

- 检测当前 `Nginx` 环境
- 检测 `Fail2ban`
- 如果系统里没有 `Fail2ban`，脚本会自动安装
- 写入 `Nginx` 基础防护规则
- 写入 `Fail2ban` 封禁规则
- 检查配置是否正常
- 重载 `Nginx` 和 `Fail2ban`

### 第三步：查看状态

```bash
./security.sh --status
```

你可以把这一步理解成“安装后自检”。

它会告诉你：

- 当前安全功能是不是已经启用
- 监控的是哪类日志
- `Fail2ban` 是否正常
- 哪些站点关闭了 `access_log`

---

## 安装完成后，实际会有什么效果

启用之后，服务器会多一层基础保护：

- 单个 IP 请求太快，会先被 `Nginx` 限制
- 如果同一个 IP 持续触发限制，会被 `Fail2ban` 自动封禁

所以它不是“看到异常马上永久拉黑”，而是两步：

1. 先限流
2. 再对持续异常的 IP 自动拉黑

这也是为什么它比较适合普通网站，而不是高对抗场景。

---

## 多站点服务器怎么生效

如果你的服务器上有多个站点，这个脚本也能一起保护。

它默认会读取：

```bash
/data/wwwlogs/*nginx.log
```

这意味着：

- 默认站点日志会参与检测
- 每个站点自己的 `nginx` 日志也会参与检测
- 同一个异常 IP 连续刷多个站点，也可能一起累计并被封禁

### 但有一个前提

如果某个站点写了：

```nginx
access_log off;
```

那么这个站点虽然还能吃到 `Nginx` 限速，但它的访问不会进入 `Fail2ban` 自动封禁统计。

所以建议你执行一次：

```bash
./security.sh --status
```

看看有没有站点关闭了访问日志。

---

## 最常用的 5 个命令

### 1. 安装并启用

```bash
./security.sh --install
```

适合第一次使用。

### 2. 查看当前状态

```bash
./security.sh --status
```

适合安装后检查、排查问题时使用。

### 3. 临时关闭

```bash
./security.sh --disable
```

适合：

- 怀疑误拦截时先暂停
- 正在排查接口访问问题
- 想先观察业务再决定是否继续开启

执行这个命令后：

- 本模块的限速和自动封禁会停用
- 但脚本生成的结构和记录会保留
- 后面还能重新开启

### 4. 重新开启

```bash
./security.sh --enable
```

适合之前关闭过，现在想重新开启。

### 5. 彻底移除

```bash
./security.sh --uninstall
```

适合：

- 不再使用这套安全脚本
- 想切换成别的方案
- 想回到未安装前状态

---

## 什么时候用 `--disable`，什么时候用 `--uninstall`

很多用户容易把这两个搞混。

### 用 `--disable`

表示“先停掉，但以后还可能再开”。

适合临时排查问题。

### 用 `--uninstall`

表示“我不要这个功能了，直接移除”。

适合你确认以后都不再使用这套方案。

如果你只是怀疑它影响了某个接口，优先用：

```bash
./security.sh --disable
```

不要一上来就卸载。

---

## 进阶：如何查看和管理被封禁的 IP (Fail2ban 操作)

因为脚本是通过源码编译安装的 `Fail2ban`，它的执行文件不在系统 `sudo` 的默认搜寻路径中，所以操作时**必须带上完整的绝对路径**。

### 1. 查看整体运行状态（有哪些监狱在运行）

```bash
sudo /usr/local/bin/fail2ban-client status
```

*这个命令会列出当前启用的所有“监狱 (Jail)”。通常会有防 CC 的 `qilnmp-nginx-cc` 监狱，也可能会有防 SSH 爆破的 `sshd` 监狱。*

### 2. 查看防 CC 监狱拦截了谁（查看具体的黑名单 IP）

```bash
sudo /usr/local/bin/fail2ban-client status qilnmp-nginx-cc
```

*执行后会清晰地展示：当前正在监控哪些日志文件、总共拦截过多少次、**现在被关在小黑屋里的有哪些具体的 IP**。*

如果想看 SSH 暴力破解的拦截情况：

```bash
sudo /usr/local/bin/fail2ban-client status sshd
```

### 3. 手动解封被误杀的 IP

如果自己测试时刷新太快，或者正常的访问 IP 被误封了，你可以用下面这个命令手动把它放出来（以解封 IP `1.2.3.4` 为例）：

```bash
sudo /usr/local/bin/fail2ban-client set qilnmp-nginx-cc unbanip 1.2.3.4
```

### 4. 实时滚动查看拦截日志

如果你想实时看着 Fail2ban 拦截坏人，可以跟踪它的日志文件：

```bash
sudo tail -f /var/log/fail2ban.log
```

---

## 网站防篡改与木马隔离（防篡改模块）

### 1. 为什么需要防篡改？

黑客攻击常见的三大恶劣手段：
1. **上传目录偷传木马**：利用程序漏洞偷偷把 `.php` 后门传到静态图片目录（如 `wp-content/uploads/`）；
2. **篡改核心入口**：在网站首页 `index.php` 注入跳转赌博、灰产的恶意暗链；
3. **窃取或篡改配置**：盗取 `wp-config.php` 或 `.env` 数据库凭据。

QILNMP 防篡改模块通过**“上传目录隔离 + 底层只读属性锁”**从根本上终结这三种危害。

### 2. 怎么开启防篡改？

直接执行 `./security.sh` 从菜单选择【4】，或者在命令行输入：

```bash
./security.sh --tamper-lock domain.com
```

### 3. 会影响我正常发文章、评论上传图片吗？

**完全不会！**
- 正常访客发文章、发表评论、上传配图、更换头像 **100% 畅通无阻**；
- 我们的防御逻辑是：**允许写入静态文件，但严禁在该目录执行任何脚本**。就算黑客偷传了木马，由于被 Nginx 阻断，木马根本运行不起来！

### 4. 我平时要在线安装插件或升级主题怎么办？

使用专为站长设计的**【临时维护模式】**：

```bash
# 临时解锁 15 分钟供后台更新，到期自动重新上锁
./security.sh --tamper-unlock domain.com 15
```

- 解锁后，你可以放心去 WordPress / CMS 后台在线装插件、换主题、在线升级程序；
- 15 分钟倒计时结束后，系统会在后台**自动重新上锁加固**，彻底解决了“维护完忘记重新开启”的安全后患！

### 5. 如何查看防篡改状态？

```bash
./security.sh --tamper-status
```

会以表格形式清晰展示各网站的上传隔离规则、核心文件锁定状态以及是否处于维护倒计时中。

### 6. 如何彻底关闭防篡改？

如果想彻底恢复为系统默认无防护的可写状态：

```bash
./security.sh --tamper-disable domain.com
```

---

## Web 安全管理面板（可选，默认关闭）

如果你更习惯用浏览器可视化管理（调整监控日志路径、设置敏感路径限速、查看或解封被拉黑 IP、管理防篡改与白名单），可以选择开启独立的安全管理面板；如果你习惯纯命令行，**直接跳过即可，系统不会开启任何额外端口或进程**。

### 1. 如何安装并开启

在交互菜单 `./security.sh` 中选择 **【7. Web 安全面板 (可选)】**，或者直接执行：

```bash
# 公网随机高位端口 + 随机安全入口 + HTTPS（小白推荐）
./security.sh --panel-install

# 也可以在安装安全脚本时一并启用：
./security.sh --install --with-panel

# 如果只想临时开启 60 分钟，改完规则后自动关闭面板端口（最推荐）：
./security.sh --panel-enable 60
```

安装完成后，终端会打印**一次性访问信息**，包含：
- **面板访问地址**：`https://服务器IP:随机端口/qsec_随机安全入口`
- **随机管理员账号与 16 位强密码**（仅本次显示一次，本地以 PBKDF2 加密哈希保存）

> 提示：如果使用公网模式，请在云服务器安全组放行终端提示的随机 TCP 端口；由于使用本地自签名 HTTPS 证书，首次打开浏览器时点击“高级 -> 继续前往”即可。

### 2. 高安全模式：仅本机 `127.0.0.1` 监听

如果你懂得使用 SSH 端口转发，不想在公网暴露任何面板端口：

```bash
./security.sh --panel-bind local
```

切换后仅允许本机访问，可通过终端提示的 `ssh -L` 隧道命令从自己电脑加密访问。随时可用 `--panel-bind public` 切回。

### 3. 面板自身防破解机制

- **隐身防扫描**：不访问精确的 `/qsec_xxx` 随机入口路径（包括直接访问 `/` 或 `/admin`），服务器一律返回空白 `404`，不泄露任何面板特征。
- **Fail2ban 联动自保护**：连续 5 次输错密码或恶意试探入口路径，不仅面板会锁死该 IP，还会直接触发 `qilnmp-panel-auth` 防火墙规则封禁攻击者 IP。
- **防误封保护**：登录后可在面板右上角点击**【放行当前IP】**，快速把自己加入白名单。

### 4. 忘记入口/密码、暂停或彻底卸载

```bash
./security.sh --panel-info        # 查看当前监听地址、端口与安全入口
./security.sh --panel-reset       # 重置随机安全入口路径并生成新密码
./security.sh --panel-disable     # 暂停面板端口（底层防 CC 与防篡改继续生效）
./security.sh --panel-uninstall   # 彻底卸载 Web 面板及面板证书/配置
```

---

## 用户最关心的几个问题

### 1. 这个脚本是不是只会自动拉黑 IP

不是。

它实际是两层：

- 第一层：`Nginx` 先限速
- 第二层：`Fail2ban` 再自动拉黑持续异常的 IP

### 2. 多个网站是不是要一个一个单独配置

通常不用。

只要这些站点的访问日志在 `/data/wwwlogs/` 下面，脚本就会一起监控。

### 3. 我以后想关闭，能不能关

可以。

直接执行：

```bash
./security.sh --disable
```

如果以后又想恢复：

```bash
./security.sh --enable
```

### 4. 这个脚本是不是 `WAF`

不是。

它是“基础安全防护”，不是完整 `WAF`。

它能做的是：

- 基础限流
- 自动封禁异常 IP

它不能代替：

- 云 `WAF`
- 专业高防
- 复杂攻击规则系统

---

## 建议这样使用

普通用户按这个顺序就行：

1. 进入 `qilnmp` 目录
2. 执行 `./security.sh --install`
3. 执行 `./security.sh --status`
4. 观察一段时间网站是否正常
5. 如果没有问题，就继续保持启用
6. 如果怀疑误拦截，就先 `./security.sh --disable`

---

## 常见问题

### 1. 执行时报错：必须用 root

这个脚本需要 `root` 权限运行。

请切换到 `root` 后再执行。

### 2. 启用后网站访问异常

先不要急着删配置，先执行：

```bash
./security.sh --disable
```

如果关闭后恢复正常，说明当前规则对你的业务偏严，可以后续再调整。

### 3. 前面挂了 CDN，还能直接用吗

**现在可以直接在安全脚本里一键配置！**

进入 `./security.sh` 主菜单选择 **【5. CDN 真实 IP 配置】**（或直接在命令行执行）：

- **整台服务器用同一个 CDN（全局模式）**：
  ```bash
  ./security.sh --realip-global cloudflare    # Cloudflare（自动写入并支持同步官方 IP 段）
  ./security.sh --realip-global edgeone       # 腾讯云 EdgeOne
  ./security.sh --realip-global aliyun        # 阿里云 CDN / ESA
  ./security.sh --realip-global custom --realip-header X-Forwarded-For --realip-ips 1.2.3.4,10.0.0.0/8
  ```
- **同一台服务器不同站点用不同 CDN / 直连混用（单站独立模式）**：
  ```bash
  ./security.sh --realip-site site1.com cloudflare
  ./security.sh --realip-site site2.com edgeone
  ./security.sh --realip-site site3.com direct   # 某站不走 CDN，单独覆盖为直连
  ```
- **CDN 下自动拉黑如何生效**：
  - 启用 CDN 真实 IP 后，Nginx 访问日志、PHP `$_SERVER['REMOTE_ADDR']` 和限流都会自动恢复为访客真实 IP；
  - 同时，开启防 CC 后脚本会自动启用 **Nginx 7 层黑名单封禁 + 系统防火墙双层联动**，保证即使流量经过 CDN 中转，恶意真实 IP 也能在源站 Nginx 层被真正拦截。

### 4. 会误封百度、谷歌、豆包等搜索和 AI 爬虫吗

不会轻易封禁。Fail2ban 过滤规则默认已跳过主流搜索引擎及正规 AI 爬虫的 `User-Agent`：

- **传统搜索**：Google（`Googlebot` 等）、Bing（`bingbot`）、百度（`Baiduspider`）、360（`360Spider`）、搜狗（`Sogou ... spider`）、UC/神马（`YisouSpider`）、字节跳动（`Bytespider`）
- **AI 爬虫**：OpenAI（`GPTBot` / `OAI-SearchBot` / `ChatGPT-User`）、Claude（`ClaudeBot` / `Claude-SearchBot` / `Claude-User`）、豆包（`Doubaobot`）、阿里千问（`QwenBot` / `TongyiBot` / `AliyunBot`）、DeepSeek（`DeepSeekBot`）

说明：以上爬虫即使抓取过快触发 Nginx `429` 限速（提示降速），也不会被 Fail2ban 拉黑；且正则只匹配日志末尾的 `User-Agent` 字段，不会通过 URL 或 Referer 误匹配绕过，同时零额外进程和 DNS 开销。

### 5. 这个脚本能防大流量攻击吗

不能。

它只能做基础防护。

如果你的网站面向公网，访问量大、风险高，建议配合：

- CDN
- 云防火墙
- 高防
- 专业 `WAF`

---

## 最后记住这几条就够了

首次启用：

```bash
cd qilnmp
./security.sh --install
./security.sh --status
```

临时关闭：

```bash
./security.sh --disable
```

重新开启：

```bash
./security.sh --enable
```

彻底移除：

```bash
./security.sh --uninstall
```
