'use strict';

/* 千川扩展纯逻辑单测：node tools/qianchuan/core.test.js
 * 只测不碰浏览器 API 的部分（core.js），接口口径对着网页抓到的真实请求写。
 */
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const CORE = path.join(__dirname, '../../browser/Reynard/Resources/extensions/qianchuan/core.js');
const sandbox = { console };
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(CORE, 'utf8'), sandbox);
const QC = sandbox.QC;

// vm 里造出来的对象和这边的对象不同原型，deepStrictEqual 会误判，统一比 JSON
function eqJson(actual, expected) {
  assert.strictEqual(JSON.stringify(actual), JSON.stringify(expected));
}

let passed = 0;
function ok(name, fn) {
  fn();
  passed++;
  console.log('  ✓ ' + name);
}

console.log('core.js');

// ---------- 1.3.0：不靠捕获，自己造列表请求（2026-12-18 真机页面实测可直接发）
ok('listRequest 拼出网页端认的列表请求', () => {
  const req = QC.listRequest('1234567890', { page: 2, pageSize: 100, days: 1, bidType: 1 });
  assert.ok(req.url.indexOf('/ad/api/pmc/v1/uni-promotion/ad/list-required') === 0, req.url);
  assert.ok(req.url.indexOf('aavid=1234567890') > 0, req.url);
  assert.ok(req.url.indexOf('gfversion=1.0.1.2102') > 0, req.url);
  const body = JSON.parse(req.body);
  assert.strictEqual(body._origin_ajax_, 1);
  assert.strictEqual(body.UseNewChain, true);
  assert.strictEqual(body.aavid, '1234567890');
  assert.strictEqual(body.Params.PageParams.Page, 2);
  assert.strictEqual(body.Params.PageParams.PageSize, 100);
  assert.strictEqual(body.Params.AdFilter.SmartBidType, 1);
  assert.strictEqual(body.Params.AdFilter.MarGoal, 1);
  assert.strictEqual(body.Params.SophonxDataSetKey, 'overall_roi_promotion_list_for_product_v2');
  eqJson(body.Params.ListAdsModules, [10, 7, 8, 38, 4, 20]);
  eqJson(body.Params.Metrics, ['stat_cost_for_roi2', 'total_pay_order_gmv_for_roi2']);
  assert.ok(body.Params.AdFilter.DataTimeRange.StartTime && body.Params.AdFilter.DataTimeRange.EndTime);
});

ok('listRequest 不传 bidType 就不带 SmartBidType（全部）', () => {
  const body = JSON.parse(QC.listRequest('1234567890', { days: 7 }).body);
  assert.strictEqual(body.Params.AdFilter.SmartBidType, undefined);
});

ok('listRequest 没有 aavid 直接拒绝', () => {
  assert.throws(() => QC.listRequest('', {}), /aavid|账户 ID/);
});

ok('snapPageSize 只放行 10/20/50/100', () => {
  assert.strictEqual(QC.snapPageSize(100), 100);
  assert.strictEqual(QC.snapPageSize(50), 50);
  assert.strictEqual(QC.snapPageSize(37), 20);
  assert.strictEqual(QC.snapPageSize(5), 10);
  assert.strictEqual(QC.snapPageSize(999), 100);
  assert.strictEqual(QC.snapPageSize(0), 100);
  assert.strictEqual(QC.snapPageSize(undefined), 100);
});

// ---------- 列表查询（原有逻辑，防回归）
ok('buildBody 删掉 HavingFilter / DiscardTotalNum', () => {
  const raw = JSON.stringify({
    Params: {
      AdFilter: { SmartBidType: 1 },
      PageParams: { Page: 1, PageSize: 20 },
      HavingFilter: { IsZero: false },
      DiscardTotalNum: true
    },
    Token: 'keep'
  });
  const body = JSON.parse(QC.buildBody(raw, { page: 2, pageSize: 100, days: 7, bidType: 0 }));
  assert.strictEqual(body.Params.PageParams.Page, 2);
  assert.strictEqual(body.Params.PageParams.PageSize, 100);
  assert.strictEqual(body.Params.HavingFilter, undefined);
  assert.strictEqual(body.Params.DiscardTotalNum, undefined);
  assert.strictEqual(body.Params.AdFilter.SmartBidType, 0);
  assert.strictEqual(body.Token, 'keep');
});

// ---------- 预算单位
ok('预算 元 ↔ 1/100000 元', () => {
  assert.strictEqual(QC.budgetRaw(300), '30000000');
  assert.strictEqual(QC.budgetRaw(300.5), '30050000');
  assert.strictEqual(QC.budgetYuan('30000000'), 300);
  assert.strictEqual(QC.budgetYuan('bad'), null);
  assert.throws(() => QC.budgetRaw(-1), /有效数字/);
});

// ---------- 批量 ROI
ok('roiBody 口径与网页一致', () => {
  const body = QC.roiBody([{ id: '111', roi: 2.5 }]);
  eqJson(body, {
    ForceAsync: false,
    OptType: 25,
    UpdateRoi2Infos: [{ value: 2.5, ID: '111' }]
  });
});

