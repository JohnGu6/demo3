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
const K_LOGS = 'qc.logs';
const DEFAULT_SETTINGS = { days: 1, bidType: null, sort: 'spend', targetRoi: 2, overlay: true };
const ORIGIN = '*://qianchuan.jinritemai.com/*';
const PAGE_SIZE = 100;
const MAX_PAGES = 20;

let capture = null;
let running = false;
let progress = null;

/* ---------------------------------------------------------------- 日志
 * 手机上没法看 Xcode 控制台，所以把关键动作都记在扩展里：
 * 捕获到哪个接口、重放有没有成功、写操作回执对不对得上、端口连没连上。
 * 面板的「日志」页直接读这份，出问题复制出来就能定位。
 */

const MAX_LOGS = 400;
let logs = null;
let logFlushTimer = null;

async function loadLogs() {
  if (logs) return logs;
  const stored = await api.storage.local.get(K_LOGS);
  logs = Array.isArray(stored[K_LOGS]) ? stored[K_LOGS] : [];
  return logs;
}

function flushLogs() {
  logFlushTimer = null;
  const snapshot = logs || [];
  api.storage.local.set({ [K_LOGS]: snapshot.slice(0, MAX_LOGS) }).catch(() => {});
}

function log(level, tag, text) {
  const row = {
    at: Date.now(),
    level: String(level || 'info'),
    tag: String(tag || ''),
    text: String(text === undefined || text === null ? '' : text).slice(0, 800)
  };
  if (!logs) logs = [];
  logs.unshift(row);
  while (logs.length > MAX_LOGS) logs.pop();
  post({ type: 'log', row });
  if (!logFlushTimer) {
    logFlushTimer = setTimeout(flushLogs, 800);
  }
  return row;
}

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

// 只有这一个才是「计划列表」的签名请求。网页上还有 material/list-required、
// list-summary 等一串同样带 list-required 的接口，早先按子串判断会被它们覆盖，
// 结果查询和自检用的签名对不上号 → 改成按完整路径认。
const PLAN_LIST_PATH = '/ad/api/pmc/v1/uni-promotion/ad/list-required';
const MAX_TEMPLATES = 120;
// 这些路径是真正会动手改数据的，模板池满了也先留着
const KEEP_PATH = /(update_uni_promotion_roi|\/ad\/update$|batch_update_operation|ad-detail-plus|ad-detail-basic|get_opt_log|get_uni_prom_roi_opt_log|common\/statQuery|getUserConfAndDataSet|ad\/list-required|material\/list-required|shop-prom\/get-ad-info|pmc\/v1\/ad\/product\/list|ad\/create)/;

function pathOf(url) {
  return String(url || '').split('?')[0];
}

function isPlanList(url, body) {
  const path = pathOf(url);
  if (path === PLAN_LIST_PATH) return true;
  // 标准投放的列表（/ad/list-required）也是计划列表，但 material/list-required 不是
  if (/\/ad\/list-required$/.test(path) && path.indexOf('/material/') < 0) return true;
  // 路径以后要是再改，就按请求体的特征认：计划列表一定带 ListAdsModules
  return !!(body && String(body).indexOf('ListAdsModules') >= 0);
}

async function loadApis() {
  if (apiCache) return apiCache;
  const stored = await api.storage.local.get(K_APIS);
  apiCache = Array.isArray(stored[K_APIS]) ? stored[K_APIS] : [];
  return apiCache;
}

async function rememberApi(url, body, method) {
  const payload = body == null ? '' : String(body);
  if (payload.length > 20000) return;
  const path = pathOf(url);
  const verb = String(method || 'POST').toUpperCase();
  const list = await loadApis();
  const index = list.findIndex((entry) => entry.path === path && (entry.method || 'POST') === verb);
  if (index >= 0) list.splice(index, 1);
  list.unshift({ path, url, body: payload, method: verb, at: Date.now() });
  trimApis(list);
  apiCache = list;
  await api.storage.local.set({ [K_APIS]: list });
  if (index < 0) log('info', 'api', '捕获接口 ' + verb + ' ' + path);
  post({ type: 'apis', count: list.length });
}

// 页面一加载就会撒出去几十个跟投放无关的接口（余额、通知、押金…），
// 池子满了不能把它们留下、把改计划的挤掉。
function trimApis(list) {
  if (list.length <= MAX_TEMPLATES) return list;
  for (let i = list.length - 1; i >= 0 && list.length > MAX_TEMPLATES; i--) {
    if (!KEEP_PATH.test(list[i].path)) list.splice(i, 1);
  }
  while (list.length > MAX_TEMPLATES) list.pop();
  return list;
}

