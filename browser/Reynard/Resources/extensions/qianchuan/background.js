/* 千川计划助手 · 后台
 * 职责：
 *  1. 用 webRequest 盯住页面自己发出的 list-required 请求，把带签名的 URL、请求体、必要请求头存下来
 *     （签名是页面动态生成的，抓不到就只能自己逆向，不划算也不稳）
 *  2. 查询时把捕获的请求体改成一页一页的查询，交给页面里的 content script 发（同源，cookie 和 Referer 都是原装的）
 *  3. 解析结果存到 storage，供 popup / panel 展示
 */
'use strict';

const api = typeof browser !== 'undefined' ? browser : chrome;

const K_CAPTURE = 'qc.capture';
const K_RESULT = 'qc.result';
const K_SETTINGS = 'qc.settings';
const K_APIS = 'qc.apis';
const DEFAULT_SETTINGS = { days: 1, bidType: null, sort: 'spend', targetRoi: 2, overlay: true };
const ORIGIN = '*://qianchuan.jinritemai.com/*';
const PAGE_SIZE = 100;
const MAX_PAGES = 20;

let capture = null;
let running = false;
let progress = null;

function post(msg, tabId) {
  try {
    const p = api.runtime.sendMessage(msg);
    if (p && typeof p.catch === 'function') p.catch(() => {});
  } catch (e) {
    /* 没有 UI 在听是正常的 */
  }
  // 页面里的悬浮面板只能收 tabs.sendMessage
  if (tabId != null && tabId >= 0) {
    try {
      const q = api.tabs.sendMessage(tabId, msg);
      if (q && typeof q.catch === 'function') q.catch(() => {});
    } catch (e) {
      /* 标签关了 */
    }
  }
}

async function getSettings() {
  const stored = await api.storage.local.get(K_SETTINGS);
  return Object.assign({}, DEFAULT_SETTINGS, stored[K_SETTINGS] || {});
}

function setBadge(count) {
  try {
    if (!api.browserAction) return;
    if (api.browserAction.setBadgeText) {
      api.browserAction.setBadgeText({ text: count > 0 ? String(count) : '' });
    }
    if (api.browserAction.setBadgeBackgroundColor) {
      api.browserAction.setBadgeBackgroundColor({ color: '#fe2c55' });
    }
  } catch (e) {
    /* 宿主不支持角标就算了 */
  }
}

function decodeBody(requestBody) {
  if (!requestBody) return '';
  try {
    if (requestBody.raw && requestBody.raw.length) {
      const decoder = new TextDecoder('utf-8');
      let text = '';
      for (const part of requestBody.raw) {
        if (part && part.bytes) text += decoder.decode(new Uint8Array(part.bytes));
      }
      return text;
    }
    if (requestBody.formData) {
      const pairs = [];
      for (const key of Object.keys(requestBody.formData)) {
        for (const value of requestBody.formData[key]) {
          pairs.push(encodeURIComponent(key) + '=' + encodeURIComponent(value));
        }
      }
      return pairs.join('&');
    }
  } catch (e) {
    return '';
  }
  return '';
}

/* ---------------------------------------------------------------- 通用接口记录
 * 千川每个动作都是一次签名的 POST。这里把所有 /ad/api/ 的请求都留一份模板，
 * 以后要加「改 ROI」「建计划」这类功能，直接用现成模板重放，不用再改抓包代码。
 */

let apiCache = null;

async function loadApis() {
  if (apiCache) return apiCache;
  const stored = await api.storage.local.get(K_APIS);
  apiCache = Array.isArray(stored[K_APIS]) ? stored[K_APIS] : [];
  return apiCache;
}

async function rememberApi(url, body, method) {
  if (!body || body.length > 20000) return;
  const path = url.split('?')[0];
  const verb = String(method || 'POST').toUpperCase();
  const list = await loadApis();
  const index = list.findIndex((entry) => entry.path === path && (entry.method || 'POST') === verb);
  if (index >= 0) list.splice(index, 1);
  list.unshift({ path, url, body, method: verb, at: Date.now() });
  while (list.length > 40) list.pop();
  apiCache = list;
  await api.storage.local.set({ [K_APIS]: list });
  post({ type: 'apis', count: list.length });
}

/* ---------------------------------------------------------------- 捕获 */