ok('roiBody 一次最多 10 条', () => {
  const many = Array.from({ length: 11 }, (_, i) => ({ id: String(i + 1), roi: 2 }));
  assert.throws(() => QC.roiBody(many), /最多 10 条/);
  const ten = many.slice(0, 10);
  assert.strictEqual(QC.roiBody(ten).UpdateRoi2Infos.length, 10);
});

ok('roiBody 拒绝重复 / 非正数 / 空 ID', () => {
  assert.throws(() => QC.roiBody([{ id: '1', roi: 2 }, { id: '1', roi: 3 }]), /重复/);
  assert.throws(() => QC.roiBody([{ id: '1', roi: 0 }]), /大于 0/);
  assert.throws(() => QC.roiBody([{ id: '', roi: 2 }]), /ID 为空/);
  assert.throws(() => QC.roiBody([]), /没有要改/);
});

// ---------- 详情 → 更新 payload
function detail(overrides) {
  return Object.assign({
    id: '7001',
    orderId: '9001',
    name: '测试计划',
    budget: '30000000',
    ecpRoi2Goal: 2.0,
    deepExternalAction: 'AD_CONVERT_TYPE_LIVE_PAY_ROI',
    scheduleType: 0,
    qcpxMode: 1,
    smartBidType: 0,
    adDeliveryName: '投放中',
    autoManageCmd: { enableAigcCreative: true, enableStarCreative: false },
    createMultiProductsCreative: [
      {
        productId: 'P1',
        createCreativeInfo: { creativeType: 2, creativeSetting: { iesCoreUserId: 'U1' }, proceduralCreative: {} }
      }
    ]
  }, overrides || {});
}

ok('buildUpdateBody 只是把详情整包拼回去', () => {
  const payload = QC.buildUpdateBody(detail(), {});
  assert.strictEqual(payload.adId, '7001');
  assert.strictEqual(payload.orderId, '9001');
  assert.strictEqual(payload.boundUserID, 'U1');
  assert.strictEqual(payload.orderInfo.adUpdateInfo.budget, '30000000');
  assert.strictEqual(payload.orderInfo.adUpdateInfo.ecpRoi2Goal, 2);
  assert.strictEqual(payload.orderInfo.adUpdateInfo.QCPXMode, 1);
  eqJson(payload.orderInfo.productTagsMap, { P1: [17, 1] });
  assert.strictEqual(payload.orderInfo.createMultiProductsCreative.length, 1);
  assert.strictEqual(payload.orderInfo.adUpdateInfo.enableAigcCreative, true);
});

ok('buildUpdateBody 改预算 400 元', () => {
  const payload = QC.buildUpdateBody(detail(), { budget: 400 });
  assert.strictEqual(payload.orderInfo.adUpdateInfo.budget, '40000000');
});

ok('buildUpdateBody 预算改动不足 100 元就拒绝', () => {
  assert.throws(() => QC.buildUpdateBody(detail(), { budget: 350 }), /不能小于 100 元/);
});

ok('buildUpdateBody 改 ROI 与名称', () => {
  const payload = QC.buildUpdateBody(detail(), { roi: 2.6, name: '  新名字  ' });
  assert.strictEqual(payload.orderInfo.adUpdateInfo.ecpRoi2Goal, 2.6);
  assert.strictEqual(payload.adName, '新名字');
});

ok('buildUpdateBody 缺关键字段一律拒绝', () => {
  assert.throws(() => QC.buildUpdateBody(detail({ orderId: '' }), {}), /id\/orderId/);
  assert.throws(() => QC.buildUpdateBody(detail({ createMultiProductsCreative: [] }), {}), /createMultiProductsCreative/);
  const noUser = detail({
    createMultiProductsCreative: [{ productId: 'P1', createCreativeInfo: { creativeSetting: {} } }]
  });
  assert.throws(() => QC.buildUpdateBody(noUser, {}), /iesCoreUserId/);
  assert.throws(() => QC.buildUpdateBody(detail({ ecpRoi2Goal: null }), {}), /ROI/);
  assert.throws(() => QC.buildUpdateBody(detail(), { name: '   ' }), /名称不能为空/);
});

// ---------- 批量操作
ok('batchOperationBody 删除口径', () => {
  const body = QC.batchOperationBody(['1', '2', '2']);
  eqJson(body, {
    objects: [{ objectID: '1', type: 1 }, { objectID: '2', type: 1 }],
    optType: 3,
    isBatch: true
  });
});

ok('batchOperationBody 启停口径', () => {
  eqJson(QC.batchOperationBody(['7001'], QC.OPT_PAUSE), {
    objects: [{ objectID: '7001', type: 1 }],
    optType: 2,
    isBatch: true
  });
  eqJson(QC.batchOperationBody(['7001'], QC.OPT_RESUME), {
    objects: [{ objectID: '7001', type: 1 }],
    optType: 1,
    isBatch: true
  });
});

