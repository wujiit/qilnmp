(() => {
  "use strict";

  const state = {
    csrfToken: "",
    clientIp: "",
    statusData: null,
    activeTab: "overview",
    logDebounceTimer: null,
    banPage: 1,
    banPageSize: 20,
    banQuery: "",
    banDebounceTimer: null,
    ipGeoCache: {},
    modalIp: "",
    modalJail: "",
  };

  function $(id) {
    return document.getElementById(id);
  }

  function el(tag, attrs, text) {
    const node = document.createElement(tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (k === "className") {
          node.className = v;
        } else {
          node.setAttribute(k, v);
        }
      }
    }
    if (text !== undefined && text !== null) {
      node.textContent = String(text);
    }
    return node;
  }

  function toast(msg, kind = "ok") {
    const wrap = $("toast-wrap");
    if (!wrap) return;
    const item = el("div", { className: `toast ${kind === "err" ? "toast-err" : "toast-ok"}` }, msg);
    wrap.appendChild(item);
    window.setTimeout(() => {
      item.style.opacity = "0";
      window.setTimeout(() => item.remove(), 220);
    }, 3400);
  }

  async function withBusy(btn, busyLabel, task) {
    if (!btn) return task();
    const prevText = btn.textContent;
    btn.disabled = true;
    btn.textContent = busyLabel;
    try {
      return await task();
    } finally {
      btn.disabled = false;
      btn.textContent = prevText;
    }
  }

  async function apiFetch(url, options = {}) {
    const opts = {
      method: options.method || "GET",
      credentials: "same-origin",
      headers: Object.assign({}, options.headers || {}),
    };
    if (options.body !== undefined) {
      opts.headers["Content-Type"] = "application/json";
      opts.body = JSON.stringify(options.body);
    }
    if (opts.method !== "GET" && state.csrfToken) {
      opts.headers["X-CSRF-Token"] = state.csrfToken;
    }

    const resp = await fetch(url, opts);
    let payload = null;
    try {
      payload = await resp.json();
    } catch (_e) {
      throw new Error(`服务器响应异常 (HTTP ${resp.status})`);
    }
    if (resp.status === 401 && url !== "api/login") {
      showLogin();
      throw new Error(payload?.msg || "登录已过期，请重新登录");
    }
    if (!resp.ok || !payload || payload.code !== 0) {
      throw new Error(payload?.msg || `请求失败 (HTTP ${resp.status})`);
    }
    return payload.data;
  }

  function showLogin() {
    state.csrfToken = "";
    state.modalIp = "";
    state.modalJail = "";
    $("ip-detail-modal")?.classList.add("hidden");
    $("jail-detail-modal")?.classList.add("hidden");
    const loginView = $("login-view");
    const appView = $("app-view");
    if (loginView) loginView.classList.remove("hidden");
    if (appView) appView.classList.add("hidden");
  }

  function showApp() {
    const loginView = $("login-view");
    const appView = $("app-view");
    if (loginView) loginView.classList.add("hidden");
    if (appView) appView.classList.remove("hidden");
  }

  function switchTab(tabName) {
    state.activeTab = tabName;
    document.querySelectorAll(".tab-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.tab === tabName);
    });
    document.querySelectorAll(".tab-pane").forEach((pane) => {
      pane.classList.toggle("hidden", pane.id !== `tab-${tabName}`);
    });
    if (tabName === "logs") {
      loadLogs();
    }
  }

  function renderOverview(data) {
    const cc = data.cc || {};
    const ccEnabled = cc.status === "enabled";
    const topBadge = $("top-cc-badge");
    if (topBadge) {
      topBadge.className = `badge ${ccEnabled ? "badge-success" : "badge-warn"}`;
      topBadge.textContent = ccEnabled ? "防 CC 运行中" : "防 CC 已暂停";
    }

    const ovCc = $("ov-cc-status");
    if (ovCc) {
      ovCc.textContent = ccEnabled ? "已开启" : "未启用";
      ovCc.className = ccEnabled ? "badge badge-success" : "badge badge-warn";
    }
    const ovCcMeta = $("ov-cc-meta");
    if (ovCcMeta) {
      const f2b = cc.fail2ban_service || "unknown";
      ovCcMeta.textContent = `封禁模式: ${cc.ban_mode || "auto"} | Fail2ban: ${f2b}`;
    }

    const toggleBtn = $("btn-toggle-cc");
    if (toggleBtn) {
      toggleBtn.textContent = ccEnabled ? "暂停防 CC" : "开启防 CC";
      toggleBtn.className = ccEnabled ? "btn btn-warn" : "btn btn-primary";
    }

    const mergedBans = cc.banned_ips?.merged || [];
    if ($("ov-ban-count")) $("ov-ban-count").textContent = String(mergedBans.length);

    const sites = data.tamper?.sites || [];
    const protectedCnt = sites.filter((s) => s.nginx_isolation && s.core_locked).length;
    if ($("ov-tamper-count")) $("ov-tamper-count").textContent = `${protectedCnt} / ${sites.length}`;

    const realipGlobal = data.realip?.global || {};
    const realipSites = data.realip?.sites || [];
    const ovRealip = $("ov-realip-status");
    const ovRealipMeta = $("ov-realip-meta");
    if (ovRealip) {
      const active = Boolean(realipGlobal.enabled || realipSites.some((s) => s.mode === "enabled"));
      ovRealip.textContent = active ? "已配置" : "直连模式";
      ovRealip.className = active ? "badge badge-success" : "badge";
    }
    if (ovRealipMeta) {
      ovRealipMeta.textContent = realipGlobal.enabled
        ? `全局: ${realipGlobal.provider} (${realipGlobal.header})`
        : `独立站点规则: ${realipSites.length} 个`;
    }

    const warnBox = $("ov-accesslog-warn");
    const offSites = cc.access_log_off_sites || [];
    if (warnBox) {
      if (offSites.length > 0) {
        warnBox.classList.remove("hidden");
        warnBox.textContent = `注意：以下站点配置了 access_log off;，不会参与 Fail2ban 自动拉黑统计：${offSites.join(", ")}`;
      } else {
        warnBox.classList.add("hidden");
      }
    }

    const waf = data.waf || {};
    const ovWaf = $("ov-waf-badge");
    if (ovWaf) {
      if (!waf.enabled) {
        ovWaf.className = "badge";
        ovWaf.textContent = "轻量 WAF: 未启用";
      } else if (waf.mode === "block") {
        ovWaf.className = "badge badge-success";
        ovWaf.textContent = `轻量 WAF: 拦截中 (记录 ${waf.hit_count || 0} 条)`;
      } else {
        ovWaf.className = "badge badge-warn";
        ovWaf.textContent = `轻量 WAF: 观察中 (命中 ${waf.hit_count || 0} 条)`;
      }
    }

    renderResources(data.resources || {});
  }

  function fmtBytes(bytes) {
    const val = Number(bytes || 0);
    if (!Number.isFinite(val) || val <= 0) return "0 MB";
    const gb = val / (1024 * 1024 * 1024);
    if (gb >= 1) return `${gb.toFixed(gb >= 100 ? 1 : 2)} GB`;
    const mb = val / (1024 * 1024);
    return `${mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)} MB`;
  }

  function fmtUptime(sec) {
    const s = Math.max(0, Number(sec || 0));
    if (!s) return "";
    const days = Math.floor(s / 86400);
    const hours = Math.floor((s % 86400) / 3600);
    const mins = Math.floor((s % 3600) / 60);
    if (days > 0) return `已运行 ${days}天 ${hours}小时`;
    if (hours > 0) return `已运行 ${hours}小时 ${mins}分`;
    return `已运行 ${mins}分钟`;
  }

  function setBarProgress(barEl, pct) {
    if (!barEl) return;
    const p = Math.max(0, Math.min(100, Number(pct || 0)));
    barEl.style.width = `${p}%`;
    barEl.className = "res-bar-fill";
    if (p >= 85) barEl.classList.add("danger");
    else if (p >= 70) barEl.classList.add("warn");
  }

  function renderResources(res) {
    const upBadge = $("res-uptime-badge");
    if (upBadge) {
      if (!res || !res.supported) {
        upBadge.textContent = "系统指标不可用";
      } else {
        const upTxt = fmtUptime(res.uptime_sec);
        upBadge.textContent = upTxt ? `${upTxt} · ${res.collected_at || ""}` : `采集: ${res.collected_at || "-"}`;
      }
    }

    const mem = res?.memory || {};
    const memPct = Number(mem.used_pct || 0);
    if ($("res-mem-pct")) $("res-mem-pct").textContent = mem.total_bytes ? `${memPct.toFixed(1)}%` : "-";
    if ($("res-mem-val")) {
      $("res-mem-val").textContent = mem.total_bytes ? `${fmtBytes(mem.used_bytes)} / ${fmtBytes(mem.total_bytes)}` : "-";
    }
    setBarProgress($("res-mem-bar"), memPct);
    if ($("res-mem-meta")) {
      if (mem.total_bytes) {
        const swapNote = mem.swap_total_bytes > 0 ? ` · Swap 已用 ${fmtBytes(mem.swap_used_bytes)}` : "";
        $("res-mem-meta").textContent = `可用 ${fmtBytes(mem.avail_bytes)}${swapNote}`;
      } else {
        $("res-mem-meta").textContent = "-";
      }
    }

    const load = res?.load || {};
    const cores = Math.max(1, Number(res?.cpu_cores || 1));
    const l1 = Number(load.l1 ?? 0);
    if ($("res-load-val")) $("res-load-val").textContent = res?.supported ? l1.toFixed(2) : "-";
    const loadBadge = $("res-load-badge");
    if (loadBadge) {
      if (!res?.supported) {
        loadBadge.className = "badge";
        loadBadge.textContent = "-";
      } else if (l1 >= cores * 1.2) {
        loadBadge.className = "badge badge-danger";
        loadBadge.textContent = "负载偏高";
      } else if (l1 >= cores * 0.75) {
        loadBadge.className = "badge badge-warn";
        loadBadge.textContent = "中等负载";
      } else {
        loadBadge.className = "badge badge-success";
        loadBadge.textContent = "运行轻松";
      }
    }
    if ($("res-load-meta")) {
      $("res-load-meta").textContent = res?.supported
        ? `1/5/15分: ${Number(load.l1 ?? 0).toFixed(2)} / ${Number(load.l5 ?? 0).toFixed(2)} / ${Number(load.l15 ?? 0).toFixed(2)}（${cores} 核）`
        : "-";
    }

    const disk = res?.disk || {};
    const diskPct = Number(disk.used_pct || 0);
    if ($("res-disk-pct")) $("res-disk-pct").textContent = disk.total_bytes ? `${diskPct.toFixed(1)}%` : "-";
    if ($("res-disk-val")) {
      $("res-disk-val").textContent = disk.total_bytes ? `${fmtBytes(disk.used_bytes)} / ${fmtBytes(disk.total_bytes)}` : "-";
    }
    setBarProgress($("res-disk-bar"), diskPct);
    if ($("res-disk-meta")) {
      $("res-disk-meta").textContent = disk.total_bytes
        ? `剩余 ${fmtBytes(disk.avail_bytes)}（挂载目录: ${disk.path || "/"}）`
        : "-";
    }

    const procs = res?.processes || {};
    const ngx = procs.nginx || { count: 0, rss_bytes: 0 };
    const php = procs.php_fpm || { count: 0, rss_bytes: 0 };
    const mysqld = procs.mysql || { count: 0, rss_bytes: 0 };
    const f2b = procs.fail2ban || { count: 0, rss_bytes: 0 };
    const totalProcBytes =
      Number(ngx.rss_bytes || 0) +
      Number(php.rss_bytes || 0) +
      Number(mysqld.rss_bytes || 0) +
      Number(f2b.rss_bytes || 0);
    if ($("res-proc-val")) {
      $("res-proc-val").textContent = res?.supported ? fmtBytes(totalProcBytes) : "-";
    }
    const procMeta = $("res-proc-meta");
    if (procMeta) {
      procMeta.textContent = "";
      if (!res?.supported) {
        procMeta.textContent = "-";
      } else {
        procMeta.appendChild(
          el("div", null, `Nginx (${ngx.count || 0}): ${fmtBytes(ngx.rss_bytes)} · PHP-FPM (${php.count || 0}): ${fmtBytes(php.rss_bytes)}`)
        );
        procMeta.appendChild(
          el("div", { style: "margin-top: 2px;" }, `MySQL (${mysqld.count || 0}): ${fmtBytes(mysqld.rss_bytes)} · Fail2ban: ${fmtBytes(f2b.rss_bytes)}`)
        );
      }
    }

    renderHotspotLogSelector();
  }

  function renderHotspotLogSelector() {
    const sel = $("hotspot-log-select");
    if (!sel) return;
    const prev = sel.value;
    const avail = (state.statusData?.available_logs || []).filter((p) => p && !p.endsWith("qilnmp_waf.log"));
    sel.textContent = "";
    if (avail.length === 0) {
      sel.appendChild(el("option", { value: "" }, "未检测到站点访问日志"));
      return;
    }
    avail.forEach((lp) => {
      sel.appendChild(el("option", { value: lp }, lp));
    });
    if (prev && avail.includes(prev)) sel.value = prev;
  }

  function renderHotspotsResult(res) {
    const wrap = $("hotspot-result");
    const sumEl = $("hotspot-summary-text");
    const pillsEl = $("hotspot-status-pills");
    const ipsBody = $("hotspot-ips-tbody");
    const urisBody = $("hotspot-uris-tbody");
    const uasBody = $("hotspot-uas-tbody");
    if (!wrap || !res) return;

    wrap.classList.remove("hidden");
    if (sumEl) {
      const span = res.first_time && res.last_time ? ` | 时间段: ${res.first_time} ~ ${res.last_time}` : "";
      sumEl.textContent = `日志: ${res.log_path} | 解析请求 ${res.parsed_requests || 0} / 抽样 ${res.scanned_lines || 0} 行${span}`;
    }

    if (pillsEl) {
      pillsEl.textContent = "";
      const sb = res.status_buckets || {};
      const items = [
        ["2xx 正常", sb["2xx"] || 0, "badge-success"],
        ["3xx 跳转", sb["3xx"] || 0, "badge"],
        ["403 拦截", sb["403"] || 0, (sb["403"] || 0) > 0 ? "badge-warn" : "badge"],
        ["404 泛扫", sb["404"] || 0, (sb["404"] || 0) > 20 ? "badge-warn" : "badge"],
        ["429 限速", sb["429"] || 0, (sb["429"] || 0) > 0 ? "badge-warn" : "badge"],
        ["5xx 错误", sb["5xx"] || 0, (sb["5xx"] || 0) > 0 ? "badge-danger" : "badge"],
      ];
      items.forEach(([label, count, cls]) => {
        pillsEl.appendChild(el("span", { className: `badge ${cls} num` }, `${label}: ${count}`));
      });
    }

    if (ipsBody) {
      ipsBody.textContent = "";
      const topIps = res.top_ips || [];
      if (topIps.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "3" });
        td.appendChild(el("div", { className: "empty-state" }, "暂无请求记录"));
        tr.appendChild(td);
        ipsBody.appendChild(tr);
      } else {
        topIps.forEach((row) => {
          const tr = el("tr");
          const tdIp = el("td");
          tdIp.appendChild(el("div", { className: "mono" }, row.ip));
          tdIp.appendChild(el("div", { className: "field-hint" }, `主要状态: ${row.top_status} · ${fmtBytes(row.bytes)}`));
          tr.appendChild(tdIp);

          const tdCnt = el("td", { className: "num" }, `${row.count} 次 (${row.error_count || 0} 异常)`);
          tr.appendChild(tdCnt);

          const tdOp = el("td");
          const banBtn = el("button", { type: "button", className: "btn btn-sm btn-danger" }, "拉黑");
          banBtn.addEventListener("click", async () => {
            if (!window.confirm(`确认手动封禁 IP ${row.ip}？`)) return;
            try {
              await withBusy(banBtn, "封禁中", async () => {
                await apiFetch("api/ips/ban", { method: "POST", body: { ip: row.ip } });
              });
              toast(`已封禁 ${row.ip}`);
              await refreshStatus();
            } catch (err) {
              toast(err.message, "err");
            }
          });
          tdOp.appendChild(banBtn);
          tr.appendChild(tdOp);
          ipsBody.appendChild(tr);
        });
      }
    }

    if (urisBody) {
      urisBody.textContent = "";
      const topUris = res.top_uris || [];
      if (topUris.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "3" });
        td.appendChild(el("div", { className: "empty-state" }, "暂无路径记录"));
        tr.appendChild(td);
        urisBody.appendChild(tr);
      } else {
        topUris.forEach((row) => {
          const tr = el("tr");
          const tdU = el("td");
          tdU.appendChild(el("span", { className: "mono" }, row.uri));
          if (row.dynamic) {
            tdU.appendChild(el("span", { className: "badge badge-warn", style: "margin-left: 6px;" }, "动态接口"));
          }
          tr.appendChild(tdU);
          tr.appendChild(el("td", { className: "num" }, `${row.count} 次`));

          const tdOp = el("td");
          const ruleBtn = el("button", { type: "button", className: "btn btn-sm" }, "建规则");
          ruleBtn.addEventListener("click", () => {
            const safeUri = row.uri && row.uri.startsWith("/") ? row.uri : "/";
            const slug = safeUri.replace(/[^a-z0-9]+/gi, "-").replace(/^-+|-+$/g, "").toLowerCase().slice(0, 20) || "hot-uri";
            fillRuleForm({
              id: `hot-${slug}`.slice(0, 30),
              name: `热点接口防护 (${safeUri.slice(0, 20)})`,
              method: "ALL",
              paths: safeUri,
              status: "ANY",
              logpath: res.log_path || "/data/wwwlogs/*nginx.log",
              findtime: 60,
              maxretry: 30,
              bantime: 3600,
              ban_mode: "auto",
              ignore_bots: true,
              enabled: true,
            });
            switchTab("rules");
            window.scrollTo({ top: 0, behavior: "smooth" });
            toast(`已带入路径 ${safeUri}，按需调整阈值后保存`);
          });
          tdOp.appendChild(ruleBtn);
          tr.appendChild(tdOp);
          urisBody.appendChild(tr);
        });
      }
    }

    if (uasBody) {
      uasBody.textContent = "";
      const topUas = res.top_uas || [];
      if (topUas.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "2" });
        td.appendChild(el("div", { className: "empty-state" }, "暂无 UA 记录"));
        tr.appendChild(td);
        uasBody.appendChild(tr);
      } else {
        topUas.forEach((row) => {
          const tr = el("tr");
          tr.appendChild(el("td", { className: "mono" }, row.ua));
          tr.appendChild(el("td", { className: "num" }, `${row.count} 次`));
          uasBody.appendChild(tr);
        });
      }
    }
  }

  function renderLogChips(wrapEl, inputEl, availLogs) {
    if (!wrapEl || !inputEl) return;
    wrapEl.textContent = "";
    const candidates = ["/data/wwwlogs/*nginx.log", ...(availLogs || [])];
    const uniqueLogs = Array.from(new Set(candidates));
    uniqueLogs.forEach((logFile) => {
      const b = el("button", { type: "button", className: "btn btn-sm mono" }, logFile);
      b.addEventListener("click", () => {
        if (logFile.includes("*")) {
          inputEl.value = logFile;
          return;
        }
        const cur = inputEl.value.trim();
        const parts = cur ? cur.split(/\s+/).filter(Boolean) : [];
        if (parts.length === 1 && parts[0].includes("*")) {
          inputEl.value = logFile;
        } else if (!parts.includes(logFile)) {
          parts.push(logFile);
          inputEl.value = parts.join(" ");
        }
      });
      wrapEl.appendChild(b);
    });
  }

  function renderCcForm(data) {
    const s = data.cc?.settings || {};
    if ($("cc-logpath")) $("cc-logpath").value = s.logpath || "/data/wwwlogs/*nginx.log";
    if ($("cc-rate")) $("cc-rate").value = s.rate || "15r/s";
    if ($("cc-burst")) $("cc-burst").value = String(s.burst ?? 30);
    if ($("cc-conn")) $("cc-conn").value = String(s.conn ?? 30);
    if ($("cc-findtime")) $("cc-findtime").value = String(s.findtime ?? 60);
    if ($("cc-maxretry")) $("cc-maxretry").value = String(s.maxretry ?? 20);
    if ($("cc-bantime")) $("cc-bantime").value = String(s.bantime ?? 3600);
    if ($("cc-sensitive-paths")) $("cc-sensitive-paths").value = (s.sensitive_paths || []).join(",");
    if ($("cc-sensitive-rate")) $("cc-sensitive-rate").value = s.sensitive_rate || "3r/s";
    if ($("cc-sensitive-burst")) $("cc-sensitive-burst").value = String(s.sensitive_burst ?? 5);

    renderLogChips($("cc-avail-logs"), $("cc-logpath"), data.available_logs);
  }

  function fillRuleForm(rule) {
    if ($("rule-id")) $("rule-id").value = rule.id || "";
    if ($("rule-name")) $("rule-name").value = rule.name || "";
    if ($("rule-method")) $("rule-method").value = rule.method || "ALL";
    if ($("rule-paths")) $("rule-paths").value = Array.isArray(rule.paths) ? rule.paths.join(",") : (rule.paths || "");
    if ($("rule-status")) $("rule-status").value = rule.status || "ANY";
    if ($("rule-logpath")) $("rule-logpath").value = rule.logpath || "/data/wwwlogs/*nginx.log";
    if ($("rule-findtime")) $("rule-findtime").value = String(rule.findtime ?? 60);
    if ($("rule-maxretry")) $("rule-maxretry").value = String(rule.maxretry ?? 5);
    if ($("rule-bantime")) $("rule-bantime").value = String(rule.bantime ?? 3600);
    if ($("rule-ban-mode")) $("rule-ban-mode").value = rule.ban_mode || "auto";
    if ($("rule-ignore-bots")) $("rule-ignore-bots").value = rule.ignore_bots === false ? "0" : "1";
    if ($("rule-enabled")) $("rule-enabled").value = rule.enabled === false ? "0" : "1";
  }

  function renderCustomRules(data) {
    renderLogChips($("rule-avail-logs"), $("rule-logpath"), data.available_logs);
    if ($("rule-logpath") && !$("rule-logpath").value.trim()) {
      $("rule-logpath").value = data.cc?.settings?.logpath || "/data/wwwlogs/*nginx.log";
    }

    const rules = data.custom_rules || [];
    const tbody = $("custom-rules-tbody");
    if (!tbody) return;
    tbody.textContent = "";

    if (rules.length === 0) {
      const tr = el("tr");
      const td = el("td", { colspan: "6" });
      td.appendChild(el("div", { className: "empty-state" }, "暂无自定义规则，可使用上方一键模板或自定义路径创建。"));
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }

    rules.forEach((rule) => {
      const tr = el("tr");

      const tdId = el("td");
      tdId.appendChild(el("div", { className: "mono" }, rule.id));
      tdId.appendChild(el("div", { className: "field-hint", style: "margin-top: 2px;" }, rule.name));
      tr.appendChild(tdId);

      tr.appendChild(el("td", { className: "mono" }, rule.logpath));

      const tdCond = el("td");
      tdCond.appendChild(el("div", { className: "mono" }, `${rule.method} | 状态码: ${rule.status}`));
      const pathDisplay = !rule.paths || rule.paths.length === 0 || (rule.paths.length === 1 && rule.paths[0] === "*")
        ? "全站任意路径 (*)"
        : rule.paths.join(", ");
      tdCond.appendChild(el("div", { className: "mono field-hint", style: "margin-top: 2px;" }, pathDisplay));
      tr.appendChild(tdCond);

      const banTxt = rule.bantime === -1 ? "永久" : `${rule.bantime}秒`;
      tr.appendChild(el("td", { className: "num" }, `${rule.findtime}秒内 ${rule.maxretry}次 / 封 ${banTxt}`));

      const tdSt = el("td");
      tdSt.appendChild(
        el(
          "span",
          { className: `badge ${rule.enabled ? "badge-success" : "badge-warn"}` },
          rule.enabled ? `运行中 (${rule.banned_count || 0})` : "已暂停"
        )
      );
      tr.appendChild(tdSt);

      const tdOps = el("td");
      const opWrap = el("div", { className: "actions-cell" });

      const btnEdit = el("button", { type: "button", className: "btn btn-sm" }, "编辑");
      btnEdit.addEventListener("click", () => {
        fillRuleForm(rule);
        window.scrollTo({ top: 0, behavior: "smooth" });
      });
      opWrap.appendChild(btnEdit);

      const nextEnable = !rule.enabled;
      const btnToggle = el(
        "button",
        { type: "button", className: `btn btn-sm ${nextEnable ? "btn-primary" : "btn-warn"}` },
        nextEnable ? "启用" : "暂停"
      );
      btnToggle.addEventListener("click", async () => {
        try {
          await withBusy(btnToggle, "处理中", async () => {
            await apiFetch("api/rules/toggle", { method: "POST", body: { id: rule.id, enabled: nextEnable } });
          });
          toast(`规则 ${rule.id} ${nextEnable ? "已启用" : "已暂停"}`);
          await refreshStatus();
        } catch (err) {
          toast(err.message, "err");
        }
      });
      opWrap.appendChild(btnToggle);

      const btnDel = el("button", { type: "button", className: "btn btn-sm btn-danger" }, "删除");
      btnDel.addEventListener("click", async () => {
        if (!window.confirm(`确认删除自定义规则 [${rule.id}] 及其 Fail2ban 配置？`)) return;
        try {
          await withBusy(btnDel, "删除中", async () => {
            await apiFetch("api/rules/delete", { method: "POST", body: { id: rule.id } });
          });
          toast(`规则 ${rule.id} 已删除`);
          await refreshStatus();
        } catch (err) {
          toast(err.message, "err");
        }
      });
      opWrap.appendChild(btnDel);

      tdOps.appendChild(opWrap);
      tr.appendChild(tdOps);
      tbody.appendChild(tr);
    });
  }

  function renderSystemF2bJails(data) {
    const jails = data.system_f2b_jails || [];
    const badge = $("system-f2b-badge");
    if (badge) badge.textContent = `共 ${jails.length} 条`;

    const tbody = $("system-f2b-tbody");
    if (!tbody) return;
    tbody.textContent = "";

    if (jails.length === 0) {
      const tr = el("tr");
      const td = el("td", { colspan: "6" });
      td.appendChild(el("div", { className: "empty-state" }, "未检测到活跃或已配置的 Fail2ban Jail 规则。"));
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }

    jails.forEach((j) => {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, j.name));

      const tdSrc = el("td");
      const srcLabel = j.managed_by === "external"
        ? "外部脚本 / 系统规则"
        : j.managed_by === "qilnmp-core"
          ? "QILNMP 内置模块"
          : "QILNMP 自定义规则";
      const srcCls = j.managed_by === "external" ? "badge badge-warn" : "badge";
      tdSrc.appendChild(el("span", { className: srcCls }, srcLabel));
      if (j.source_file) {
        tdSrc.appendChild(el("div", { className: "mono field-hint", style: "margin-top: 3px;" }, j.source_file));
      }
      tr.appendChild(tdSrc);

      const tdFilter = el("td");
      tdFilter.appendChild(el("div", { className: "mono" }, `filter: ${j.filter || j.name}`));
      if (j.logpath) {
        tdFilter.appendChild(el("div", { className: "mono field-hint", style: "margin-top: 2px;" }, j.logpath));
      }
      tr.appendChild(tdFilter);

      const btLabel = j.bantime === "-1" ? "永久" : (j.bantime ? `${j.bantime}秒` : "默认");
      const threshTxt = `${j.findtime || "-"}秒 / ${j.maxretry || "-"}次 / 封 ${btLabel}`;
      tr.appendChild(el("td", { className: "num" }, threshTxt));

      const tdSt = el("td");
      tdSt.appendChild(
        el(
          "span",
          { className: `badge ${j.active ? "badge-success" : "badge-warn"}` },
          j.active ? `运行中 (${j.banned_count || 0})` : "未启用"
        )
      );
      tr.appendChild(tdSt);

      const tdOp = el("td");
      const btn = el("button", { type: "button", className: "btn btn-sm" }, "查看规则与正则");
      btn.addEventListener("click", () => openJailDetailModal(j.name));
      tdOp.appendChild(btn);
      tr.appendChild(tdOp);

      tbody.appendChild(tr);
    });
  }

  function renderTamperAndRealip(data) {
    const dirs = data.tamper?.protect_dirs || [];
    if ($("tamper-dirs-input")) $("tamper-dirs-input").value = dirs.join(",");

    const tbody = $("tamper-sites-tbody");
    const sites = data.tamper?.sites || [];
    if (tbody) {
      tbody.textContent = "";
      if (sites.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "6" });
        td.appendChild(el("div", { className: "empty-state" }, "暂未检测到 Nginx 虚拟主机站点，请先使用 ./vhost.sh 创建网站。"));
        tr.appendChild(td);
        tbody.appendChild(tr);
      } else {
        sites.forEach((site) => {
          const tr = el("tr");
          tr.appendChild(el("td", { className: "mono" }, site.domain));
          tr.appendChild(el("td", { className: "mono" }, site.webroot || "(反向代理 / 无本地目录)"));

          const tdIso = el("td");
          tdIso.appendChild(
            el("span", { className: `badge ${site.nginx_isolation ? "badge-success" : ""}` }, site.nginx_isolation ? "已隔离(403)" : "未开启")
          );
          tr.appendChild(tdIso);

          const tdLock = el("td");
          if (!site.webroot) {
            tdLock.appendChild(el("span", { className: "badge" }, "无本地目录"));
          } else {
            tdLock.appendChild(
              el("span", { className: `badge ${site.core_locked ? "badge-success" : ""}` }, site.core_locked ? "已锁定(+i)" : "未锁定")
            );
          }
          tr.appendChild(tdLock);

          const tdMaint = el("td");
          if (site.maintenance_active) {
            const mins = Math.max(1, Math.ceil((site.maintenance_remain_sec || 60) / 60));
            tdMaint.appendChild(el("span", { className: "badge badge-warn" }, `维护中(余${mins}分)`));
          } else {
            tdMaint.appendChild(el("span", { className: "badge" }, "正常"));
          }
          tr.appendChild(tdMaint);

          const tdOps = el("td");
          const opWrap = el("div", { className: "actions-cell" });

          const btnLock = el("button", { type: "button", className: "btn btn-sm btn-primary" }, "开启加固");
          btnLock.addEventListener("click", () => handleTamperAction(btnLock, site.domain, "lock"));
          opWrap.appendChild(btnLock);

          const btnUnlock = el("button", { type: "button", className: "btn btn-sm btn-warn" }, "维护15分");
          btnUnlock.addEventListener("click", () => handleTamperAction(btnUnlock, site.domain, "unlock", 15));
          opWrap.appendChild(btnUnlock);

          const btnOff = el("button", { type: "button", className: "btn btn-sm" }, "关闭保护");
          btnOff.addEventListener("click", () => handleTamperAction(btnOff, site.domain, "disable"));
          opWrap.appendChild(btnOff);

          tdOps.appendChild(opWrap);
          tr.appendChild(tdOps);
          tbody.appendChild(tr);
        });
      }
    }

    const scopeSel = $("realip-scope");
    if (scopeSel) {
      const prev = scopeSel.value || "global";
      scopeSel.textContent = "";
      scopeSel.appendChild(el("option", { value: "global" }, "全站全局生效 (nginx.conf)"));
      sites.forEach((s) => {
        scopeSel.appendChild(el("option", { value: s.domain }, `单站独立: ${s.domain}`));
      });
      if (Array.from(scopeSel.options).some((o) => o.value === prev)) {
        scopeSel.value = prev;
      }
    }

    const cdnTbody = $("cdn-only-tbody");
    if (cdnTbody) {
      cdnTbody.textContent = "";
      if (sites.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "4" });
        td.appendChild(el("div", { className: "empty-state" }, "暂未检测到 Nginx 虚拟主机站点。"));
        tr.appendChild(td);
        cdnTbody.appendChild(tr);
      } else {
        sites.forEach((site) => {
          const tr = el("tr");
          tr.appendChild(el("td", { className: "mono" }, site.domain));

          const tdCap = el("td");
          tdCap.appendChild(
            el(
              "span",
              { className: `badge ${site.cdn_only_capable ? "badge-success" : ""}` },
              site.cdn_only_capable ? "已配可信 CDN 网段" : "未配具体网段 (直连/通配)"
            )
          );
          tr.appendChild(tdCap);

          const tdState = el("td");
          tdState.appendChild(
            el(
              "span",
              { className: `badge ${site.cdn_only ? "badge-success" : ""}` },
              site.cdn_only ? "已锁定仅 CDN 回源" : "未锁定"
            )
          );
          tr.appendChild(tdState);

          const tdOp = el("td");
          const nextEnable = !site.cdn_only;
          const btn = el(
            "button",
            { type: "button", className: `btn btn-sm ${nextEnable ? "btn-primary" : "btn-warn"}` },
            nextEnable ? "开启仅 CDN 回源" : "解除回源锁定"
          );
          if (nextEnable && !site.cdn_only_capable) {
            btn.disabled = true;
            btn.title = "请先在上方为此站点或全局配置 Cloudflare 或具体回源 IP 网段";
          }
          btn.addEventListener("click", async () => {
            if (nextEnable && !window.confirm(`确认开启 [${site.domain}] 仅允许 CDN 回源锁定？开启后所有绕过 CDN 直连服务器 IP 访问该域名的请求将返回 403。`)) {
              return;
            }
            try {
              await withBusy(btn, "处理中", async () => {
                await apiFetch("api/realip/cdn-only", { method: "POST", body: { domain: site.domain, enabled: nextEnable } });
              });
              toast(`站点 [${site.domain}] ${nextEnable ? "已锁定仅 CDN 回源" : "已解除回源锁定"}`);
              await refreshStatus();
            } catch (err) {
              toast(err.message, "err");
            }
          });
          tdOp.appendChild(btn);
          tr.appendChild(tdOp);
          cdnTbody.appendChild(tr);
        });
      }
    }

    const wsSel = $("webshell-site-select");
    if (wsSel) {
      const prev = wsSel.value;
      wsSel.textContent = "";
      wsSel.appendChild(el("option", { value: "all" }, "全部本地站点"));
      sites.forEach((s) => {
        if (!s.domain || !s.webroot) return;
        wsSel.appendChild(el("option", { value: s.domain }, s.domain));
      });
      if (prev && Array.from(wsSel.options).some((o) => o.value === prev)) {
        wsSel.value = prev;
      }
    }
  }

  function renderWebshellScanResult(res) {
    const sumEl = $("webshell-scan-summary");
    const listWrap = $("webshell-findings-wrap");
    if (!res || !listWrap) return;

    if (sumEl) {
      const notes = [];
      if (res.file_limit_reached) notes.push("触发单次 5000 文件上限");
      if (res.findings_truncated) notes.push("命中条目已截断至前 150 条");
      const extra = notes.length ? ` | 注意：${notes.join("，")}` : "";
      sumEl.textContent = `扫描完成 (${res.scanned_at || "-"})：目录 ${res.sites_count || 0} 个 · PHP 文件 ${res.scanned_files || 0} 个 · 近期变更 ${res.recent_php_count || 0} 个 · 耗时 ${res.duration_ms || 0} ms | 高风险 ${res.high_count || 0} 处 / 疑似 ${res.warn_count || 0} 处${extra}`;
    }

    listWrap.textContent = "";
    const findings = res.findings || [];
    if (findings.length === 0) {
      const okBox = el("div", { className: "audit-item audit-item-pass" });
      okBox.appendChild(el("div", { className: "audit-title" }, "未发现异常（隔离上传目录无 PHP 文件，且近 N 天变更脚本未命中高危后门特征）"));
      listWrap.appendChild(okBox);
      return;
    }

    findings.forEach((item) => {
      const isHigh = item.level === "high";
      const box = el("div", { className: `audit-item ${isHigh ? "audit-item-high" : "audit-item-warn"}` });

      const head = el("div", { className: "audit-head" });
      head.appendChild(el("span", { className: `badge ${isHigh ? "badge-danger" : "badge-warn"}` }, isHigh ? "高风险" : "疑似需核查"));
      head.appendChild(el("span", { className: "badge mono" }, item.domain || "-"));
      head.appendChild(el("span", { className: "audit-title mono" }, item.path || item.rel_path || "-"));
      box.appendChild(head);

      box.appendChild(el("div", { className: "audit-detail" }, `命中说明：${item.reason || "-"}`));
      box.appendChild(
        el(
          "div",
          { className: "field-hint mono", style: "margin-top: 3px;" },
          `修改时间: ${item.mtime || "-"} | 大小: ${item.size_bytes ?? 0} B | SHA256前16位: ${item.sha256_prefix || "-"}`
        )
      );
      if (item.snippet) {
        box.appendChild(el("div", { className: "audit-fix mono" }, `特征片段：${item.snippet}`));
      }
      listWrap.appendChild(box);
    });
  }

  function renderAuditResult(audit) {
    const scoreBadge = $("audit-score-badge");
    const summaryEl = $("audit-summary-text");
    const listWrap = $("audit-items-wrap");
    if (!audit || !listWrap) return;

    const s = audit.summary || {};
    const score = Number(audit.score ?? 0);
    if (scoreBadge) {
      scoreBadge.textContent = `${score} 分 (${audit.grade || "-"})`;
      scoreBadge.className = score >= 85 ? "badge badge-success" : score >= 60 ? "badge badge-warn" : "badge badge-danger";
    }
    if (summaryEl) {
      summaryEl.textContent = `体检时间: ${audit.generated_at || "-"} | 通过 ${s.pass || 0} 项 | 警告/建议 ${s.warn || 0} 项 | 高危 ${s.high || 0} 项`;
    }

    const order = { high: 0, warn: 1, pass: 2 };
    const sorted = [...(audit.items || [])].sort((a, b) => (order[a.level] ?? 9) - (order[b.level] ?? 9));

    listWrap.textContent = "";
    if (sorted.length === 0) {
      listWrap.appendChild(el("div", { className: "empty-state" }, "暂无检查项目结果"));
      return;
    }

    sorted.forEach((it) => {
      const clsLevel = it.level === "high" ? "audit-item-high" : it.level === "warn" ? "audit-item-warn" : "audit-item-pass";
      const box = el("div", { className: `audit-item ${clsLevel}` });

      const head = el("div", { className: "audit-head" });
      const badgeCls = it.level === "high" ? "badge badge-danger" : it.level === "warn" ? "badge badge-warn" : "badge badge-success";
      const badgeTxt = it.level === "high" ? "高危" : it.level === "warn" ? "警告" : "通过";
      head.appendChild(el("span", { className: badgeCls }, badgeTxt));
      head.appendChild(el("span", { className: "badge mono" }, `${it.category} · ${it.target}`));
      head.appendChild(el("span", { className: "audit-title" }, it.title));
      box.appendChild(head);

      box.appendChild(el("div", { className: "audit-detail" }, it.detail));
      if (it.fix_hint) {
        box.appendChild(el("div", { className: "audit-fix" }, `修复建议：${it.fix_hint}`));
      }
      listWrap.appendChild(box);
    });
  }

  function renderIpLists(data) {
    const wl = data.cc?.settings?.ignoreip || [];
    const wlWrap = $("wl-chips");
    if (wlWrap) {
      wlWrap.textContent = "";
      if (wl.length === 0) {
        wlWrap.appendChild(el("div", { className: "empty-state" }, "暂无白名单条目"));
      } else {
        wl.forEach((item) => {
          const chip = el("span", { className: "chip" });
          chip.appendChild(el("span", null, item));
          if (item !== "127.0.0.1/8" && item !== "127.0.0.1") {
            const delBtn = el("button", { type: "button", className: "chip-del", title: `移除 ${item}` }, "×");
            delBtn.addEventListener("click", async () => {
              try {
                await withBusy(delBtn, "...", async () => {
                  await apiFetch("api/ips/whitelist", { method: "POST", body: { action: "del", target: item } });
                });
                toast(`已从白名单移除 ${item}`);
                await refreshStatus();
              } catch (err) {
                toast(err.message, "err");
              }
            });
            chip.appendChild(delBtn);
          }
          wlWrap.appendChild(chip);
        });
      }
    }

    renderBannedTable(data);
  }

  function parseBanTimeMs(ts) {
    if (!ts) return 0;
    const raw = String(ts).trim();
    if (!raw) return 0;
    const isoMs = Date.parse(raw.replace(" ", "T"));
    if (!Number.isNaN(isoMs)) return isoMs;
    const sysMs = Date.parse(`${new Date().getFullYear()} ${raw}`);
    return Number.isNaN(sysMs) ? 1 : sysMs;
  }

  function renderBannedTable(data) {
    const f2bSet = new Set(data.cc?.banned_ips?.fail2ban || []);
    const f2bJailMap = data.cc?.banned_ips?.fail2ban_jails || {};
    const banTimes = data.cc?.banned_ips?.ban_times || {};
    const l7Set = new Set(data.cc?.banned_ips?.nginx_l7 || []);
    const merged = data.cc?.banned_ips?.merged || [];

    const rows = merged.map((ip) => {
      const jails = Array.isArray(f2bJailMap[ip]) ? f2bJailMap[ip] : [];
      const f2bLabel = jails.length > 0 ? `Fail2ban (${jails.join(", ")})` : "Fail2ban 防火墙";
      const src = f2bSet.has(ip) && l7Set.has(ip)
        ? `${f2bLabel} + Nginx 7层`
        : f2bSet.has(ip)
          ? f2bLabel
          : "Nginx 7层封禁";
      return { ip, jails, src, banTime: banTimes[ip] || "" };
    });

    rows.sort((a, b) => {
      const ta = parseBanTimeMs(a.banTime);
      const tb = parseBanTimeMs(b.banTime);
      if (tb !== ta) return tb - ta;
      if (b.banTime !== a.banTime) return b.banTime.localeCompare(a.banTime);
      return a.ip.localeCompare(b.ip);
    });

    const q = (state.banQuery || "").trim().toLowerCase();
    const filtered = q
      ? rows.filter((r) => r.ip.toLowerCase().includes(q) || r.src.toLowerCase().includes(q))
      : rows;

    const totalBadge = $("ban-total-badge");
    if (totalBadge) {
      totalBadge.textContent = q ? `筛选 ${filtered.length} / 共 ${rows.length} 条` : `共 ${rows.length} 条`;
    }

    const pageSize = Math.max(1, state.banPageSize || 20);
    const totalPages = Math.max(1, Math.ceil(filtered.length / pageSize));
    if (state.banPage > totalPages) state.banPage = totalPages;
    if (state.banPage < 1) state.banPage = 1;

    const startIdx = (state.banPage - 1) * pageSize;
    const pageItems = filtered.slice(startIdx, startIdx + pageSize);

    const tbody = $("banned-ips-tbody");
    if (tbody) {
      tbody.textContent = "";
      if (filtered.length === 0) {
        const tr = el("tr");
        const td = el("td", { colspan: "5" });
        const emptyMsg = rows.length === 0
          ? "当前没有被封禁的 IP，网络状态良好。"
          : "没有匹配当前搜索关键词的封禁 IP。";
        td.appendChild(el("div", { className: "empty-state" }, emptyMsg));
        tr.appendChild(td);
        tbody.appendChild(tr);
      } else {
        pageItems.forEach((row) => {
          const tr = el("tr");

          const tdIp = el("td");
          const ipLink = el("button", { type: "button", className: "link-btn mono", title: "点击查看触发详情" }, row.ip);
          ipLink.addEventListener("click", () => openIpDetailModal(row.ip, row.src, row.banTime, row.jails));
          tdIp.appendChild(ipLink);
          tr.appendChild(tdIp);

          const tdSrc = el("td");
          tdSrc.appendChild(el("span", { className: "badge badge-danger" }, row.src));
          tr.appendChild(tdSrc);

          tr.appendChild(el("td", { className: "mono num" }, row.banTime || "-"));

          const tdGeo = el("td");
          const cachedGeo = state.ipGeoCache[row.ip];
          if (cachedGeo) {
            tdGeo.appendChild(el("span", { title: `数据源: ${cachedGeo.provider}` }, cachedGeo.summary));
          } else {
            const queryBtn = el("button", { type: "button", className: "btn btn-sm" }, "查询归属");
            queryBtn.addEventListener("click", async () => {
              try {
                const info = await withBusy(queryBtn, "查询中", async () => {
                  return await apiFetch(`api/ips/lookup?ip=${encodeURIComponent(row.ip)}`);
                });
                state.ipGeoCache[row.ip] = info;
                tdGeo.textContent = "";
                tdGeo.appendChild(el("span", { title: `数据源: ${info.provider}` }, info.summary));
              } catch (err) {
                toast(err.message, "err");
              }
            });
            tdGeo.appendChild(queryBtn);
          }
          tr.appendChild(tdGeo);

          const tdOp = el("td");
          const opWrap = el("div", { className: "actions-cell" });

          const detailBtn = el("button", { type: "button", className: "btn btn-sm" }, "触发详情");
          detailBtn.addEventListener("click", () => openIpDetailModal(row.ip, row.src, row.banTime, row.jails));
          opWrap.appendChild(detailBtn);

          const unbanBtn = el("button", { type: "button", className: "btn btn-sm btn-warn" }, "解封 IP");
          unbanBtn.addEventListener("click", async () => {
            try {
              await withBusy(unbanBtn, "解封中", async () => {
                await apiFetch("api/ips/unban", { method: "POST", body: { ip: row.ip } });
              });
              toast(`已解封 IP: ${row.ip}`);
              await refreshStatus();
            } catch (err) {
              toast(err.message, "err");
            }
          });
          opWrap.appendChild(unbanBtn);

          tdOp.appendChild(opWrap);
          tr.appendChild(tdOp);
          tbody.appendChild(tr);
        });
      }
    }

    const pager = $("ban-pagination");
    const pageInfo = $("ban-page-info");
    const prevBtn = $("btn-ban-prev");
    const nextBtn = $("btn-ban-next");
    if (pager) {
      pager.classList.toggle("hidden", filtered.length === 0);
    }
    if (pageInfo) {
      pageInfo.textContent = `第 ${state.banPage} / ${totalPages} 页（共 ${filtered.length} 条）`;
    }
    if (prevBtn) prevBtn.disabled = state.banPage <= 1;
    if (nextBtn) nextBtn.disabled = state.banPage >= totalPages;
  }

  function renderPanelSettings(data) {
    const p = data.panel || {};
    const bindHint = $("panel-bind-hint");
    if (bindHint) {
      const modeText = p.bind === "127.0.0.1"
        ? `仅本机 127.0.0.1:${p.port || "-"} (最安全，需通过 SSH 隧道访问)`
        : `公网 0.0.0.0:${p.port || "-"} (HTTPS + 随机入口路径)`;
      bindHint.textContent = `当前监听：${modeText}`;
    }
    if ($("panel-port-input") && p.port) $("panel-port-input").value = String(p.port);
    if ($("panel-entry-display")) $("panel-entry-display").value = p.entry_path || "";

    const timerBadge = $("panel-timer-badge");
    if (timerBadge) {
      if (p.timer_remain_sec && p.timer_remain_sec > 0) {
        const mins = Math.max(1, Math.ceil(p.timer_remain_sec / 60));
        timerBadge.className = "badge badge-warn";
        timerBadge.textContent = `临时开启中：约 ${mins} 分钟后自动关闭`;
      } else {
        timerBadge.className = "badge hidden";
      }
    }
  }

  function renderWafSection(data) {
    const waf = data.waf || {};
    const enabled = Boolean(waf.enabled);
    const mode = waf.mode === "block" ? "block" : "observe";
    const rules = waf.rules || {};
    const f2b = waf.fail2ban || {};

    const stBadge = $("waf-status-badge");
    if (stBadge) {
      if (!enabled) {
        stBadge.className = "badge badge-warn";
        stBadge.textContent = "未启用";
      } else if (mode === "block") {
        stBadge.className = "badge badge-success";
        stBadge.textContent = `403 拦截中（累计日志 ${waf.hit_count || 0} 条）`;
      } else {
        stBadge.className = "badge badge-warn";
        stBadge.textContent = `观察模式（命中 ${waf.hit_count || 0} 条，未拦截）`;
      }
    }

    const toggleBtn = $("btn-toggle-waf");
    if (toggleBtn) {
      toggleBtn.textContent = enabled ? "关闭 WAF" : "开启 WAF";
      toggleBtn.className = enabled ? "btn btn-warn" : "btn btn-primary";
    }

    const hintEl = $("waf-meta-hint");
    if (hintEl) {
      hintEl.textContent = waf.log_path
        ? `当前日志位置：${waf.log_path}（即使站点配置了 access_log off;，命中 WAF 的请求仍会记录到此独立日志，便于排查误报与 Fail2ban 联动）`
        : "推荐流程：首次开启建议先保持【观察模式】观察日志有无误报，确认正常后切换为【403 拦截模式】并联动 Fail2ban 自动拉黑。";
    }

    if ($("waf-mode")) $("waf-mode").value = mode;
    if ($("waf-f2b-enabled")) $("waf-f2b-enabled").value = f2b.enabled === false ? "0" : "1";
    if ($("waf-ban-mode")) $("waf-ban-mode").value = f2b.ban_mode || "auto";
    if ($("waf-probes")) $("waf-probes").checked = rules.probes !== false;
    if ($("waf-scanners")) $("waf-scanners").checked = rules.scanners !== false;
    if ($("waf-injection")) $("waf-injection").checked = rules.injection !== false;
    if ($("waf-headers")) $("waf-headers").checked = rules.headers !== false;
    if ($("waf-empty-ua")) $("waf-empty-ua").checked = Boolean(waf.block_empty_ua ?? rules.block_empty_ua);
    if ($("waf-xmlrpc")) $("waf-xmlrpc").checked = Boolean(waf.xmlrpc ?? rules.xmlrpc);
    if ($("waf-wp-enum")) $("waf-wp-enum").checked = Boolean(waf.wp_enum ?? rules.wp_enum);
    if ($("waf-custom-uas")) $("waf-custom-uas").value = (waf.custom_uas || []).join(", ");
    if ($("waf-custom-referers")) $("waf-custom-referers").value = (waf.custom_referers || []).join(", ");
    if ($("waf-exclude-paths")) $("waf-exclude-paths").value = (waf.exclude_paths || []).join(",");
    if ($("waf-exempt-sites")) $("waf-exempt-sites").value = (waf.exempt_sites || []).join(",");
    if ($("waf-findtime")) $("waf-findtime").value = String(f2b.findtime ?? 60);
    if ($("waf-maxretry")) $("waf-maxretry").value = String(f2b.maxretry ?? 3);
    if ($("waf-bantime")) $("waf-bantime").value = String(f2b.bantime ?? 3600);

    const chipsWrap = $("waf-site-chips");
    const sitesInput = $("waf-exempt-sites");
    if (chipsWrap && sitesInput) {
      chipsWrap.textContent = "";
      (data.tamper?.sites || []).forEach((s) => {
        if (!s.domain) return;
        const btn = el("button", { type: "button", className: "btn btn-sm mono" }, `+ ${s.domain}`);
        btn.addEventListener("click", () => {
          const cur = sitesInput.value.trim();
          const list = cur ? cur.split(/[,\s;]+/).filter(Boolean) : [];
          if (!list.includes(s.domain)) {
            list.push(s.domain);
            sitesInput.value = list.join(",");
          }
        });
        chipsWrap.appendChild(btn);
      });
    }
  }

  async function refreshStatus() {
    const data = await apiFetch("api/status");
    state.statusData = data;
    if (data.client_ip) {
      state.clientIp = data.client_ip;
      if ($("client-ip-text")) $("client-ip-text").textContent = state.clientIp;
    }
    renderOverview(data);
    renderCcForm(data);
    renderCustomRules(data);
    renderSystemF2bJails(data);
    renderWafSection(data);
    renderTamperAndRealip(data);
    renderIpLists(data);
    renderPanelSettings(data);
  }

  async function loadLogs(showNotice = false) {
    const type = $("log-type-select")?.value || "ban";
    const q = $("log-query")?.value?.trim() || "";
    const meta = $("log-meta");
    const box = $("log-box");
    try {
      const url = `api/logs?type=${encodeURIComponent(type)}&q=${encodeURIComponent(q)}&limit=120`;
      const data = await apiFetch(url);
      const nowStr = new Date().toLocaleTimeString("zh-CN", { hour12: false });
      if (meta) meta.textContent = `数据源: ${data.source}（匹配 ${data.count} 条最新记录，最后刷新 ${nowStr}）`;
      if (box) box.textContent = data.lines && data.lines.length > 0 ? data.lines.join("\n") : "（暂无符合条件的日志记录）";
      if (showNotice) toast(`日志已刷新（共 ${data.count} 条）`);
    } catch (err) {
      if (meta) meta.textContent = "日志读取失败";
      if (box) box.textContent = err.message;
      if (showNotice) toast(err.message, "err");
    }
  }

  async function handleTamperAction(btn, domain, action, minutes = 15) {
    try {
      await withBusy(btn, "处理中", async () => {
        await apiFetch("api/tamper/action", { method: "POST", body: { domain, action, minutes } });
      });
      const label = action === "lock" ? "已开启防篡改" : action === "unlock" ? `已进入 ${minutes} 分钟维护模式` : "已关闭防篡改";
      toast(`${domain} ${label}`);
      await refreshStatus();
    } catch (err) {
      toast(err.message, "err");
    }
  }

  function closeIpDetailModal() {
    state.modalIp = "";
    $("ip-detail-modal")?.classList.add("hidden");
  }

  function closeJailDetailModal() {
    state.modalJail = "";
    $("jail-detail-modal")?.classList.add("hidden");
  }

  async function openJailDetailModal(jailName) {
    state.modalJail = jailName;
    if ($("jd-title")) $("jd-title").textContent = `Fail2ban 规则: ${jailName}`;
    if ($("jd-subtitle")) $("jd-subtitle").textContent = "正在读取配置文件、Filter 正则与实时统计...";
    if ($("jd-meta-box")) $("jd-meta-box").textContent = "加载中...";
    if ($("jd-failregex")) $("jd-failregex").textContent = "加载中...";
    if ($("jd-jail-raw")) $("jd-jail-raw").textContent = "加载中...";
    if ($("jd-filter-raw")) $("jd-filter-raw").textContent = "加载中...";
    $("jail-detail-modal")?.classList.remove("hidden");

    try {
      const detail = await apiFetch(`api/f2b/jail-detail?jail=${encodeURIComponent(jailName)}`);
      if (state.modalJail !== jailName) return;

      const srcTxt = (detail.source_files || []).join(", ") || "仅系统默认/内存态";
      const fltTxt = (detail.filter_files || []).join(", ") || `filter: ${detail.filter || jailName}`;
      if ($("jd-subtitle")) {
        $("jd-subtitle").textContent = `Jail 配置: ${srcTxt} | Filter: ${fltTxt}`;
      }

      const live = detail.live || {};
      if ($("jd-meta-box")) {
        const liveStr = live.active
          ? `运行中（当前命中队列: ${live.currently_failed ?? "-"}，累计命中: ${live.total_failed ?? "-"}，当前封禁: ${live.currently_banned ?? 0}，累计封禁: ${live.total_banned ?? "-"}）`
          : "未激活或 Fail2ban 服务未运行";
        const filesStr = (live.file_list || []).join(" ") || detail.logpath || "-";
        $("jd-meta-box").textContent = `${liveStr} | 监控日志: ${filesStr} | 动作: ${detail.banaction || "-"} / findtime=${detail.findtime || "-"} / maxretry=${detail.maxretry || "-"} / bantime=${detail.bantime || "-"}`;
      }

      if ($("jd-failregex")) {
        const rxParts = [];
        if (detail.failregex) rxParts.push(`[failregex]\n${detail.failregex}`);
        if (detail.ignoreregex) rxParts.push(`[ignoreregex]\n${detail.ignoreregex}`);
        $("jd-failregex").textContent = rxParts.length > 0 ? rxParts.join("\n\n") : "（未在 filter.d 中解析到 failregex，请查看下方 Filter 原文）";
      }
      if ($("jd-jail-raw")) {
        $("jd-jail-raw").textContent = detail.jail_raw || "（未在 jail.local / jail.d/ 中找到对应配置节）";
      }
      if ($("jd-filter-raw")) {
        $("jd-filter-raw").textContent = detail.filter_raw || `（未找到 /etc/fail2ban/filter.d/${detail.filter || jailName}.conf）`;
      }
    } catch (err) {
      if ($("jd-meta-box")) $("jd-meta-box").textContent = `读取失败: ${err.message}`;
      if ($("jd-failregex")) $("jd-failregex").textContent = err.message;
    }
  }

  function renderModalGeoBadge(ip) {
    const badge = $("ipd-geo");
    const lookupBtn = $("ipd-btn-lookup");
    if (!badge) return;
    const cached = state.ipGeoCache[ip];
    if (cached) {
      badge.textContent = cached.summary;
      badge.className = "badge badge-success";
      if (lookupBtn) lookupBtn.classList.add("hidden");
    } else {
      badge.textContent = "归属地未查询";
      badge.className = "badge";
      if (lookupBtn) lookupBtn.classList.remove("hidden");
    }
  }

  async function openIpDetailModal(ip, srcLabel, banTime, jailsList) {
    state.modalIp = ip;
    if ($("ipd-title")) $("ipd-title").textContent = ip;
    if ($("ipd-subtitle")) {
      $("ipd-subtitle").textContent = `封禁来源: ${srcLabel || "-"} | 封禁时间: ${banTime || "查询中..."}`;
    }
    renderModalGeoBadge(ip);

    const reasonsEl = $("ipd-reasons");
    if (reasonsEl) {
      reasonsEl.textContent = "";
      reasonsEl.appendChild(el("li", null, "正在分析数据库与日志触发原因..."));
    }
    if ($("ipd-f2b-events")) $("ipd-f2b-events").textContent = "加载中...";
    const reqTbody = $("ipd-requests-tbody");
    if (reqTbody) reqTbody.textContent = "";

    $("ip-detail-modal")?.classList.remove("hidden");

    try {
      const jailParam = Array.isArray(jailsList) && jailsList.length > 0 ? `&jails=${encodeURIComponent(jailsList.join(","))}` : "";
      const detail = await apiFetch(`api/ips/detail?ip=${encodeURIComponent(ip)}${jailParam}`);
      if (state.modalIp !== ip) return;

      const resolvedBanTime = detail.ban_time || banTime || "未在数据库/近期日志中记录";
      const expireLabel = detail.expire_time ? ` | 预计解封: ${detail.expire_time}` : "";
      if ($("ipd-subtitle")) {
        $("ipd-subtitle").textContent = `封禁来源: ${srcLabel || "-"} | 封禁时间: ${resolvedBanTime}${expireLabel}`;
      }

      if (reasonsEl) {
        reasonsEl.textContent = "";
        const list = detail.summary_reasons || [];
        if (list.length === 0) {
          reasonsEl.appendChild(el("li", null, "暂无额外触发摘要"));
        } else {
          list.forEach((r) => reasonsEl.appendChild(el("li", null, r)));
        }
      }

      const f2bBox = $("ipd-f2b-events");
      if (f2bBox) {
        const lines = [];
        (detail.db_records || []).forEach((rec) => {
          const parts = [`[DB记录] [${rec.jail || "-"}] 封禁时间: ${rec.ban_time || "-"}`];
          if (rec.expire_time) parts.push(`预计解封: ${rec.expire_time}`);
          if (rec.failures !== null && rec.failures !== undefined) parts.push(`命中次数: ${rec.failures}`);
          if (rec.matches_count) parts.push(`留存原始日志快照: ${rec.matches_count} 条`);
          lines.push(parts.join(" | "));
        });
        (detail.f2b_events || []).forEach((ev) => lines.push(ev.raw));
        (detail.audit_events || []).forEach((au) => lines.push(au));
        f2bBox.textContent = lines.length > 0 ? lines.join("\n") : "（fail2ban.sqlite3 及近期 fail2ban.log* 中均无该 IP 记录）";
      }

      if (reqTbody) {
        reqTbody.textContent = "";
        const reqs = detail.recent_requests || [];
        const authHits = detail.panel_auth_hits || [];
        if (reqs.length === 0 && authHits.length === 0) {
          const tr = el("tr");
          const td = el("td", { colspan: "5" });
          td.appendChild(el("div", { className: "empty-state" }, "近期站点日志末尾未保留该 IP 的原始请求流水（可能已被轮转或来自非 Nginx 服务）。"));
          tr.appendChild(td);
          reqTbody.appendChild(tr);
        } else {
          authHits.forEach((line) => {
            const tr = el("tr");
            tr.appendChild(el("td", { className: "mono" }, "-"));
            tr.appendChild(el("td", { className: "mono" }, "panel_auth.log"));
            tr.appendChild(el("td", { className: "mono", colspan: "3" }, line));
            reqTbody.appendChild(tr);
          });
          reqs.forEach((item) => {
            const tr = el("tr");
            tr.appendChild(el("td", { className: "mono" }, item.time));
            tr.appendChild(el("td", { className: "mono" }, item.source));
            const reqText = item.method !== "-" ? `${item.method} ${item.path}` : item.path;
            tr.appendChild(el("td", { className: "mono" }, reqText));

            const tdStatus = el("td");
            const stStr = String(item.status || "-");
            const badgeCls = stStr === "429" || stStr === "403"
              ? "badge badge-danger"
              : stStr === "404" || stStr === "401"
                ? "badge badge-warn"
                : "badge";
            tdStatus.appendChild(el("span", { className: badgeCls }, stStr));
            tr.appendChild(tdStatus);

            tr.appendChild(el("td", { className: "mono" }, item.ua || "-"));
            reqTbody.appendChild(tr);
          });
        }
      }
    } catch (err) {
      if (reasonsEl) {
        reasonsEl.textContent = "";
        reasonsEl.appendChild(el("li", null, `详情加载失败: ${err.message}`));
      }
      if ($("ipd-f2b-events")) $("ipd-f2b-events").textContent = err.message;
    }
  }

  function bindEvents() {
    // Login form
    const loginForm = $("login-form");
    if (loginForm) {
      loginForm.addEventListener("submit", async (e) => {
        e.preventDefault();
        const errBox = $("login-error");
        if (errBox) errBox.classList.add("hidden");
        const username = $("login-user")?.value?.trim() || "";
        const password = $("login-pass")?.value || "";
        try {
          const data = await withBusy($("login-submit"), "登录中...", async () => {
            return await apiFetch("api/login", { method: "POST", body: { username, password } });
          });
          state.csrfToken = data.csrf_token || "";
          state.clientIp = data.client_ip || "";
          if ($("login-pass")) $("login-pass").value = "";
          showApp();
          await refreshStatus();
        } catch (err) {
          if (errBox) {
            errBox.textContent = err.message;
            errBox.classList.remove("hidden");
          }
        }
      });
    }

    // Tabs
    document.querySelectorAll(".tab-btn").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.tab));
    });

    // Topbar actions
    $("btn-refresh-all")?.addEventListener("click", async () => {
      try {
        await withBusy($("btn-refresh-all"), "刷新中", refreshStatus);
        if (state.activeTab === "logs") await loadLogs();
        toast("状态数据已刷新");
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-allow-me")?.addEventListener("click", async () => {
      if (!state.clientIp) return toast("未获取到当前客户端 IP", "err");
      try {
        await withBusy($("btn-allow-me"), "放行中", async () => {
          await apiFetch("api/ips/whitelist", { method: "POST", body: { action: "add", target: state.clientIp } });
        });
        toast(`已将当前 IP (${state.clientIp}) 加入白名单`);
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-logout")?.addEventListener("click", async () => {
      try {
        await apiFetch("api/logout", { method: "POST", body: {} });
      } catch (_e) {
        // Ignore errors during logout
      }
      showLogin();
    });

    // Toggle CC
    $("btn-toggle-cc")?.addEventListener("click", async () => {
      const enabled = state.statusData?.cc?.status === "enabled";
      const nextAction = enabled ? "disable" : "enable";
      try {
        await withBusy($("btn-toggle-cc"), enabled ? "暂停中..." : "开启中...", async () => {
          await apiFetch("api/cc/toggle", { method: "POST", body: { action: nextAction } });
        });
        toast(enabled ? "防 CC 模块已暂停" : "防 CC 与自动拉黑已开启");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Bantime presets
    document.querySelectorAll(".bantime-preset").forEach((btn) => {
      btn.addEventListener("click", () => {
        if ($("cc-bantime")) $("cc-bantime").value = btn.dataset.sec || "3600";
      });
    });

    // Save CC settings
    $("cc-settings-form")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const body = {
        logpath: $("cc-logpath")?.value?.trim(),
        rate: $("cc-rate")?.value?.trim(),
        burst: Number($("cc-burst")?.value),
        conn: Number($("cc-conn")?.value),
        findtime: Number($("cc-findtime")?.value),
        maxretry: Number($("cc-maxretry")?.value),
        bantime: Number($("cc-bantime")?.value),
        sensitive_paths: $("cc-sensitive-paths")?.value?.trim() || "",
        sensitive_rate: $("cc-sensitive-rate")?.value?.trim() || "3r/s",
        sensitive_burst: Number($("cc-sensitive-burst")?.value || 5),
      };
      try {
        await withBusy($("btn-save-cc"), "保存中...", async () => {
          await apiFetch("api/cc/settings", { method: "POST", body });
        });
        toast("监控日志与防 CC 参数已保存生效");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Tamper protected dirs
    $("btn-save-tamper-dirs")?.addEventListener("click", async () => {
      const dirs = $("tamper-dirs-input")?.value?.trim() || "";
      try {
        await withBusy($("btn-save-tamper-dirs"), "应用中...", async () => {
          await apiFetch("api/tamper/dirs", { method: "POST", body: { dirs } });
        });
        toast("防篡改隔离目录规则已更新");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Custom Rules presets, reset & submit
    const RULE_PRESETS = {
      login: {
        id: "login-guard",
        name: "WordPress / 后台防爆破",
        method: "POST",
        paths: "/wp-login.php,/xmlrpc.php,/admin,/login",
        status: "ANY",
        findtime: 60,
        maxretry: 5,
        bantime: 3600,
        ignore_bots: true,
      },
      scan: {
        id: "scan-trap",
        name: "敏感文件扫描陷阱",
        method: "ALL",
        paths: "/.env,/.git,/wp-config.php,/phpmyadmin,/eval-stdin.php",
        status: "403,404",
        findtime: 300,
        maxretry: 2,
        bantime: 86400,
        ignore_bots: false,
      },
      scan404: {
        id: "site-404-scan",
        name: "全站 404/403 泛扫防护",
        method: "ALL",
        paths: "*",
        status: "403,404",
        findtime: 300,
        maxretry: 30,
        bantime: 86400,
        ignore_bots: true,
      },
      scraper: {
        id: "api-scraper",
        name: "高频接口 / 搜索采集防护",
        method: "ALL",
        paths: "/api/,/search",
        status: "ANY",
        findtime: 30,
        maxretry: 30,
        bantime: 3600,
        ignore_bots: true,
      },
    };

    document.querySelectorAll(".rule-preset-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const preset = RULE_PRESETS[btn.dataset.preset];
        if (!preset) return;
        const curLog = $("rule-logpath")?.value?.trim() || state.statusData?.cc?.settings?.logpath || "/data/wwwlogs/*nginx.log";
        fillRuleForm(Object.assign({ logpath: curLog, ban_mode: "auto", enabled: true }, preset));
      });
    });

    $("btn-rule-reset")?.addEventListener("click", () => {
      const curLog = state.statusData?.cc?.settings?.logpath || "/data/wwwlogs/*nginx.log";
      fillRuleForm({
        id: "",
        name: "",
        method: "ALL",
        paths: "",
        status: "ANY",
        logpath: curLog,
        findtime: 60,
        maxretry: 5,
        bantime: 3600,
        ban_mode: "auto",
        ignore_bots: true,
        enabled: true,
      });
    });

    $("custom-rule-form")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const body = {
        id: $("rule-id")?.value?.trim().toLowerCase(),
        name: $("rule-name")?.value?.trim(),
        method: $("rule-method")?.value || "ALL",
        paths: $("rule-paths")?.value?.trim() || "*",
        status: $("rule-status")?.value?.trim() || "ANY",
        logpath: $("rule-logpath")?.value?.trim(),
        findtime: Number($("rule-findtime")?.value),
        maxretry: Number($("rule-maxretry")?.value),
        bantime: Number($("rule-bantime")?.value),
        ban_mode: $("rule-ban-mode")?.value || "auto",
        ignore_bots: $("rule-ignore-bots")?.value === "1",
        enabled: $("rule-enabled")?.value === "1",
      };
      try {
        await withBusy($("btn-rule-save"), "保存中...", async () => {
          await apiFetch("api/rules/save", { method: "POST", body });
        });
        toast(`自定义规则 ${body.id} 已保存并生效`);
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Lightweight WAF actions
    $("btn-toggle-waf")?.addEventListener("click", async () => {
      const enabled = Boolean(state.statusData?.waf?.enabled);
      const nextAction = enabled ? "disable" : "enable";
      try {
        await withBusy($("btn-toggle-waf"), enabled ? "关闭中..." : "开启中...", async () => {
          await apiFetch("api/waf/toggle", { method: "POST", body: { action: nextAction } });
        });
        toast(enabled ? "轻量 WAF 防护已关闭" : "轻量 WAF 防护已开启");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-waf-view-logs")?.addEventListener("click", () => {
      if ($("log-type-select")) $("log-type-select").value = "waf";
      switchTab("logs");
    });

    $("waf-settings-form")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const body = {
        mode: $("waf-mode")?.value || "observe",
        probes: Boolean($("waf-probes")?.checked),
        scanners: Boolean($("waf-scanners")?.checked),
        injection: Boolean($("waf-injection")?.checked),
        headers: Boolean($("waf-headers")?.checked),
        block_empty_ua: Boolean($("waf-empty-ua")?.checked),
        xmlrpc: Boolean($("waf-xmlrpc")?.checked),
        wp_enum: Boolean($("waf-wp-enum")?.checked),
        custom_uas: $("waf-custom-uas")?.value?.trim() || "",
        custom_referers: $("waf-custom-referers")?.value?.trim() || "",
        exclude_paths: $("waf-exclude-paths")?.value?.trim() || "",
        exempt_sites: $("waf-exempt-sites")?.value?.trim() || "",
        f2b_enabled: $("waf-f2b-enabled")?.value === "1",
        findtime: Number($("waf-findtime")?.value || 60),
        maxretry: Number($("waf-maxretry")?.value || 3),
        bantime: Number($("waf-bantime")?.value ?? 3600),
        ban_mode: $("waf-ban-mode")?.value || "auto",
      };
      try {
        await withBusy($("btn-save-waf"), "应用中...", async () => {
          await apiFetch("api/waf/settings", { method: "POST", body });
        });
        toast("轻量 WAF 规则配置已保存并生效");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Baseline audit button
    $("btn-run-audit")?.addEventListener("click", async () => {
      try {
        const res = await withBusy($("btn-run-audit"), "扫描中...", async () => {
          return await apiFetch("api/audit");
        });
        renderAuditResult(res);
        toast(`安全基线体检完成：${res.score} 分 (${res.grade})`);
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Traffic hotspots analyzer button
    $("btn-run-hotspots")?.addEventListener("click", async () => {
      const logVal = $("hotspot-log-select")?.value || "";
      const linesVal = $("hotspot-lines-select")?.value || "2000";
      try {
        const qs = new URLSearchParams({ log: logVal, lines: linesVal }).toString();
        const res = await withBusy($("btn-run-hotspots"), "分析中...", async () => {
          return await apiFetch(`api/hotspots?${qs}`);
        });
        renderHotspotsResult(res);
        toast(`热点分析完成（共解析 ${res.parsed_requests || 0} 条访问记录）`);
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // On-demand Webshell scan button
    $("btn-run-webshell-scan")?.addEventListener("click", async () => {
      const domVal = $("webshell-site-select")?.value || "all";
      const daysVal = $("webshell-days-select")?.value || "7";
      try {
        const qs = new URLSearchParams({ domain: domVal, days: daysVal }).toString();
        const res = await withBusy($("btn-run-webshell-scan"), "扫描中...", async () => {
          return await apiFetch(`api/webshell-scan?${qs}`);
        });
        renderWebshellScanResult(res);
        toast(`快扫完成：高风险 ${res.high_count || 0} 处，疑似 ${res.warn_count || 0} 处`);
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Real-IP form
    $("realip-form")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const body = {
        scope: $("realip-scope")?.value || "global",
        provider: $("realip-provider")?.value || "off",
        header: $("realip-header")?.value?.trim() || "",
        ips: $("realip-ips")?.value?.trim() || "",
      };
      try {
        await withBusy($("btn-save-realip"), "应用中...", async () => {
          await apiFetch("api/realip/set", { method: "POST", body });
        });
        toast("CDN 真实访问 IP 配置已更新");
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Whitelist & Manual Ban
    $("btn-wl-add")?.addEventListener("click", async () => {
      const target = $("wl-input")?.value?.trim() || "";
      if (!target) return toast("请输入要放行的 IP 或网段", "err");
      try {
        await withBusy($("btn-wl-add"), "添加中", async () => {
          await apiFetch("api/ips/whitelist", { method: "POST", body: { action: "add", target } });
        });
        if ($("wl-input")) $("wl-input").value = "";
        toast(`已添加白名单: ${target}`);
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-ban-ip")?.addEventListener("click", async () => {
      const ip = $("ban-input")?.value?.trim() || "";
      if (!ip) return toast("请输入要封禁的 IP 地址", "err");
      try {
        await withBusy($("btn-ban-ip"), "封禁中", async () => {
          await apiFetch("api/ips/ban", { method: "POST", body: { ip } });
        });
        if ($("ban-input")) $("ban-input").value = "";
        toast(`已封禁恶意 IP: ${ip}`);
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Banned IP search & pagination
    $("ban-search-input")?.addEventListener("input", () => {
      window.clearTimeout(state.banDebounceTimer);
      state.banDebounceTimer = window.setTimeout(() => {
        state.banQuery = $("ban-search-input")?.value || "";
        state.banPage = 1;
        if (state.statusData) renderBannedTable(state.statusData);
      }, 200);
    });

    $("ban-page-size")?.addEventListener("change", () => {
      state.banPageSize = Number($("ban-page-size")?.value || 20);
      state.banPage = 1;
      if (state.statusData) renderBannedTable(state.statusData);
    });

    $("btn-ban-prev")?.addEventListener("click", () => {
      if (state.banPage > 1) {
        state.banPage -= 1;
        if (state.statusData) renderBannedTable(state.statusData);
      }
    });

    $("btn-ban-next")?.addEventListener("click", () => {
      state.banPage += 1;
      if (state.statusData) renderBannedTable(state.statusData);
    });

    // IP Detail Modal
    $("ipd-close")?.addEventListener("click", closeIpDetailModal);
    $("ip-detail-modal")?.addEventListener("click", (e) => {
      if (e.target === $("ip-detail-modal")) closeIpDetailModal();
    });
    // Jail Detail Modal
    $("jd-close")?.addEventListener("click", closeJailDetailModal);
    $("jail-detail-modal")?.addEventListener("click", (e) => {
      if (e.target === $("jail-detail-modal")) closeJailDetailModal();
    });
    $("jd-btn-filter-ips")?.addEventListener("click", () => {
      const j = state.modalJail;
      if (!j) return;
      state.banQuery = j;
      state.banPage = 1;
      if ($("ban-search-input")) $("ban-search-input").value = j;
      closeJailDetailModal();
      switchTab("ips");
      if (state.statusData) renderBannedTable(state.statusData);
    });
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape") {
        if (state.modalIp) closeIpDetailModal();
        if (state.modalJail) closeJailDetailModal();
      }
    });

    $("ipd-btn-lookup")?.addEventListener("click", async () => {
      const targetIp = state.modalIp;
      if (!targetIp) return;
      try {
        const info = await withBusy($("ipd-btn-lookup"), "查询中", async () => {
          return await apiFetch(`api/ips/lookup?ip=${encodeURIComponent(targetIp)}`);
        });
        state.ipGeoCache[targetIp] = info;
        renderModalGeoBadge(targetIp);
        if (state.statusData) renderBannedTable(state.statusData);
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("ipd-btn-whitelist")?.addEventListener("click", async () => {
      const targetIp = state.modalIp;
      if (!targetIp) return;
      try {
        await withBusy($("ipd-btn-whitelist"), "处理中", async () => {
          await apiFetch("api/ips/whitelist", { method: "POST", body: { action: "add", target: targetIp } });
        });
        toast(`已将 ${targetIp} 加入白名单并自动解封`);
        closeIpDetailModal();
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("ipd-btn-unban")?.addEventListener("click", async () => {
      const targetIp = state.modalIp;
      if (!targetIp) return;
      try {
        await withBusy($("ipd-btn-unban"), "解封中", async () => {
          await apiFetch("api/ips/unban", { method: "POST", body: { ip: targetIp } });
        });
        toast(`已解封 IP: ${targetIp}`);
        closeIpDetailModal();
        await refreshStatus();
      } catch (err) {
        toast(err.message, "err");
      }
    });

    // Logs filter
    $("log-type-select")?.addEventListener("change", () => loadLogs(false));
    $("btn-load-logs")?.addEventListener("click", async () => {
      await withBusy($("btn-load-logs"), "刷新中", async () => {
        await loadLogs(true);
      });
    });
    $("log-query")?.addEventListener("input", () => {
      window.clearTimeout(state.logDebounceTimer);
      state.logDebounceTimer = window.setTimeout(() => loadLogs(false), 350);
    });

    // Panel security settings
    $("btn-bind-public")?.addEventListener("click", () => updatePanelBind($("btn-bind-public"), "public"));
    $("btn-bind-local")?.addEventListener("click", () => updatePanelBind($("btn-bind-local"), "local"));

    document.querySelectorAll(".panel-timer-btn").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const minutes = Number(btn.dataset.min || 0);
        try {
          await withBusy(btn, "设置中", async () => {
            await apiFetch("api/panel/settings", { method: "POST", body: { action: "timer", minutes } });
          });
          toast(minutes === 0 ? "已切换为常驻运行" : `面板将在 ${minutes} 分钟后自动关闭`);
          window.setTimeout(refreshStatus, 1100);
        } catch (err) {
          toast(err.message, "err");
        }
      });
    });

    $("btn-panel-disable")?.addEventListener("click", async () => {
      if (!window.confirm("确认立即关闭 Web 安全面板？（关闭后底层防 CC 与防篡改继续生效，后续需在终端用 ./security.sh --panel-enable 重新开启）")) {
        return;
      }
      try {
        await withBusy($("btn-panel-disable"), "关闭中", async () => {
          await apiFetch("api/panel/settings", { method: "POST", body: { action: "disable" } });
        });
        toast("Web 面板正在关闭，安全防护保持运行");
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-panel-port")?.addEventListener("click", async () => {
      const port = Number($("panel-port-input")?.value || 0);
      try {
        await withBusy($("btn-panel-port"), "修改中", async () => {
          await apiFetch("api/panel/settings", { method: "POST", body: { action: "port", port } });
        });
        const entry = state.statusData?.panel?.entry_path || "";
        const nextUrl = `${window.location.protocol}//${window.location.hostname}:${port}${entry}/`;
        toast(`端口已改为 ${port}，即将跳转到新端口`);
        window.setTimeout(() => {
          window.location.href = nextUrl;
        }, 1200);
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("btn-reset-entry")?.addEventListener("click", async () => {
      if (!window.confirm("重置安全入口后，当前 URL 将立刻返回 404。确认立即重置？")) {
        return;
      }
      try {
        const res = await withBusy($("btn-reset-entry"), "重置中", async () => {
          return await apiFetch("api/panel/settings", { method: "POST", body: { action: "reset_entry" } });
        });
        const nextEntry = res.new_entry_path;
        const nextUrl = `${window.location.origin}${nextEntry}/`;
        window.alert(`新安全入口已生成，请立即收藏或记录：\n${nextUrl}`);
        window.location.href = nextUrl;
      } catch (err) {
        toast(err.message, "err");
      }
    });

    $("panel-pw-form")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const current_password = $("pw-cur")?.value || "";
      const new_password = $("pw-new")?.value || "";
      try {
        await withBusy($("btn-save-pw"), "更新中", async () => {
          await apiFetch("api/panel/settings", {
            method: "POST",
            body: { action: "password", current_password, new_password },
          });
        });
        if ($("pw-cur")) $("pw-cur").value = "";
        if ($("pw-new")) $("pw-new").value = "";
        toast("密码已修改，请使用新密码重新登录");
        showLogin();
      } catch (err) {
        toast(err.message, "err");
      }
    });
  }

  async function updatePanelBind(btn, bindMode) {
    const label = bindMode === "local" ? "仅本机 127.0.0.1" : "公网 0.0.0.0";
    if (!window.confirm(`确认将面板监听模式切换为【${label}】？切换后需要按对应方式重新连接。`)) {
      return;
    }
    try {
      await withBusy(btn, "切换中", async () => {
        await apiFetch("api/panel/settings", { method: "POST", body: { action: "bind", bind: bindMode } });
      });
      toast(`已切换监听模式为 ${label}`);
    } catch (err) {
      toast(err.message, "err");
    }
  }

  async function bootstrap() {
    bindEvents();
    try {
      const me = await apiFetch("api/auth/me");
      if (me && me.authenticated) {
        state.csrfToken = me.csrf_token || "";
        state.clientIp = me.client_ip || "";
        showApp();
        await refreshStatus();
      } else {
        showLogin();
      }
    } catch (_e) {
      showLogin();
    }
  }

  document.addEventListener("DOMContentLoaded", bootstrap);
})();
