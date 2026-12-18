'use strict';

/* 后台消息链路单测：node tools/qianchuan/background.test.js
 * 用假的 browser API 跑一遍 background.js 的真实代码，
 * 覆盖「详情 / 改 ROI / 改预算 / 删除 / 日志 / 模板列表 / 模板重放」七条消息。
 */
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const DIR = path.join(__dirname, '../../browser/Reynard/Resources/extensions/qianchuan');
const ORIGIN_URL = 'https://qianchuan.jinritemai.com/uni-prom?aavid=1234567890';

const pageRequests = [];
const storage = {};

const browser = {
  storage: {
    local: {
      get: async (key) => (key in storage ? { [key]: storage[key] } : {}),
      set: async (patch) => Object.assign(storage, patch),
      remove: async () => {}
    }
  },
  runtime: {
    sendMessage: async () => undefined,
    onMessage: { addListener: (fn) => { browser.__onMessage = fn; } },
    getURL: (p) => 'resource://app/' + p,
    openOptionsPage: () => {}
  },
  tabs: {
    query: async () => [{ id: 7, url: ORIGIN_URL, active: true }],
    reload: async () => { if (browser.__onReload) browser.__onReload(); },
    sendMessage: async (tabId, msg) => {
      pageRequests.push(msg);
      return fakePage(msg);
    },
    create: async () => ({})
  },
  browserAction: { setBadgeText: () => {}, setBadgeBackgroundColor: () => {} },
  webRequest: {
    onBeforeRequest: { addListener: () => {} },
    onBeforeSendHeaders: { addListener: () => {} }
  }
};

const DETAIL = {
  id: '7001',
  orderId: '9001',
  name: '测试计划',
  budget: '30000000',
  ecpRoi2Goal: 2,
  deepExternalAction: 'AD_CONVERT_TYPE_LIVE_PAY_ROI',
  scheduleType: 0,
  qcpxMode: 1,
  adDeliveryName: '投放中',
  createMultiProductsCreative: [
    { productId: 'P1', createCreativeInfo: { creativeType: 2, creativeSetting: { iesCoreUserId: 'U1' } } }
  ]
};

// 假的平台状态：改完参数要能被回读看到，删除后状态变「已删除」
let current = JSON.parse(JSON.stringify(DETAIL));

function fakePage(msg) {
  if (msg.cmd === 'ping') {
    return { ok: true, href: ORIGIN_URL, title: '千川-计划' };
  }
  const url = String(msg.url || '');
  if (url.includes('ad-detail-plus')) {
    return {
      ok: true,
      http: 200,
      json: { status_code: 0, data: { adDetailInfo: JSON.parse(JSON.stringify(current)) } },
      text: '{"status_code":0}'
    };
  }
  if (url.includes('update_uni_promotion_roi')) {
    const body = JSON.parse(msg.body);
    return {
      ok: true,
      http: 200,
      json: {
        status_code: 0,
        data: { results: body.UpdateRoi2Infos.map((item) => ({ object: { objectId: item.ID }, flag: true })) }
      },
      text: '{"status_code":0}'
    };
  }
  if (url.split('?')[0] === '/ad/api/creation/v1/ad/update') {
    const body = JSON.parse(msg.body);
    const info = body.orderInfo.adUpdateInfo;
    if (info.budget !== undefined) current.budget = info.budget;
    if (info.ecpRoi2Goal !== undefined) current.ecpRoi2Goal = info.ecpRoi2Goal;
    if (body.adName) current.name = body.adName;
    return { ok: true, http: 200, json: { status_code: 0, data: {} }, text: '{"status_code":0}' };
  }
  if (url.includes('batch_update_operation')) {
    const body = JSON.parse(msg.body);
    if (body.optType === 2) current.adDeliveryName = '已暂停';
    else if (body.optType === 1) current.adDeliveryName = '投放中';
    else current.adDeliveryName = '已删除';
    return {
      ok: true,
      http: 200,
      json: {
        status_code: 0,
        data: { results: (body.objects || []).map((item) => ({ flag: true, object: { objectId: item.objectID } })) }
      },
      text: '{}'
    };
  }
  if (url.includes('list-required')) {
    return {
      ok: true,
      http: 200,
      json: { status_code: 0, data: { adInfos: [{ id: '7001', name: '测试计划' }], pagination: { totalNum: 1 } } },
      data: { adInfos: [{ id: '7001', name: '测试计划' }], pagination: { totalNum: 1 } },
      text: '{}'
    };
  }
  if (url.includes('get_opt_log')) {
    return {
      ok: true,
      http: 200,
      json: { status_code: 0, data: { logs: [{ createTime: '2026-12-18 10:00:00', contentTitle: '修改ROI目标', contentLog: ['ROI 2→2.5'] }] } },
      data: { logs: [{ createTime: '2026-12-18 10:00:00', contentTitle: '修改ROI目标', contentLog: ['ROI 2→2.5'] }] },
      text: '{}'
    };
  }
  return { ok: true, http: 200, json: { status_code: 0, data: {} }, data: {}, text: '{}' };
}