// 这些头浏览器不让 JS 设，抓了也放不回去
const HOP_HEADERS = /^(cookie|host|content-length|connection|origin|referer|accept-encoding|sec-|user-agent|:)/i;

let pendingHeaders = null;

api.webRequest.onBeforeRequest.addListener(
  (details) => {
    const body = decodeBody(details.requestBody);
    if (!body) return undefined;
    if (details.url.includes('/ad/api/')) {
      rememberApi(details.url, body, details.method);
    }
    if (!details.url.includes('list-required')) return undefined;
    capture = {
      url: details.url,
      body,
      headers: pendingHeaders,
      at: Date.now(),
      tabId: details.tabId
    };
    api.storage.local.set({ [K_CAPTURE]: capture });
    post({ type: 'capture', at: capture.at }, details.tabId);
    return undefined;
  },
  { urls: [ORIGIN], types: ['xmlhttprequest', 'other'] },
  ['requestBody', 'blocking']
);

api.webRequest.onBeforeSendHeaders.addListener(
  (details) => {
    if (!details.url.includes('list-required')) return {};
    const picked = {};
    (details.requestHeaders || []).forEach((header) => {
      if (!HOP_HEADERS.test(header.name)) picked[header.name] = header.value;
    });
    pendingHeaders = picked;
    return {};
  },
  { urls: [ORIGIN], types: ['xmlhttprequest', 'other'] },
  ['requestHeaders', 'blocking']
);

/* ---------------------------------------------------------------- 查询 */

async function cachedCapture() {
  if (capture) return capture;
  const stored = await api.storage.local.get(K_CAPTURE);
  capture = stored[K_CAPTURE] || null;
  return capture;
}

async function findTab() {
  const tabs = await api.tabs.query({ url: ORIGIN });
  if (!tabs.length) {
    throw new Error('先打开千川后台（qianchuan.jinritemai.com）并登录');
  }
  return tabs.find((tab) => tab.active) || tabs[0];
}

function errorText(error) {
  return error && error.message ? error.message : String(error);
}

function friendlyError(message) {
  if (!message) return '未知错误';
  if (/Receiving end does not exist|Could not establish connection/i.test(message)) {
    return '页面还没加载好助手脚本：刷新一下千川页面再试';
  }
  return message;
}

async function replayPage(tabId, url, body) {
  let response;
  try {
    response = await api.tabs.sendMessage(tabId, { cmd: 'replay', url, body });
  } catch (error) {
    throw new Error(friendlyError(error && error.message ? error.message : String(error)));
  }
  if (!response) throw new Error('页面没有响应，刷新千川页面再试');
  if (!response.ok) throw new Error(friendlyError(response.error));
  return response.data;
}

async function runQuery(options) {
  if (running) throw new Error('正在查询中');
  const cap = await cachedCapture();
  if (!cap) {
    throw new Error('还没捕获到计划接口：在千川页面点一下「计划」或「全域推广」，再点查询');
  }
  const tab = await findTab();
  running = true;
  progress = { page: 0, count: 0, totalNum: null };
  post({ type: 'progress', progress }, tab.id);

  try {
    const pages = [];
    for (let page = 1; page <= MAX_PAGES; page++) {
      const body = QC.buildBody(cap.body, {
        page,
        pageSize: options.pageSize || PAGE_SIZE,
        days: options.days,
        bidType: options.bidType
      });
      const data = await replayPage(tab.id, cap.url, body);
      pages.push(data);
      const infos = Array.isArray(data.adInfos) ? data.adInfos : [];
      progress = {
        page,
        count: pages.reduce((sum, item) => sum + (Array.isArray(item.adInfos) ? item.adInfos.length : 0), 0),
        totalNum: data.pagination ? Number(data.pagination.totalNum) || null : null
      };
      post({ type: 'progress', progress }, tab.id);
      if (infos.length === 0) break;
      if (infos.length < (options.pageSize || PAGE_SIZE)) break;
    }

    const merged = QC.parsePages(pages);
    const summary = QC.summarize(merged.plans);
    const settings = await getSettings();
    const targetRoi = options.targetRoi != null ? Number(options.targetRoi) : settings.targetRoi;
    const diagnosis = QC.diagnose(merged.plans, { targetRoi });
    const result = {
      at: Date.now(),
      aavid: options.aavid || '',
      days: options.days || 1,
      bidType: options.bidType === 0 || options.bidType === 1 ? options.bidType : null,
      pages: pages.length,
      totalNum: merged.totalNum,
      plans: merged.plans,
      summary,
      diagnosis
    };
    await api.storage.local.set({ [K_RESULT]: result });
    setBadge(diagnosis.critical + diagnosis.warn);
    return result;
  } finally {
    running = false;
    progress = null;
    post({ type: 'progress', progress: null }, tab.id);
  }
}