ok('batchResults 只认 results[].flag', () => {
  const reply = QC.batchResults(
    { status_code: 0, data: { results: [{ flag: true, object: { objectId: 'a' } }, { flag: false, object: { objectId: 'b' }, message: '计划已删除' }] } },
    ['a', 'b', 'c']
  );
  assert.strictEqual(reply.ok, false);
  assert.strictEqual(reply.flags.a, true);
  assert.strictEqual(reply.flags.b, false);
  assert.strictEqual(reply.errors.b, '计划已删除');
  assert.match(reply.lines.join('|'), /c 无回执/);
});

// ---------- 详情归一化
ok('parseDetail 归一化', () => {
  const row = QC.parseDetail(detail());
  assert.strictEqual(row.id, '7001');
  assert.strictEqual(row.budget, 300);
  assert.strictEqual(row.roiTarget, 2);
  assert.strictEqual(row.kind, 'running');
  assert.strictEqual(row.products.length, 1);
  assert.strictEqual(row.aigc, true);
});

// ---------- 日志
ok('logQuery 带 aavid 与当天范围', () => {
  const q = QC.logQuery('7001', '1234', 1);
  assert.strictEqual(q.objectID, '7001');
  assert.strictEqual(q.aavid, '1234');
  assert.match(q.startTime, / 00:00:00$/);
  assert.match(q.endTime, / 23:59:59$/);
});

ok('logRows 兼容数组与字符串', () => {
  const rows = QC.logRows({
    logs: [
      { createTime: '2026-12-18 10:00:00', contentTitle: '修改ROI目标', contentLog: ['ROI目标 2.00→2.50'] },
      { createTime: '2026-12-18 11:00:00', contentTitle: '修改预算', contentLog: '预算 300→350' }
    ]
  });
  assert.strictEqual(rows.length, 2);
  assert.strictEqual(rows[0].detail, 'ROI目标 2.00→2.50');
  assert.strictEqual(rows[1].detail, '预算 300→350');
  eqJson(QC.logRows({}), []);
});

// ---------- 模板替换
ok('substituteIds 把模板里的旧 ID 换成新 ID', () => {
  const text = '{"objects":[{"objectID":"111","type":1}],"optType":3}';
  const next = QC.substituteIds(text, ['111'], '222');
  assert.strictEqual(next, '{"objects":[{"objectID":"222","type":1}],"optType":3}');
  assert.strictEqual(QC.substituteIds(text, ['111'], ''), text);
});

// ---------- 汇总 / 体检不回归
ok('summarize / diagnose 正常', () => {
  const plans = [
    QC.normalizePlan({ id: '1', name: 'A', adDeliveryName: '投放中' }, { statCostForRoi2: 10, payOrderCount: 0 }),
    QC.normalizePlan({ id: '2', name: 'B', adDeliveryName: '投放中' }, {})
  ];
  const sum = QC.summarize(plans);
  assert.strictEqual(sum.count, 2);
  assert.strictEqual(sum.spend, 10);
  const diag = QC.diagnose(plans, { targetRoi: 2 });
  assert.ok(diag.rows.some((r) => r.reason === '有消耗没成交'));
  assert.ok(diag.rows.some((r) => r.reason === '投放中但零消耗'));
});

// ---------- 余额 / 汇总（2026-12-18 从真实账户抓到的口径）
ok('balanceUrl 带 aavid 和 gfversion', () => {
  const url = QC.balanceUrl('1000000000000001');
  assert.ok(url.indexOf('/ad/api/v1/account/finance/get-adv-balance') === 0);
  assert.ok(url.indexOf('aavid=1000000000000001') > -1);
  assert.ok(url.indexOf('gfversion=') > -1);
});

ok('parseBalance 按 1/100000 元换算', () => {
  const payload = { data: { balanceInfos: { '1': { valid: '49209000' } } } };
  assert.strictEqual(QC.parseBalance(payload), 492.09);
  assert.strictEqual(QC.parseBalance({ data: {} }), null);
});

ok('statsRequest 默认查当天消耗', () => {
  const req = QC.statsRequest('1000000000000001', {});
  assert.ok(req.url.indexOf('/ad/api/data/v1/common/statQuery') === 0);
  const body = JSON.parse(req.body);
  assert.strictEqual(body.DataSetKey, 'home_cost_total_prom');
  eqJson(body.Metrics, ['stat_cost']);
  eqJson(body.Dimensions, []);
  assert.ok(body.StartTime.indexOf('00:00:00') > 0);
  assert.ok(body.EndTime.indexOf('23:59:59') > 0);
  assert.strictEqual(body.Filters.Conditions[0].Values[0], '1000000000000001');
});

ok('parseStats 取 Totals 里的消耗/成交', () => {
  const payload = {
    data: {
      StatsData: {
        Totals: {
          stat_cost: { Value: 0.22 },
          total_pay_order_gmv_for_roi2: { Value: 1.5 }
        }
      }
    }
  };
  eqJson(QC.parseStats(payload), { cost: 0.22, gmv: 1.5 });
  eqJson(QC.parseStats({ data: {} }), { cost: null, gmv: null });
});

console.log('\n' + passed + ' 组用例全部通过');