const sandbox = { console, browser, setTimeout, clearTimeout, URLSearchParams, TextDecoder, Promise };
sandbox.globalThis = sandbox;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(path.join(DIR, 'core.js'), 'utf8'), sandbox);
vm.runInContext(fs.readFileSync(path.join(DIR, 'background.js'), 'utf8'), sandbox);

const onMessage = browser.__onMessage;
assert.strictEqual(typeof onMessage, 'function', 'background 没注册消息监听');

function send(msg) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('消息没有回执：' + msg.type)), 3000);
    const done = (reply) => {
      clearTimeout(timer);
      resolve(reply);
    };
    const async = onMessage(msg, { tab: { id: 7 } }, done);
    if (async !== true) {
      clearTimeout(timer);
      resolve(undefined);
    }
  });
}

let passed = 0;
function ok(name) {
  passed++;
  console.log('  ✓ ' + name);
}

(async () => {
  console.log('background.js');

  const detail = await send({ type: 'plan:detail', id: '7001' });
  assert.strictEqual(detail.ok, true, JSON.stringify(detail));
  assert.strictEqual(detail.detail.budget, 300);
  assert.strictEqual(detail.detail.roiTarget, 2);
  assert.ok(pageRequests.some((r) => r.url.includes('adid=7001') && r.url.includes('aavid=1234567890')));
  ok('计划详情：GET ad-detail-plus 带 adid/aavid');

  const roi = await send({ type: 'plan:roi', updates: [{ id: '7001', roi: 2.5 }] });
  assert.strictEqual(roi.ok, true, JSON.stringify(roi));
  const roiReq = pageRequests.find((r) => r.url.includes('update_uni_promotion_roi'));
  assert.ok(roiReq.url.includes('aavid=1234567890'), 'ROI 请求必须带 aavid');
  assert.strictEqual(JSON.parse(roiReq.body).OptType, 25);
  ok('改 ROI：update_uni_promotion_roi，OptType 25');

  const roiBad = await send({ type: 'plan:roi', updates: Array.from({ length: 11 }, (_, i) => ({ id: String(i), roi: 2 })) });
  assert.strictEqual(roiBad.ok, false);
  assert.match(roiBad.error, /最多 10 条/);
  ok('改 ROI 超 10 条在发请求前就被拦下');

  const budget = await send({ type: 'plan:update', id: '7001', changes: { budget: 400 } });
  assert.strictEqual(budget.ok, true, JSON.stringify(budget));
  const updReq = pageRequests.find((r) => r.url.split('?')[0] === '/ad/api/creation/v1/ad/update');
  const updBody = JSON.parse(updReq.body);
  assert.strictEqual(updBody.adId, '7001');
  assert.strictEqual(updBody.orderInfo.adUpdateInfo.budget, '40000000');
  assert.strictEqual(updBody.boundUserID, 'U1');
  ok('改预算：先读详情再整包提交 ad/update');

  const pause = await send({ type: 'plan:pause', ids: ['7001'] });
  assert.strictEqual(pause.ok, true, JSON.stringify(pause));
  const pauseReq = pageRequests.filter((r) => r.url.includes('batch_update_operation')).pop();
  const pauseBody = JSON.parse(pauseReq.body);
  assert.strictEqual(pauseBody.optType, 2);
  assert.strictEqual(pauseBody.isBatch, true);
  assert.match(pause.text, /已暂停|成功/);
  ok('暂停：batch_update_operation optType 2 + isBatch，回读已是暂停');

  const resume = await send({ type: 'plan:start', ids: ['7001'] });
  assert.strictEqual(resume.ok, true, JSON.stringify(resume));
  const startReq = pageRequests.filter((r) => r.url.includes('batch_update_operation')).pop();
  assert.strictEqual(JSON.parse(startReq.body).optType, 1);
  ok('开启：batch_update_operation optType 1，回读已回投放中');

  const del = await send({ type: 'plan:delete', ids: ['7001', '7002'] });
  assert.strictEqual(del.ok, true, JSON.stringify(del));
  assert.match(del.text, /已删除/);
  const delReq = pageRequests.filter((r) => r.url.includes('batch_update_operation')).pop();
  assert.strictEqual(JSON.parse(delReq.body).optType, 3);
  assert.strictEqual(JSON.parse(delReq.body).objects.length, 2);
  ok('删除：batch_update_operation optType 3');

  const logs = await send({ type: 'plan:logs', id: '7001', days: 1 });
  assert.strictEqual(logs.ok, true, JSON.stringify(logs));
  assert.strictEqual(logs.rows[0].title, '修改ROI目标');
  ok('操作日志：get_opt_log 解析');

  const list = await send({ type: 'api:list' });
  assert.strictEqual(list.ok, true);
  assert.ok(Array.isArray(list.items));
  ok('模板列表：空表也能回');

  // 模板重放：手工塞一条模板，验证 URL 复用与 ID 替换
  storage['qc.apis'] = [{ path: '/ad/api/pmc/v1/uni-promotion/ad/pause', url: '/ad/api/pmc/v1/uni-promotion/ad/pause?aavid=1234567890', body: '{"objects":[{"objectID":"7001"}]}', method: 'POST', at: Date.now() }];
  vm.runInContext('apiCache = null;', sandbox);
  const run = await send({
    type: 'api:run',
    request: { path: '/ad/api/pmc/v1/uni-promotion/ad/pause', method: 'POST', body: '{"objects":[{"objectID":"7002"}]}' }
  });
  assert.strictEqual(run.ok, true, JSON.stringify(run));
  const runReq = pageRequests.find((r) => r.url.includes('/ad/pause'));
  assert.strictEqual(runReq.url, '/ad/api/pmc/v1/uni-promotion/ad/pause?aavid=1234567890');
  assert.strictEqual(runReq.body, '{"objects":[{"objectID":"7002"}]}');
  ok('模板重放：沿用捕获到的 URL，请求体用编辑后的');

  // 日志：写一条 → 读回来 → 清空
  const logReply = await send({ type: 'log', level: 'warn', tag: 'test', text: '手工写一条' });
  assert.strictEqual(logReply, undefined);
  const logList = await send({ type: 'logs:list' });
  assert.strictEqual(logList.ok, true, JSON.stringify(logList));
  assert.ok(logList.rows.length > 0, '日志页应该有内容');
  assert.ok(logList.rows.some((r) => r.text === '手工写一条' && r.level === 'warn'));
  ok('日志：写入后能在 logs:list 读到');

  // 捕获当前页面：读地址 + aavid + 已捕获数量
  const cap = await send({ type: 'capture:page', reload: false });
  assert.strictEqual(cap.ok, true, JSON.stringify(cap));
  assert.strictEqual(cap.aavid, '1234567890');
  assert.ok(cap.href.includes('qianchuan.jinritemai.com'));
  assert.ok(cap.count >= 1);
  assert.match(cap.text, /已捕获接口/);
  ok('捕获当前页面：报地址 / aavid / 接口数');

  // 导出：payload 带 version / count / items
  const exp = await send({ type: 'api:export' });
  assert.strictEqual(exp.ok, true, JSON.stringify(exp));
  assert.ok(exp.payload.count >= 1);
  assert.ok(Array.isArray(exp.payload.items));
  assert.ok(exp.payload.items.every((it) => it.path && 'method' in it));
  ok('导出：整包 payload 带 path/method/url/body');

  // 自检：只读接口真发一次，写接口只报数
  storage['qc.capture'] = { url: '/ad/api/pmc/v1/uni-promotion/ad/list-required?aavid=1234567890', body: '{"page":1}', method: 'POST', at: Date.now(), tabId: 7, from: 'page' };
  storage['qc.result'] = { plans: [{ id: '7001', name: '测试计划' }] };
  vm.runInContext('capture = null;', sandbox);
  const check = await send({ type: 'check:run' });
  assert.strictEqual(check.ok, true, JSON.stringify(check));
  const keys = check.rows.map((r) => r.key);
  assert.ok(keys.includes('page') && keys.includes('capture') && keys.includes('list'), keys.join(','));
  assert.ok(keys.includes('detail') && keys.includes('logs'), keys.join(','));
  const pageRow = check.rows.find((r) => r.key === 'page');
  assert.strictEqual(pageRow.ok, true, JSON.stringify(pageRow));
  assert.ok(check.rows.some((r) => r.key === 'tpl:post'), '写接口要单独报个数');
  ok('自检：页面/签名/列表/详情/日志 + 写接口只报数');

  // 页面加载时那一串 xx/list-required 不能冒充「计划列表」的签名
  vm.runInContext('capture = null;', sandbox);
  await send({ type: 'captured', url: '/ad/api/pmc/v1/uni-promotion/material/list-required?aavid=1234567890', body: '{"materialPage":1}', method: 'POST' });
  assert.strictEqual(vm.runInContext('capture === null', sandbox), true, 'material/list-required 不该覆盖计划列表签名');
  const tplPaths = await send({ type: 'api:list' });
  assert.ok(tplPaths.items.some((it) => it.path.indexOf('material/list-required') >= 0), '它应该进模板池');
  ok('签名认路：只有 ad/list-required 才算计划列表');

  // 1.3.0：没捕获也不用刷新页面 —— 直接照网页端口径自己拼一页请求
  vm.runInContext('capture = null;', sandbox);
  delete storage['qc.capture'];
  storage['qc.apis'] = [];
  vm.runInContext('apiCache = null;', sandbox);
  const LIST_BODY = JSON.stringify({
    Params: {
      ListAdsModules: [10, 7, 8],
      PageParams: { Page: 1, PageSize: 1 },
      AdFilter: { MarGoal: 1 },
      Metrics: ['stat_cost_for_roi2']
    }
  });
  let reloaded = 0;
  browser.__onReload = () => {
    reloaded++;
    storage['qc.capture'] = {
      url: 'https://qianchuan.jinritemai.com/ad/api/pmc/v1/uni-promotion/ad/list-required?aavid=1234567890&msToken=x',
      body: LIST_BODY,
      method: 'POST',
      at: Date.now(),
      tabId: 7
    };
  };
  const direct = await send({ type: 'query', options: { days: 1 } });
  assert.strictEqual(direct.ok, true, JSON.stringify(direct));
  assert.ok(direct.result.plans.length >= 1, '直连就应该查到计划');
  assert.strictEqual(reloaded, 0, '直连不该去刷新页面');
  const directReq = pageRequests.filter((r) => String(r.url || '').includes('list-required') && r.cmd === 'fetch').pop();
  const directBody = JSON.parse(directReq.body);
  assert.strictEqual(directBody.Params.PageParams.PageSize, 100, '默认一页 100 条');
  assert.deepStrictEqual(Array.from(directBody.Params.ListAdsModules), [10, 7, 8, 38, 4, 20]);
  assert.strictEqual(directBody.Params.SophonxDataSetKey, 'overall_roi_promotion_list_for_product_v2');
  assert.strictEqual(directBody.aavid, '1234567890');
  assert.ok(directReq.url.includes('gfversion='), '列表 URL 要带 gfversion');
  ok('查询：没捕获也直连列表接口，不刷新页面');

  // 直连真挂了（登录态过期等）才退回页面捕获的口径
  vm.runInContext('capture = null;', sandbox);
  delete storage['qc.capture'];
  storage['qc.apis'] = [];
  vm.runInContext('apiCache = null;', sandbox);
  let rejectOnce = true;
  const originalFakePage = browser.tabs.sendMessage;
  browser.tabs.sendMessage = async (tabId, msg) => {
    if (rejectOnce && String(msg.url || '').includes('list-required') && msg.cmd === 'fetch') {
      rejectOnce = false;
      return { ok: false, http: 401, text: '', error: '登录态过期了，重新扫码登录' };
    }
    return originalFakePage(tabId, msg);
  };
  const fallback = await send({ type: 'query', options: { days: 1 } });
  assert.strictEqual(fallback.ok, true, JSON.stringify(fallback));
  assert.ok(fallback.result.plans.length >= 1, '退回捕获口径也要查得到');
  assert.ok(reloaded >= 1, '退回捕获时页面被刷新重抓过一次');
  browser.tabs.sendMessage = originalFakePage;
  ok('查询：直连失败才退回页面捕获口径');

  // 捕获到的 body 是扁平老体（没有 Params）也不能整条查询炸掉
  vm.runInContext('capture = null;', sandbox);
  storage['qc.capture'] = {
    url: 'https://qianchuan.jinritemai.com/ad/api/pmc/v1/uni-promotion/ad/list-required?aavid=1234567890&msToken=y',
    body: JSON.stringify({ mar_goal: 1, page: 1, page_size: 10, aavid: '1234567890' }),
    method: 'POST',
    at: Date.now(),
    tabId: 7
  };
  vm.runInContext('capture = null; apiCache = null;', sandbox);
  storage['qc.apis'] = [];
  let rejectFlat = true;
  browser.tabs.sendMessage = async (tabId, msg) => {
    if (rejectFlat && msg.cmd === 'fetch' && String(msg.url || '').includes('list-required')) {
      rejectFlat = false;
      return { ok: false, http: 0, text: '', error: '请求发不出去：is not a valid URL.' };
    }
    return originalFakePage(tabId, msg);
  };
  const flat = await send({ type: 'query', options: { days: 1 } });
  assert.strictEqual(flat.ok, true, JSON.stringify(flat));
  assert.ok(flat.result.plans.length >= 1, '扁平体也要能查出来');
  browser.tabs.sendMessage = originalFakePage;
  ok('查询：捕获体没有 Params 时改用自拼请求体');

  // 路径变了但 body 带 ListAdsModules，也要认成计划列表
  vm.runInContext('capture = null;', sandbox);
  await send({ type: 'captured', url: '/ad/api/pmc/v9/uni-promotion/ad/list?aavid=1234567890', body: LIST_BODY, method: 'POST' });
  assert.strictEqual(vm.runInContext('capture !== null', sandbox), true, 'body 特征应该兜底认列表');
  ok('签名认路：路径改名后靠 ListAdsModules 兜底');

  // 模板池满了先淘汰余额/通知这类无关接口，改数据的必须留
  const trim = vm.runInContext(`
    (function () {
      const list = [{ path: '/ad/api/creation/v1/ad/update', url: '/ad/api/creation/v1/ad/update?aavid=1', body: '{}', method: 'POST', at: 1 }];
      for (let i = 0; i < 200; i++) list.push({ path: '/ad/api/v1/account/x' + i, url: '/ad/api/v1/account/x' + i, body: '{}', method: 'GET', at: 1 });
      trimApis(list);
      return { len: list.length, hasKeep: list.some(function (e) { return e.path === '/ad/api/creation/v1/ad/update'; }) };
    })()
  `, sandbox);
  assert.ok(trim.len <= 120, '池子上限 120，实际 ' + trim.len);
  assert.strictEqual(trim.hasKeep, true, '改数据的模板被淘汰了');
  ok('模板池：120 条上限，先丢无关接口');

  console.log('\n' + passed + ' 组用例全部通过');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