/* ---------------------------------------------------------------- 通用请求
 * 网页上能做的动作，这里都能做：签名、cookie、站点上下文都是页面自己的，
 * 我们只负责把请求体按需改掉再发一次。
 */

async function currentTabAndAavid() {
  const tab = await findTab();
  const match = /[?&]aavid=(\d+)/.exec(tab.url || '');
  if (!match) {
    throw new Error('当前页面地址里没有 aavid：先在千川打开某个账户的「计划」页');
  }
  return { tab, aavid: match[1] };
}

async function pageFetch(tabId, request) {
  let reply;
  try {
    reply = await api.tabs.sendMessage(tabId, Object.assign({ cmd: 'fetch' }, request));
  } catch (error) {
    throw new Error(friendlyError(error && error.message ? error.message : String(error)));
  }
  if (!reply) throw new Error('页面没有响应，刷新千川页面再试');
  return reply;
}

async function fetchJson(tabId, url, method, body) {
  const reply = await pageFetch(tabId, { url, method, body });
  if (!reply.ok) throw new Error(reply.error || ('接口请求失败 HTTP ' + (reply.http || 0)));
  const payload = reply.json || {};
  const code = payload.status_code;
  if (code != null && Number(code) !== 0) {
    const message = payload.message ? ' ' + payload.message : '';
    const error = new Error('接口报错 code=' + code + message);
    error.payload = payload;
    throw error;
  }
  return payload;
}

async function fetchPlanDetail(tabId, aavid, id) {
  const url = QC.PATHS.detail + '?adid=' + encodeURIComponent(id) + '&aavid=' + encodeURIComponent(aavid);
  const payload = await fetchJson(tabId, url, 'GET');
  const detail = payload.data && payload.data.adDetailInfo ? payload.data.adDetailInfo : null;
  if (!detail) throw new Error('详情接口没有返回 adDetailInfo');
  return detail;
}

/** 批量改 ROI：逐条看 data.results[].flag，HTTP 200 不代表每条都成功。 */
async function updateRoi(tabId, aavid, updates) {
  const body = JSON.stringify(QC.roiBody(updates));
  const url = QC.PATHS.roi + '?aavid=' + encodeURIComponent(aavid);
  const payload = await fetchJson(tabId, url, 'POST', body);
  const data = payload.data || {};
  const results = Array.isArray(data.results) ? data.results : [];
  const flags = {};
  const errors = {};
  results.forEach((item) => {
    if (!item || typeof item !== 'object') return;
    const target = item.object || {};
    const id = String(target.objectId || target.objectID || '');
    if (!id) return;
    flags[id] = item.flag === true;
    const message = item.message || item.errorMsg || item.toast;
    if (message) errors[id] = String(message);
  });
  const ids = updates.map((item) => String(item.id));
  const missing = ids.filter((id) => !Object.prototype.hasOwnProperty.call(flags, id));
  const failed = ids.filter((id) => flags[id] === false);
  const lines = ids.map((id) => {
    const state = flags[id] === true ? '成功' : missing.indexOf(id) >= 0 ? '无回执' : '失败';
    return id + ' ' + state + (errors[id] ? '（' + errors[id] + '）' : '');
  });
  return {
    ok: failed.length === 0 && missing.length === 0,
    flags,
    errors,
    text: lines.join('\n')
  };
}

