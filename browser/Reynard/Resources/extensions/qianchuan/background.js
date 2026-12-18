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

async function rememberApi(url, body) {
  if (!body || body.length > 20000) return;
  const path = url.split('?')[0];
  const list = await loadApis();
  const index = list.findIndex((entry) => entry.path === path);
  if (index >= 0) list.splice(index, 1);
  list.unshift({ path, url, body, at: Date.now() });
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
      rememberApi(details.url, body);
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

/* ---------------------------------------------------------------- 消息 */

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || !msg.type) return undefined;

  // 页面钩子抓到的请求（content script 转过来的），和 webRequest 那条路互为备份
  if (msg.type === 'captured') {
    if (!msg.url || !msg.body) return undefined;
    if (!msg.url.includes('list-required')) return undefined;
    if (capture && capture.url === msg.url && capture.body === msg.body && Date.now() - capture.at < 1500) {
      return undefined;
    }
    capture = {
      url: String(msg.url),
      body: String(msg.body),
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
