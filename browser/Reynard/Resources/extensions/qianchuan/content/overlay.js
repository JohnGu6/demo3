/* 千川计划助手 · 页面内悬浮面板
 * 装在 Shadow DOM 里：样式和页面的 CSS 完全隔离，不会被千川的样式搞乱，也不会搞乱千川。
 */
'use strict';

(function () {
  const api = typeof browser !== 'undefined' ? browser : chrome;
  if (!api || !api.runtime) return;
  if (window.__qcOverlayMounted) return;
  window.__qcOverlayMounted = true;

  let settings = { days: 1, bidType: null, sort: 'spend', targetRoi: 2, overlay: true };
  let state = { capture: null, running: false, progress: null, result: null };
  let root = null;
  let refs = {};
  let expanded = {};

  function esc(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, (ch) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    }[ch]));
  }

  function money(value) {
    if (value === null || value === undefined) return '-';
    const fixed = Math.abs(value) >= 1000 ? value.toFixed(0) : value.toFixed(2);
    return String(fixed).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  }

  function ratio(value) {
    return value === null || value === undefined ? '-' : value.toFixed(2);
  }

  function clock(ts) {
    if (!ts) return '';
    const date = new Date(ts);
    const pad = (n) => (n < 10 ? '0' + n : '' + n);
    return pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds());
  }

  function send(message) {
    try {
      return api.runtime.sendMessage(message);
    } catch (error) {
      return Promise.resolve(null);
    }
  }

  /* ---------------------------------------------------------------- 结构 */

  function mount() {
    if (root) return;
    const host = document.createElement('div');
    host.id = 'qianchuan-helper-host';
    host.style.cssText = 'position:fixed;inset:0;z-index:2147483000;pointer-events:none;';
    (document.body || document.documentElement).appendChild(host);
    root = host.attachShadow({ mode: 'open' });

    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = api.runtime.getURL('overlay.css');
    root.appendChild(link);

    const shell = document.createElement('div');
    shell.className = 'qc-shell';
    shell.innerHTML = [
      '<button id="fab" class="fab" title="千川计划助手">',
      '  <svg viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">',
      '    <path d="M13 2 L4 14 h6 l-1 8 9-12 h-6 z" fill="currentColor"/>',
      '  </svg>',
      '  <span id="fabBadge" class="fab-badge" hidden></span>',
      '</button>',
      '<div id="scrim" class="scrim" hidden></div>',
      '<aside id="panel" class="panel" aria-hidden="true">',
      '  <header class="head">',
      '    <div class="head-title"><span id="dot" class="dot"></span>千川计划助手</div>',
      '    <div class="head-actions">',
      '      <button id="settingsBtn" class="icon-btn" title="设置">⚙</button>',
      '      <button id="closeBtn" class="icon-btn" title="收起">✕</button>',
      '    </div>',
      '  </header>',
      '  <div class="body">',
      '    <div id="status" class="status"></div>',
      '    <div class="controls">',
      '      <label><span>范围</span><select id="days">',
      '        <option value="1">今天</option><option value="7">近 7 天</option><option value="30">近 30 天</option>',
      '      </select></label>',
      '      <label><span>投放</span><select id="bid">',
      '        <option value="">全部</option><option value="0">控成本</option><option value="1">放量</option>',
      '      </select></label>',
      '      <label><span>排序</span><select id="sort">',
      '        <option value="spend">消耗</option><option value="roi">ROI</option>',
      '        <option value="gmv">成交</option><option value="created">新建</option>',
      '      </select></label>',
      '    </div>',
      '    <div class="actions">',
      '      <button id="queryBtn" class="primary">查询计划</button>',
      '      <button id="exportBtn" class="ghost">导出</button>',
      '    </div>',
      '    <div id="error" class="error" hidden></div>',
      '    <div id="summary" class="summary"></div>',
      '    <div id="alerts" class="alerts"></div>',
      '    <div id="list" class="list"></div>',
      '  </div>',
      '</aside>'
    ].join('');
    root.appendChild(shell);

    refs = {
      fab: root.getElementById('fab'),
      badge: root.getElementById('fabBadge'),
      scrim: root.getElementById('scrim'),
      panel: root.getElementById('panel'),
      dot: root.getElementById('dot'),
      status: root.getElementById('status'),
      days: root.getElementById('days'),
      bid: root.getElementById('bid'),
      sort: root.getElementById('sort'),
      query: root.getElementById('queryBtn'),
      exportBtn: root.getElementById('exportBtn'),
      error: root.getElementById('error'),
      summary: root.getElementById('summary'),
      alerts: root.getElementById('alerts'),
      list: root.getElementById('list')
    };

    root.getElementById('settingsBtn').addEventListener('click', () => {
      send({ type: 'openOptions' });
    });
    root.getElementById('closeBtn').addEventListener('click', () => togglePanel(false));
    refs.scrim.addEventListener('click', () => togglePanel(false));
    refs.fab.addEventListener('click', () => togglePanel(refs.panel.classList.contains('open') === false));
    refs.query.addEventListener('click', runQuery);
    refs.exportBtn.addEventListener('click', exportCsv);
    refs.sort.addEventListener('change', () => {
      settings.sort = refs.sort.value;
      send({ type: 'settings:set', patch: { sort: settings.sort } });
      renderList();
    });
    refs.days.addEventListener('change', () => {
      settings.days = Number(refs.days.value);
      send({ type: 'settings:set', patch: { days: settings.days } });
    });
    refs.bid.addEventListener('change', () => {
      settings.bidType = refs.bid.value === '' ? null : Number(refs.bid.value);
      send({ type: 'settings:set', patch: { bidType: settings.bidType } });
    });
    refs.list.addEventListener('click', (event) => {
      const row = event.target.closest('.plan');
      if (!row) return;
      const id = row.getAttribute('data-id');
      expanded[id] = !expanded[id];
      renderList();
    });
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') togglePanel(false);
    }, true);
  }

  function togglePanel(open) {
    if (!root) return;
    refs.panel.classList.toggle('open', open);
    refs.scrim.hidden = !open;
    refs.panel.setAttribute('aria-hidden', open ? 'false' : 'true');
  }

  /* ---------------------------------------------------------------- 渲染 */

  function syncControls() {
    refs.days.value = String(settings.days || 1);
    refs.bid.value = settings.bidType === 0 || settings.bidType === 1 ? String(settings.bidType) : '';
    refs.sort.value = settings.sort || 'spend';
  }

  function paintStatus() {
    const captured = state.capture;
    refs.dot.className = 'dot' + (captured ? '' : ' off');
    if (state.running) {
      const page = state.progress && state.progress.page ? state.progress.page : 0;
      const count = state.progress && state.progress.count ? state.progress.count : 0;
      refs.status.innerHTML =
        '<span>正在拉取第 ' + page + ' 页 · 已拿到 ' + count + ' 条</span>' +
        '<span class="bar"><i></i></span>';
      return;
    }
    if (!captured) {
      refs.status.innerHTML = '<span class="muted">还没抓到接口：点一下页面上的「计划」页签，助手会自动捕获。</span>';
      return;
    }
    const source = captured.from === 'page' ? '页面钩子' : (captured.from ? captured.from : '网络层');
    refs.status.innerHTML = '<span class="ok">接口已捕获 · ' + esc(clock(captured.at)) +
      ' · ' + esc(source) + '</span>';
  }

  function paintSummary() {
    const result = state.result;
    if (!result) {
      refs.summary.innerHTML = '';
      return;
    }
    const summary = result.summary || {};
    refs.summary.innerHTML = [
      tile('计划', summary.count != null ? summary.count : 0, ''),
      tile('消耗', money(summary.spend), ''),
      tile('成交', money(summary.gmv), ''),
      tile('ROI', ratio(summary.roi), roiClass(summary.roi, settings.targetRoi))
    ].join('');
  }

  function roiClass(roi, target) {
    if (roi === null || roi === undefined || !target) return '';
    return roi >= target ? 'good' : 'bad';
  }

  function tile(label, value, cls) {
    return '<div class="tile"><span>' + esc(label) + '</span><b class="' + cls + '">' + esc(value) + '</b></div>';
  }

  function paintAlerts() {
    const diagnosis = state.result && state.result.diagnosis;
    if (!diagnosis || !diagnosis.rows.length) {
      refs.alerts.innerHTML = '';
      return;
    }
    const rows = diagnosis.rows.slice(0, 4).map((row) => (
      '<div class="alert ' + (row.level === 'critical' ? 'critical' : 'warn') + '">' +
      '<b>' + esc(row.reason) + '</b>' +
      '<span class="who">' + esc(row.name) + '</span>' +
      '<span class="hint">' + esc(row.hint) + '</span>' +
      '</div>'
    )).join('');
    const more = diagnosis.rows.length > 4
      ? '<div class="alert-more">还有 ' + (diagnosis.rows.length - 4) + ' 条，见下方列表</div>'
      : '';
    refs.alerts.innerHTML = '<div class="section">要先处理的 ' + diagnosis.rows.length + ' 条</div>' + rows + more;
  }

  function currentPlans() {
    const result = state.result;
    if (!result || !Array.isArray(result.plans)) return [];
    const plans = result.plans.slice();
    const sorters = {
      spend: (a, b) => (b.spend || 0) - (a.spend || 0),
      roi: (a, b) => (b.roi === null ? -1 : b.roi) - (a.roi === null ? -1 : a.roi),
      gmv: (a, b) => (b.gmv || 0) - (a.gmv || 0),
      created: (a, b) => String(b.createTime).localeCompare(String(a.createTime))
    };
    return plans.sort(sorters[settings.sort] || sorters.spend);
  }

  function renderList() {
    const plans = currentPlans();
    if (!plans.length) {
      refs.list.innerHTML = state.result
        ? '<div class="empty">这次没读到计划，换个范围再试</div>'
        : '';
      return;
    }
    refs.list.innerHTML = '<div class="section">全部 ' + plans.length + ' 条</div>' +
      plans.map(planRow).join('');
  }

  function planRow(plan) {
    const open = !!expanded[plan.id];
    const cls = roiClass(plan.roi, plan.roiTarget || settings.targetRoi);
    return '<div class="plan' + (open ? ' open' : '') + '" data-id="' + esc(plan.id) + '">' +
      '<div class="plan-head">' +
      '<span class="badge ' + esc(plan.kind) + '">' + esc(plan.status) + '</span>' +
      '<span class="plan-name">' + esc(plan.name) + '</span>' +
      '<span class="plan-roi ' + cls + '">' + ratio(plan.roi) + '</span>' +
      '</div>' +
      (open ? (
        '<div class="plan-body">' +
        '<div class="kv"><span>消耗</span><b>' + money(plan.spend) + '</b></div>' +
        '<div class="kv"><span>成交</span><b>' + money(plan.gmv) + '</b></div>' +
        '<div class="kv"><span>订单</span><b>' + (plan.orders === null ? '-' : Math.round(plan.orders)) + '</b></div>' +
        '<div class="kv"><span>目标 ROI</span><b>' + ratio(plan.roiTarget) + '</b></div>' +
        '<div class="kv"><span>单单成本</span><b>' + money(plan.cpa) + '</b></div>' +
        '<div class="kv"><span>预算</span><b>' + money(plan.budget) + '</b></div>' +
        '</div>'
      ) : '') +
      '</div>';
  }

  function paintBadge() {
    const diagnosis = state.result && state.result.diagnosis;
    const count = diagnosis ? diagnosis.critical + diagnosis.warn : 0;
    if (count > 0) {
      refs.badge.hidden = false;
      refs.badge.textContent = count > 99 ? '99+' : String(count);
    } else {
      refs.badge.hidden = true;
    }
  }

  function render() {
    if (!root) return;
    syncControls();
    paintStatus();
    paintSummary();
    paintAlerts();
    renderList();
    paintBadge();
  }

  function showError(text) {
    if (!refs.error) return;
    refs.error.hidden = !text;
    refs.error.textContent = text || '';
  }

  /* ---------------------------------------------------------------- 动作 */

  async function runQuery() {
    refs.query.disabled = true;
    const label = refs.query.textContent;
    refs.query.textContent = '查询中…';
    showError('');
    try {
      const response = await send({
        type: 'query',
        options: {
          days: Number(refs.days.value),
          bidType: refs.bid.value === '' ? null : Number(refs.bid.value),
          targetRoi: settings.targetRoi
        }
      });
      if (!response || !response.ok) {
        showError((response && response.error) || '查询失败');
      } else {
        state.result = response.result;
        render();
        if (!refs.panel.classList.contains('open')) togglePanel(true);
      }
    } catch (error) {
      showError(String(error));
    } finally {
      refs.query.disabled = false;
      refs.query.textContent = label;
    }
  }

  function exportCsv() {
    const plans = currentPlans();
    if (!plans.length) {
      showError('还没有数据可导出');
      return;
    }
    const header = ['计划ID', '名称', '状态', '消耗', '成交', '订单', 'ROI', '目标ROI'];
    const lines = [header.join(',')];
    plans.forEach((plan) => {
      lines.push([
        plan.id,
        '"' + String(plan.name).replace(/"/g, '""') + '"',
        plan.status,
        plan.spend === null ? '' : plan.spend,
        plan.gmv === null ? '' : plan.gmv,
        plan.orders === null ? '' : plan.orders,
        plan.roi === null ? '' : plan.roi.toFixed(2),
        plan.roiTarget === null ? '' : plan.roiTarget
      ].join(','));
    });
    const blob = new Blob(['\ufeff' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = '千川计划-' + new Date().toISOString().slice(0, 10) + '.csv';
    document.body.appendChild(link);
    link.click();
    setTimeout(() => {
      URL.revokeObjectURL(url);
      link.remove();
    }, 3000);
  }

  /* ---------------------------------------------------------------- 启动 */

  api.runtime.onMessage.addListener((message) => {
    if (!message || !message.type) return;
    if (message.type === 'capture') {
      state.capture = { at: message.at };
      paintStatus();
      return;
    }
    if (message.type === 'progress') {
      state.running = !!message.progress;
      state.progress = message.progress;
      paintStatus();
      return;
    }
    if (message.type === 'refreshed') {
      state.result = message.result;
      render();
    }
  });

  (async function boot() {
    if (document.readyState === 'loading') {
      await new Promise((resolve) => document.addEventListener('DOMContentLoaded', resolve, { once: true }));
    }
    const settingsResponse = await send({ type: 'settings' });
    if (settingsResponse && settingsResponse.ok) settings = settingsResponse.settings;
    if (settings.overlay === false) return;
    mount();
    const stateResponse = await send({ type: 'state' });
    if (stateResponse) {
      state = stateResponse;
      render();
    }
  })().catch(() => {});
})();