/** 改预算 / 名称 / ROI：详情整包 → 只改目标字段 → 提交。 */
async function updatePlan(tabId, aavid, id, changes) {
  const detail = await fetchPlanDetail(tabId, aavid, id);
  const body = JSON.stringify(QC.buildUpdateBody(detail, changes));
  const url = QC.PATHS.update + '?aavid=' + encodeURIComponent(aavid);
  await fetchJson(tabId, url, 'POST', body);
  // 提交成功不代表平台吃下了：回读一次，对不上就当没成
  const after = QC.parseDetail(await fetchPlanDetail(tabId, aavid, id));
  const problems = [];
  if (changes.budget != null) {
    const want = Number(changes.budget);
    if (after.budget === null || Math.abs(after.budget - want) > 0.01) {
      problems.push('预算回读 ' + QC.money(after.budget) + ' 元，和目标的 ' + QC.money(want) + ' 元不一致');
    }
  }
  if (changes.roi != null) {
    const want = Number(changes.roi);
    if (after.roiTarget === null || Math.abs(after.roiTarget - want) > 0.001) {
      problems.push('ROI 回读 ' + QC.ratio(after.roiTarget) + '，和目标的 ' + QC.ratio(want) + ' 不一致');
    }
  }
  if (changes.name != null) {
    const want = String(changes.name).trim();
    if (after.name !== want) problems.push('名称回读「' + after.name + '」，和目标「' + want + '」不一致');
  }
  return {
    ok: problems.length === 0,
    text: [
      '计划 ' + after.name + '（' + after.id + '）',
      '预算 ' + QC.money(after.budget) + ' 元',
      'ROI 目标 ' + QC.ratio(after.roiTarget),
      '状态 ' + after.status
    ].concat(problems).join('\n'),
    detail: after
  };
}

async function deletePlans(tabId, aavid, ids) {
  const body = JSON.stringify(QC.batchOperationBody(ids, QC.OPT_DELETE));
  const url = QC.PATHS.batch + '?aavid=' + encodeURIComponent(aavid);
  await fetchJson(tabId, url, 'POST', body);
  // 删除是软删除：回读详情看 adDeliveryName 有没有变成「已删除」
  const lines = [];
  let ok = true;
  for (const id of ids) {
    try {
      const after = QC.parseDetail(await fetchPlanDetail(tabId, aavid, id));
      const gone = after.status.indexOf('已删除') >= 0;
      if (!gone) ok = false;
      lines.push(id + ' ' + (gone ? '已删除' : '仍是「' + after.status + '」'));
    } catch (error) {
      ok = false;
      lines.push(id + ' 回读失败：' + errorText(error));
    }
  }
  return { ok, text: '提交删除 ' + ids.length + ' 条\n' + lines.join('\n') };
}

async function loadPlanLogs(tabId, aavid, id, days) {
  const params = QC.logQuery(id, aavid, days);
  const query = Object.keys(params).map((key) => encodeURIComponent(key) + '=' + encodeURIComponent(params[key])).join('&');
  const payload = await fetchJson(tabId, QC.PATHS.logs + '?' + query, 'GET');
  return QC.logRows(payload.data || {});
}

/** 模板重放：拿上一次抓到的请求体，改完再发，用于网页上能点、但没做专门入口的动作。 */
async function runApi(tabId, aavid, request) {
  const path = String(request.path || '').split('?')[0];
  const method = String(request.method || 'POST').toUpperCase();
  const list = await loadApis();
  const template = list.find((item) => item.path === path && (item.method || 'POST') === method);
  let url = request.url || (template && template.url) || '';
  if (!url) {
    url = path + (aavid ? '?aavid=' + encodeURIComponent(aavid) : '');
  }
  let body = request.body;
  if (body === undefined || body === null || body === '') {
    body = method === 'GET' ? undefined : template && template.body;
  }
  const reply = await pageFetch(tabId, { url, method, body });
  return {
    ok: !!reply.ok,
    http: reply.http || 0,
    text: String(reply.text || reply.error || '').slice(0, 20000)
  };
}