/* ---------------------------------------------------------------- 捕获 */

// 这些头浏览器不让 JS 设，抓了也放不回去
const HOP_HEADERS = /^(cookie|host|content-length|connection|origin|referer|accept-encoding|sec-|user-agent|:)/i;

let pendingHeaders = null;

api.webRequest.onBeforeRequest.addListener(
  (details) => {
    const body = decodeBody(details.requestBody);
    if (!String(details.url).includes('/ad/api/')) return undefined;
    rememberApi(details.url, body, details.method);
    if (!isPlanList(details.url, body)) return undefined;
    const changed = !capture || capture.url !== details.url || capture.body !== body;
    capture = {
      url: details.url,
      body,
      headers: pendingHeaders,
      at: Date.now(),
      tabId: details.tabId
    };
    api.storage.local.set({ [K_CAPTURE]: capture });
    if (changed) {
      log('info', 'capture', '计划列表请求已捕获（' + body.length + ' 字节）');
      post({ type: 'capture', at: capture.at }, details.tabId);
    }
    return undefined;
  },
  { urls: [ORIGIN], types: ['xmlhttprequest', 'other'] },
  ['requestBody', 'blocking']
);

api.webRequest.onBeforeSendHeaders.addListener(
  (details) => {
    if (!isPlanList(details.url)) return {};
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

// 查询/自检都从这里拿计划列表的签名：优先精确命中的捕获，其次模板池里同路径的那条，
// 最后才退回旧捕获（老版本可能存成了 material/list-required，自检会把这种错报出来）。
async function planListSource() {
  const cap = await cachedCapture();
  if (cap && isPlanList(cap.url, cap.body)) return cap;
  const list = await loadApis();
  const tpl = list.find((item) => item.path === PLAN_LIST_PATH && item.url && item.body);
  if (tpl) return { url: tpl.url, body: tpl.body, at: tpl.at, from: 'template' };
  return cap;
}

function wait(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/** 让页面把列表请求重新发一次（先刷新，宿主不支持就换 URL 重开）。 */
async function reloadTab(tab) {
  try {
    if (api.tabs.reload) {
      await api.tabs.reload(tab.id);
      return;
    }
  } catch (error) {
    log('warn', 'capture', '刷新页面失败：' + errorText(error));
  }
  try {
    if (api.tabs.update && tab.url) {
      await api.tabs.update(tab.id, { url: tab.url });
      return;
    }
  } catch (error) {
    log('warn', 'capture', '重开页面失败：' + errorText(error));
  }
  try {
    await api.tabs.sendMessage(tab.id, { cmd: 'reload' });
  } catch (error) {
    log('warn', 'capture', '页面没接住 reload：' + errorText(error));
  }
}

/**
 * 没捕获 / 签名过期时不要让用户自己去点页面：
 * 刷新一次，等页面把带签名的列表请求重新发出来。
 */
async function recapture(tab, reason) {
  log('warn', 'capture', (reason || '没有现成的列表请求') + ' → 自动刷新页面重抓');
  capture = null;
  await api.storage.local.remove(K_CAPTURE);
  await reloadTab(tab);
  for (let i = 0; i < 40; i++) {
    await wait(500);
    const cap = await cachedCapture();
    if (cap && isPlanList(cap.url, cap.body)) {
      log('info', 'capture', '刷新后抓到列表请求（' + String(cap.body || '').length + ' 字节）');
      return cap;
    }
  }
  throw new Error('自动刷新后还是没抓到列表请求：手动点浏览器刷新按钮，等计划列表出来再点「查询计划」');
}

async function runQuery(options) {
  if (running) throw new Error('正在查询中');
  // 只要千川页面开着、登录着，账户 ID 就能从地址栏拿到；列表请求自己造，
  // 不再等页面先发过一次列表请求（老版本卡在这里，面板才一直「还没捕获到接口」）
  const tab = await findTab();
  const account = String(options.aavid || '').replace(/[^0-9]/g, '') || (function () {
    const hit = /[?&]aavid=(\d+)/.exec(tab.url || '');
    return hit ? hit[1] : '';
  })();
  if (!account) throw new Error('没拿到账户 ID：先在千川打开某个账户的计划页（地址栏要带 aavid）');
  const aavid = account;
  running = true;
  progress = { page: 0, count: 0, totalNum: null };
  post({ type: 'progress', progress }, tab.id);

  const days = options.days || 1;
  const bidType = options.bidType === 0 || options.bidType === 1 ? options.bidType : null;
  const pageSize = QC.snapPageSize(options.pageSize || PAGE_SIZE);
  let direct = true;
  let source = null;

  try {
    const pages = [];
    for (let page = 1; page <= MAX_PAGES; page++) {
      let data;
      if (direct) {
        const req = QC.listRequest(aavid, { page, pageSize, days, bidType });
        try {
          const payload = await fetchJson(tab.id, req.url, 'POST', req.body);
          data = payload.data || {};
        } catch (error) {
          log('warn', 'query', '直连列表接口没通，退回页面捕获的口径：' + errorText(error));
          direct = false;
          source = (await planListSource()) || (await recapture(tab, '直连没通，改抓页面签名'));
        }
      }
      if (!direct) {
        // 捕获到的 body 什么形状都有（老接口扁平体、素材列表体都带 list-required 字样），
        // 拆不开就直接用自己拼的那份 —— 这个接口不带签名也认
        let body;
        try {
          body = QC.buildBody(source.body, { page, pageSize, days, bidType });
        } catch (shapeError) {
          log('warn', 'query', '捕获的请求体用不了（' + errorText(shapeError) + '），改用自拼的请求体');
          body = QC.listRequest(aavid, { page, pageSize, days, bidType }).body;
        }
        data = await replayPage(tab.id, source.url, body);
      }
      pages.push(data);
      log('debug', 'query', '第 ' + page + ' 页返回 ' + (Array.isArray(data.adInfos) ? data.adInfos.length : 0) + ' 条');
      const infos = Array.isArray(data.adInfos) ? data.adInfos : [];
      progress = {
        page,
        count: pages.reduce((sum, item) => sum + (Array.isArray(item.adInfos) ? item.adInfos.length : 0), 0),
        totalNum: data.pagination ? Number(data.pagination.totalNum) || null : null
      };
      post({ type: 'progress', progress }, tab.id);
      if (infos.length === 0) break;
      if (infos.length < pageSize) break;
    }

    const merged = QC.parsePages(pages);
    const summary = QC.summarize(merged.plans);
    const settings = await getSettings();
    const targetRoi = options.targetRoi != null ? Number(options.targetRoi) : settings.targetRoi;
    const diagnosis = QC.diagnose(merged.plans, { targetRoi });
    const result = {
      at: Date.now(),
      aavid,
      days,
      bidType,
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
  log('info', 'detail', '读计划详情 ' + id);
  // 网页端每次读详情都带 needCanDeliveryVerticalImage=1，少这个参数服务端会回页面壳（HTTP 200 但不是 JSON）
  const url = QC.PATHS.detail + '?adid=' + encodeURIComponent(id) + '&aavid=' + encodeURIComponent(aavid) + '&needCanDeliveryVerticalImage=1';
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
  const passed = failed.length === 0 && missing.length === 0;
  log(passed ? 'info' : 'error', 'roi', '改 ROI ' + ids.length + ' 条：' + lines.join('；'));
  return {
    ok: passed,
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
  log(problems.length === 0 ? 'info' : 'error', 'update', '改参数 ' + id + '：' + (problems.length ? problems.join('；') : '回读一致'));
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
  log(ok ? 'info' : 'error', 'delete', '删除 ' + ids.join(',') + '：' + lines.join('；'));
  return { ok, text: '提交删除 ' + ids.length + ' 条\n' + lines.join('\n') };
}

/** 启停：optType 1 开启 / 2 暂停。回执逐条看 flag，再回读详情确认状态真的翻了。 */
async function setPlansState(tabId, aavid, ids, optType) {
  const pause = Number(optType) === QC.OPT_PAUSE;
  const body = JSON.stringify(QC.batchOperationBody(ids, optType));
  const url = QC.PATHS.batch + '?aavid=' + encodeURIComponent(aavid);
  const payload = await fetchJson(tabId, url, 'POST', body);
  const result = QC.batchResults(payload, ids);
  const lines = result.lines.slice();
  let ok = result.ok;
  // 平台可能先回 flag、状态稍后才翻，所以只把「回读还停着」记成没过
  for (const id of ids) {
    if (result.flags[id] !== true) continue;
    try {
      const after = QC.parseDetail(await fetchPlanDetail(tabId, aavid, id));
      const state = after.status || '';
      const good = pause ? state.indexOf('暂停') >= 0 : state.indexOf('投放中') >= 0;
      if (!good) {
        ok = false;
        lines.push(id + ' 回读仍是「' + state + '」');
      }
    } catch (error) {
      lines.push(id + ' 回读失败：' + errorText(error));
    }
  }
  log(ok ? 'info' : 'error', pause ? 'pause' : 'start', (pause ? '暂停 ' : '开启 ') + ids.join(',') + '：' + lines.join('；'));
  return { ok, text: (pause ? '暂停 ' : '开启 ') + ids.length + ' 条\n' + lines.join('\n') };
}

/** 账户可用余额（元）。 */
async function fetchBalance(tabId, aavid) {
  const payload = await fetchJson(tabId, QC.balanceUrl(aavid), 'GET');
  log('info', 'balance', '账户余额 ' + QC.parseBalance(payload));
  return QC.parseBalance(payload);
}

/** 一段时间的消耗 / 净成交汇总。成交指标个别账户不认，就退回只查消耗。 */
async function fetchStats(tabId, aavid, start, end) {
  const first = QC.statsRequest(aavid, {
    start: start,
    end: end,
    metrics: ['stat_cost', 'total_pay_order_gmv_for_roi2']
  });
  try {
    const payload = await fetchJson(tabId, first.url, 'POST', first.body);
    return QC.parseStats(payload);
  } catch (error) {
    const fallback = QC.statsRequest(aavid, { start: start, end: end, metrics: ['stat_cost'] });
    const payload = await fetchJson(tabId, fallback.url, 'POST', fallback.body);
    const stats = QC.parseStats(payload);
    stats.gmv = null;
    return stats;
  }
}

async function loadPlanLogs(tabId, aavid, id, days) {
  const params = QC.logQuery(id, aavid, days);
  const query = Object.keys(params).map((key) => encodeURIComponent(key) + '=' + encodeURIComponent(params[key])).join('&');
  const payload = await fetchJson(tabId, QC.PATHS.logs + '?' + query, 'GET');
  const rows = QC.logRows(payload.data || {});
  log('info', 'logs', '计划 ' + id + ' 操作日志 ' + rows.length + ' 条');
  return rows;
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
  log(
    reply.ok ? 'info' : 'error',
    'api',
    method + ' ' + path + ' → HTTP ' + (reply.http || 0) + (reply.ok ? '' : ' ' + (reply.error || ''))
  );
  return {
    ok: !!reply.ok,
    http: reply.http || 0,
    text: String(reply.text || reply.error || '').slice(0, 20000)
  };
}

/* ---------------------------------------------------------------- 捕获当前页面 / 导出 */

async function pageInfo(tabId) {
  try {
    const probe = await api.tabs.sendMessage(tabId, { cmd: 'ping' });
    if (probe && probe.ok) {
      return { href: String(probe.href || ''), title: String(probe.title || '') };
    }
  } catch (error) {
    /* 页面还没加载助手脚本 */
  }
  return { href: '', title: '' };
}

/** 捕获当前千川页面：确认页面通不通、刷新让它重发请求、报已抓到的接口数。 */
async function capturePage(tabId, aavid, reload) {
  const info = await pageInfo(tabId);
  if (reload) {
    if (api.tabs.reload) {
      await api.tabs.reload(tabId);
    }
    log('info', 'capture', '已刷新当前页面，等它自己把接口重新发一遍');
  }
  const list = await loadApis();
  const href = info.href.length > 90 ? info.href.slice(0, 90) + '…' : info.href;
  const text =
    '当前页面 ' + (href || '(读不到地址)') +
    ' · aavid ' + (aavid || '无') +
    ' · 已捕获接口 ' + list.length + ' 个';
  log(list.length ? 'info' : 'warn', 'capture', text);
  return {
    href: info.href,
    title: info.title,
    aavid: aavid || '',
    count: list.length,
    reloaded: !!reload,
    text
  };
}

/** 导出全部接口模板（含完整请求体和带签名的 URL）。 */
async function exportApis() {
  const list = await loadApis();
  let version = '';
  try {
    if (api.runtime.getManifest) version = String(api.runtime.getManifest().version || '');
  } catch (error) {
    version = '';
  }
  return {
    version,
    exportedAt: Date.now(),
    count: list.length,
    items: list.map((item) => ({
      path: item.path,
      method: item.method || 'POST',
      url: item.url,
      at: item.at || 0,
      body: item.body || ''
    }))
  };
}

/* ---------------------------------------------------------------- 接口自检
 * 「这个接口现在到底能不能请求出去」：读接口靠真发一次（只读，安全），
 * 写接口不自动试跑（会真改数据），只报数量。
 */

async function firstPlanId() {
  try {
    const stored = await api.storage.local.get(K_RESULT);
    const result = stored[K_RESULT];
    if (result && Array.isArray(result.plans) && result.plans.length) {
      return String(result.plans[0].id || '');
    }
  } catch (error) {
    /* 没查过就是空 */
  }
  return '';
}

async function runCheck(tabId, aavid) {
  const rows = [];
  const push = (key, label, ok, detail, ms) => {
    rows.push({ key, label, ok: !!ok, detail: String(detail || ''), ms: ms || 0 });
  };
  const timed = async (key, label, fn) => {
    const started = Date.now();
    try {
      const detail = await fn();
      push(key, label, true, detail || '正常', Date.now() - started);
    } catch (error) {
      push(key, label, false, errorText(error), Date.now() - started);
    }
  };

  await timed('page', '页面通道', async () => {
    const info = await pageInfo(tabId);
    if (!info.href) throw new Error('页面没加载助手脚本：刷新千川页面再试');
    return info.href;
  });

  const source = await planListSource();
  const cap = source && isPlanList(source.url) ? source : null;
  // 1.3.0 起列表接口自己造请求，有没有捕获到页面请求都不影响查询，这行只当参考信息
  push(
    'capture',
    '页面请求捕获',
    true,
    cap
      ? (source.from === 'template' ? '模板池里的签名 · ' : '已捕获 · ') + new Date(cap.at).toLocaleTimeString() + '（可选，不影响查询）'
      : '没捕获，也不需要：1.3.0 直连列表接口',
    0
  );

  let planId = await firstPlanId();

  await timed('list', '计划列表请求', async () => {
    const req = QC.listRequest(aavid, { page: 1, pageSize: 10, days: 1, bidType: null });
    let data;
    try {
      const payload = await fetchJson(tabId, req.url, 'POST', req.body);
      data = payload.data || {};
    } catch (error) {
      if (!cap) throw error;
      let body;
      try {
        body = QC.buildBody(cap.body, { page: 1, pageSize: 10, days: 1, bidType: null });
      } catch (shapeError) {
        body = QC.listRequest(aavid, { page: 1, pageSize: 10, days: 1, bidType: null }).body;
      }
      data = await replayPage(tabId, cap.url, body);
    }
    const infos = Array.isArray(data.adInfos) ? data.adInfos : [];
    if (!planId && infos.length) planId = String(infos[0].id || '');
    const total = data.pagination ? Number(data.pagination.totalNum) || 0 : 0;
    return 'HTTP 200 · 本页 ' + infos.length + ' 条 · 共 ' + total + ' 条';
  });

  await timed('detail', '计划详情', async () => {
    if (!planId) throw new Error('没有计划 ID：先查询一次计划列表');
    const detail = QC.parseDetail(await fetchPlanDetail(tabId, aavid, planId));
    return detail.name + ' · ' + detail.status;
  });

  await timed('logs', '操作日志', async () => {
    if (!planId) throw new Error('没有计划 ID：先查询一次计划列表');
    const list = await loadPlanLogs(tabId, aavid, planId, 1);
    return '今天 ' + list.length + ' 条';
  });

  const templates = await loadApis();
  // 页面一加载就撒一堆余额/通知类 GET，抽样要挑跟投放有关的，别把名额浪费在它们身上
  const gets = templates
    .filter((item) => (item.method || 'POST') === 'GET' && item.url)
    .sort((a, b) => (KEEP_PATH.test(b.path) ? 1 : 0) - (KEEP_PATH.test(a.path) ? 1 : 0))
    .slice(0, 5);
  for (const item of gets) {
    await timed('tpl:' + item.path, 'GET 模板 ' + item.path, async () => {
      const reply = await runApi(tabId, aavid, { path: item.path, method: 'GET' });
      if (!reply.ok) throw new Error('HTTP ' + reply.http + ' ' + reply.text.slice(0, 80));
      return 'HTTP ' + reply.http;
    });
  }
  // 数据接口是 POST 但只读，正好用来验证「POST 能不能发出去」，不会改任何东西
  await timed('stat', '数据接口 POST', async () => {
    const tpl = templates.find((item) => /common\/statQuery/.test(item.path || '') && item.body);
    if (!tpl) throw new Error('还没有 statQuery 模板：在千川打开一次计划的「数据」让它自己发一次');
    const reply = await runApi(tabId, aavid, { path: tpl.path, method: 'POST', body: tpl.body });
    if (!reply.ok) throw new Error('HTTP ' + reply.http + ' ' + reply.text.slice(0, 80));
    return 'HTTP ' + reply.http + ' · ' + reply.text.length + ' 字节';
  });

  const posts = templates.filter((item) => (item.method || 'POST') === 'POST');
  if (posts.length) {
    push('tpl:post', '写操作模板', true, posts.length + ' 个（不自动试跑，避免真改数据）', 0);
  }
  // 启停口径是 2026-12-18 在真实列表上点出来的，这里只核对常量和模板，绝不真发
  const batchTpl = templates.find((item) => /batch_update_operation/.test(item.path || ''));
  push(
    'opt',
    '启停口径',
    true,
    '暂停 optType ' + QC.OPT_PAUSE + ' / 开启 optType ' + QC.OPT_RESUME +
      (batchTpl ? ' · 已有批量模板' : ' · 还没有批量模板（点一次暂停/开启就会记下来）'),
    0
  );

  const passed = rows.filter((row) => row.ok).length;
  // 只报总分等于没说：把挂掉的那几行连同原因写进日志，手机上复制出来就能定位
  rows
    .filter((row) => !row.ok)
    .forEach((row) => log('warn', 'check', '❌ ' + row.label + ' · ' + row.detail));
  log(passed === rows.length ? 'info' : 'warn', 'check', '接口自检 ' + passed + '/' + rows.length + ' 通过');
  return rows;
}

/* ---------------------------------------------------------------- 消息 */

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || !msg.type) return undefined;

  // 页面钩子抓到的请求（content script 转过来的），和 webRequest 那条路互为备份
  if (msg.type === 'captured') {
    if (!msg.url || !msg.body) return undefined;
    if (!isPlanList(msg.url, msg.body)) {
      // 不是计划列表，但也是 /ad/api/ 的签名请求 → 存成模板，接口控制台能重放
      if (String(msg.url).includes('/ad/api/')) {
        rememberApi(String(msg.url), String(msg.body), msg.method);
      }
      return undefined;
    }
    if (capture && capture.url === msg.url && capture.body === msg.body) {
      // 同样的请求又发了一遍（翻页、切 tab），刷个时间就行，不重复写日志
      capture.at = Date.now();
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

  if (msg.type === 'plan:pause' || msg.type === 'plan:start') {
    const optType = msg.type === 'plan:pause' ? QC.OPT_PAUSE : QC.OPT_RESUME;
    currentTabAndAavid()
      .then(({ tab, aavid }) => setPlansState(tab.id, aavid, msg.ids || [], optType))
      .then((reply) => sendResponse({ ok: reply.ok, text: reply.text }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'account:balance') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => fetchBalance(tab.id, aavid))
      .then((balance) => sendResponse({ ok: true, balance: balance }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'stats:day') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => fetchStats(tab.id, aavid, msg.start, msg.end))
      .then((stats) => sendResponse({ ok: true, stats: stats }))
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

  /* ------------------------------------------------------------ 日志 / 捕获 / 导出 */

  if (msg.type === 'log') {
    log(msg.level || 'info', msg.tag || 'ui', msg.text || '');
    return undefined;
  }

  if (msg.type === 'logs:list') {
    loadLogs()
      .then((rows) => sendResponse({ ok: true, rows: rows.slice(0, MAX_LOGS) }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'logs:clear') {
    logs = [];
    if (logFlushTimer) {
      clearTimeout(logFlushTimer);
      logFlushTimer = null;
    }
    flushLogs();
    sendResponse({ ok: true });
    return undefined;
  }

  if (msg.type === 'capture:page') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => capturePage(tab.id, aavid, !!msg.reload))
      .then((reply) => sendResponse(Object.assign({ ok: true }, reply)))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'check:run') {
    currentTabAndAavid()
      .then(({ tab, aavid }) => runCheck(tab.id, aavid))
      .then((rows) => sendResponse({ ok: true, rows }))
      .catch((error) => sendResponse({ ok: false, error: errorText(error) }));
    return true;
  }

  if (msg.type === 'api:export') {
    exportApis()
      .then((payload) => sendResponse({ ok: true, payload }))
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