/* ---------------------------------------------------------------- 消息 */

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || !msg.type) return undefined;

  // 页面钩子抓到的请求（content script 转过来的），和 webRequest 那条路互为备份
  if (msg.type === 'captured') {
    if (!msg.url || !msg.body) return undefined;
    if (!msg.url.includes('list-required')) {
      // 不是计划列表，但也是 /ad/api/ 的签名请求 → 存成模板，接口控制台能重放
      if (String(msg.url).includes('/ad/api/')) {
        rememberApi(String(msg.url), String(msg.body), msg.method);
      }
      return undefined;
    }
    if (capture && capture.url === msg.url && capture.body === msg.body && Date.now() - capture.at < 1500) {
      return undefined;
    }
    capture = {
      url: String(msg.url),
      body: String(msg.body),
      method: String(msg.method || 'POST').toUpperCase(),
      headers: msg.headers || null,
      at: Date.now(),
      tabId: sender && sender.tab ? sender.tab.id : -1,
      from: 'page'
    };
    api.storage.local.set({ [K_CAPTURE]: capture });
    post({ type: 'capture', at: capture.at });
    return undefined;
  }

  if (msg.type === 'state') {
    Promise.all([cachedCapture(), api.storage.local.get(K_RESULT)]).then(([cap, stored]) => {
      sendResponse({
        capture: cap ? { at: cap.at, url: cap.url, from: cap.from || 'webRequest' } : null,
        result: stored[K_RESULT] || null,
        running,
        progress
      });
    });
    return true;
  }

  if (msg.type === 'query') {
    runQuery(msg.options || {})
      .then((result) => sendResponse({ ok: true, result }))
      .catch((error) => sendResponse({ ok: false, error: error && error.message ? error.message : String(error) }));
    return true;
  }

  /* ------------------------------------------------------------ 写操作 */

  if (msg.type === 'plan:detail') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => fetchPlanDetail(tab.id, aavid, msg.id))
      .then((detail) => sendResponse({ ok: true, detail: QC.parseDetail(detail) }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'plan:logs') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => loadPlanLogs(tab.id, aavid, msg.id, msg.days || 1))
      .then((rows) => sendResponse({ ok: true, rows }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'plan:roi') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => updateRoi(tab.id, aavid, msg.updates || []))
      .then((reply) => sendResponse({ ok: reply.ok, text: reply.text, flags: reply.flags, errors: reply.errors }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'plan:update') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => updatePlan(tab.id, aavid, msg.id, msg.changes || {}))
      .then((reply) => sendResponse({ ok: true, text: reply.text, detail: reply.detail }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'plan:delete') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => deletePlans(tab.id, aavid, msg.ids || []))
      .then((reply) => sendResponse({ ok: reply.ok, text: reply.text }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'api:list') {
    loadApis()
      .then((list) => sendResponse({
        ok: true,
        items: list.map((item) => ({
          path: item.path,
          method: item.method || 'POST',
          at: item.at || 0,
          body: String(item.body || '').slice(0, 8000)
        }))
      }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'api:run') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => runApi(tab.id, aavid, msg.request || {}))
      .then((reply) => sendResponse(reply))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'settings') {
    getSettings().then((settings) => sendResponse({ ok: true, settings }));
    return true;
  }

  if (msg.type === 'settings:set') {
    getSettings().then(async (settings) => {
      const next = Object.assign({}, settings, msg.patch || {});
      await api.storage.local.set({ [K_SETTINGS]: next });
      sendResponse({ ok: true, settings: next });
    });
    return true;
  }

  if (msg.type === 'apis') {
    loadApis().then((list) => sendResponse({ ok: true, count: list.length, paths: list.map((item) => item.path) }));
    return true;
  }

  if (msg.type === 'clearApis') {
    apiCache = [];
    api.storage.local.set({ [K_APIS]: [] }).then(() => sendResponse({ ok: true }));
    return true;
  }

  if (msg.type === 'clear') {
    capture = null;
    setBadge(0);
    api.storage.local.remove([K_CAPTURE, K_RESULT]).then(() => sendResponse({ ok: true }));
    return true;
  }

  if (msg.type === 'openOptions') {
    try {
      api.runtime.openOptionsPage();
      sendResponse({ ok: true });
    } catch (error) {
      sendResponse({ ok: false, error: String(error) });
    }
    return undefined;
  }

  if (msg.type === 'openPanel') {
    api.tabs.create({ url: api.runtime.getURL('panel.html') }).then(() => sendResponse({ ok: true }));
    return true;
  }

  if (msg.type === 'tabInfo') {
    findTab()
      .then(async (tab) => {
        let aavid = '';
        const match = /[?&]aavid=(\d+)/.exec(tab.url || '');
        if (match) aavid = match[1];
        sendResponse({ ok: true, url: tab.url, aavid });
      })
      .catch((error) => sendResponse({ ok: false, error: error.message }));
    return true;
  }

  return undefined;
});
