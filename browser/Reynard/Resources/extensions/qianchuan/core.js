/* 千川计划助手 · 纯逻辑层
 * 不碰浏览器 API，便于用 node 直接跑测试。
 * 挂到 globalThis.QC。
 */
(function (root) {
  'use strict';

  var LIST_MARK = 'list-required';
  var LIST_PATH = '/ad/api/pmc/v1/uni-promotion/ad/list-required';
  var LIST_GFVERSION = '1.0.1.2102';
  /* 平台只认这四个值，其它值直接回 {"status_code":3001,"message":"pageSize is invalid."}。 */
  var LIST_PAGE_SIZES = [10, 20, 50, 100];

  function snapPageSize(value) {
    var want = Number(value);
    if (!want || want <= 0) return 100;
    var pick = LIST_PAGE_SIZES[0];
    for (var i = 0; i < LIST_PAGE_SIZES.length; i++) {
      if (LIST_PAGE_SIZES[i] <= want) pick = LIST_PAGE_SIZES[i];
    }
    return pick;
  }

  /**
   * 不依赖捕获：按网页端自己的口径造一页列表请求。
   * 2026-12-18 在真实页面上直接同源 POST 验证过 —— 不需要 a_bogus / msToken / verifyFp，
   * 也不需要页面先发过一次请求（老版本要抓签名，这就是「还没捕获到接口」的根）。
   * 返回 { url, body }，body 是 JSON 字符串。
   */
  function listRequest(aavid, opts) {
    opts = opts || {};
    var account = String(aavid || '').replace(/[^0-9]/g, '');
    if (!account) throw new Error('缺少账户 ID（aavid）：先在千川打开某个账户的计划页');
    var filter = {
      AdlabScene: 0,
      MarGoal: 1,
      IsOverallRoi: 0,
      DataTimeRange: dataRange(opts.days || 1),
      UniPromShopFilter: { UniPromShopView: 1 }
    };
    if (opts.bidType === 0 || opts.bidType === 1) filter.SmartBidType = opts.bidType;
    var body = {
      _origin_ajax_: 1,
      UseNewChain: true,
      Params: {
        AdFilter: filter,
        Metrics: ['stat_cost_for_roi2', 'total_pay_order_gmv_for_roi2'],
        NeedRequestOptional: true,
        OrderBy: { Type: 2, Field: 'stat_cost_for_roi2' },
        ListAdsModules: [10, 7, 8, 38, 4, 20],
        SophonxDataSetKey: 'overall_roi_promotion_list_for_product_v2',
        PageParams: { Page: Math.max(1, Number(opts.page) || 1), PageSize: snapPageSize(opts.pageSize) }
      },
      aavid: account
    };
    return {
      url: LIST_PATH + '?aavid=' + encodeURIComponent(account) + '&gfversion=' + LIST_GFVERSION,
      body: JSON.stringify(body)
    };
  }

  function pad2(n) {
    return n < 10 ? '0' + n : '' + n;
  }

  function ymd(date) {
    return date.getFullYear() + '-' + pad2(date.getMonth() + 1) + '-' + pad2(date.getDate());
  }

  /** 和 App 里一致：今天往前 days-1 天，到今晚 23:59:59。 */
  function dataRange(days) {
    var span = days && days > 0 ? days : 1;
    var end = new Date();
    var start = new Date(end.getTime() - (span - 1) * 86400000);
    return { StartTime: ymd(start) + ' 00:00:00', EndTime: ymd(end) + ' 23:59:59' };
  }

  /**
   * 在页面捕获到的请求体基础上改出一页查询。
   * 三个参数必须处理，否则会漏数据：
   *  - HavingFilter.IsZero=false 会把零消耗计划整批过滤掉 → 直接删掉
   *  - DiscardTotalNum=true 时 totalNum 恒为 0 → 删掉
   *  - AdFilter.SmartBidType 0=控成本 1=放量，不传=全部
   */
  function buildBody(rawBody, opts) {
    opts = opts || {};
    var body;
    try {
      body = typeof rawBody === 'string' ? JSON.parse(rawBody) : JSON.parse(JSON.stringify(rawBody));
    } catch (e) {
      throw new Error('捕获的请求体不是 JSON');
    }
    var params = body && body.Params;
    if (!params || typeof params !== 'object') {
      throw new Error('捕获的请求体里没有 Params，页面结构可能变了');
    }
    var filter = params.AdFilter && typeof params.AdFilter === 'object' ? params.AdFilter : {};
    filter.DataTimeRange = dataRange(opts.days || 1);
    if (opts.bidType === 0 || opts.bidType === 1) {
      filter.SmartBidType = opts.bidType;
    } else {
      delete filter.SmartBidType;
    }
    params.AdFilter = filter;
    params.PageParams = { Page: opts.page || 1, PageSize: opts.pageSize || 100 };
    delete params.HavingFilter;
    delete params.DiscardTotalNum;
    params.OrderBy = { Type: 1, Field: 'create_time' };
    return JSON.stringify(body);
  }

  function num(value) {
    if (value === null || value === undefined || value === '') return null;
    if (typeof value === 'number') return value;
    var parsed = parseFloat(value);
    return isNaN(parsed) ? null : parsed;
  }

  function metric(metrics, keys) {
    for (var i = 0; i < keys.length; i++) {
      var key = keys[i];
      if (!Object.prototype.hasOwnProperty.call(metrics, key)) continue;
      var raw = metrics[key];
      var value = raw && typeof raw === 'object' ? raw.value : raw;
      var parsed = num(value);
      if (parsed !== null) return parsed;
    }
    return null;
  }

  var COST_KEYS = ['statCostForRoi2', 'stat_cost_for_roi2', 'statCost'];
  var ORDER_KEYS = ['payOrderCount', 'pay_order_count', 'totalPayOrderCountForRoi2', 'total_pay_order_count_for_roi2'];
  var GMV_KEYS = ['totalPayOrderGmvIncludeCouponForRoi2', 'total_pay_order_gmv_include_coupon_for_roi2', 'payOrderGmvForRoi2'];

  function kindOf(status) {
    var text = String(status || '');
    if (text.indexOf('投放中') >= 0) return 'running';
    if (text.indexOf('暂停') >= 0 || text.indexOf('关闭') >= 0) return 'paused';
    if (text.indexOf('预算') >= 0) return 'warning';
    return 'other';
  }

  function normalizePlan(item, metrics) {
    var stat = metrics || {};
    var spend = metric(stat, COST_KEYS);
    var gmv = metric(stat, GMV_KEYS);
    var orders = metric(stat, ORDER_KEYS);
    var roiGoal = item.roi2Goal && typeof item.roi2Goal === 'object' ? item.roi2Goal.value : item.roiGoal;
    var status = String(item.adDeliveryName || item.status || '未知');
    var plan = {
      id: String(item.id || ''),
      name: String(item.name || '未命名计划'),
      status: status,
      kind: kindOf(status),
      budget: num(item.budget),
      spend: spend,
      gmv: gmv,
      orders: orders,
      roiTarget: num(roiGoal),
      createTime: item.createTime ? String(item.createTime) : '',
      smartBidType: num(item.smartBidType)
    };
    // 真实 ROI = 成交金额 / 消耗；单单成本 = 消耗 / 订单数
    plan.roi = spend && spend > 0 && gmv !== null ? gmv / spend : null;
    plan.cpa = spend !== null && orders && orders > 0 ? spend / orders : null;
    return plan;
  }

  /** 把若干页原始返回合成一份计划表（按 id 去重）。 */
  function parsePages(pages) {
    var seen = Object.create(null);
    var plans = [];
    var totalNum = null;
    (pages || []).forEach(function (data) {
      if (!data) return;
      var infos = Array.isArray(data.adInfos) ? data.adInfos : [];
      var stats = data.adStatsMap && typeof data.adStatsMap === 'object' ? data.adStatsMap : {};
      if (totalNum === null && data.pagination) {
        var n = num(data.pagination.totalNum);
        if (n !== null) totalNum = n;
      }
      infos.forEach(function (item) {
        if (!item || typeof item !== 'object') return;
        var id = String(item.id || '');
        if (!id || seen[id]) return;
        var holder = stats[id];
        var metrics = holder && holder.metrics && typeof holder.metrics === 'object' ? holder.metrics : {};
        seen[id] = true;
        plans.push(normalizePlan(item, metrics));
      });
    });
    return { plans: plans, totalNum: totalNum };
  }

  /**
   * 体检：把需要人马上处理的计划挑出来。
   * opts.targetRoi 是用户自己的达标线（没有就只看结构性异常）。
   */
  function diagnose(plans, opts) {
    var target = opts && opts.targetRoi ? Number(opts.targetRoi) : null;
    var rows = [];
    (plans || []).forEach(function (plan) {
      if (plan.kind === 'warning') {
        rows.push({ id: plan.id, name: plan.name, level: 'critical', reason: '预算告急', hint: '余额或预算快用完，留意停投' });
      }
      if (plan.kind === 'running' && (plan.spend === null || plan.spend <= 0)) {
        rows.push({ id: plan.id, name: plan.name, level: 'critical', reason: '投放中但零消耗', hint: '检查出价 / 人群 / 素材审核' });
        return;
      }
      if (plan.kind === 'running' && target && plan.roi !== null && plan.roi < target) {
        rows.push({
          id: plan.id,
          name: plan.name,
          level: 'warn',
          reason: 'ROI 低于目标',
          hint: '实际 ' + plan.roi.toFixed(2) + ' < 目标 ' + target.toFixed(2)
        });
      }
      if (plan.kind === 'running' && plan.spend > 0 && (plan.orders === null || plan.orders <= 0)) {
        rows.push({ id: plan.id, name: plan.name, level: 'warn', reason: '有消耗没成交', hint: '消耗 ' + money(plan.spend) + '，0 单' });
      }
    });
    var order = { critical: 0, warn: 1, info: 2 };
    var rank = function (level) {
      return Object.prototype.hasOwnProperty.call(order, level) ? order[level] : 9;
    };
    rows.sort(function (a, b) { return rank(a.level) - rank(b.level); });
    return {
      rows: rows,
      critical: rows.filter(function (r) { return r.level === 'critical'; }).length,
      warn: rows.filter(function (r) { return r.level === 'warn'; }).length
    };
  }

  function summarize(plans) {
    var spend = 0;
    var gmv = 0;
    var orders = 0;
    var running = 0;
    var warning = 0;
    (plans || []).forEach(function (plan) {
      if (plan.spend) spend += plan.spend;
      if (plan.gmv) gmv += plan.gmv;
      if (plan.orders) orders += plan.orders;
      if (plan.kind === 'running') running++;
      if (plan.kind === 'warning') warning++;
    });
    return {
      count: (plans || []).length,
      spend: spend,
      gmv: gmv,
      orders: orders,
      roi: spend > 0 ? gmv / spend : null,
      running: running,
      warning: warning
    };
  }

  function money(value) {
    if (value === null || value === undefined) return '-';
    var fixed = Math.abs(value) >= 1000 ? value.toFixed(0) : value.toFixed(2);
    return String(fixed).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  }

  function ratio(value) {
    if (value === null || value === undefined) return '-';
    return value.toFixed(2);
  }

  function whole(value) {
    if (value === null || value === undefined) return '-';
    return String(Math.round(value));
  }

  var SORTS = {
    spend: function (a, b) { return (b.spend || 0) - (a.spend || 0); },
    roi: function (a, b) { return (b.roi === null ? -1 : b.roi) - (a.roi === null ? -1 : a.roi); },
    gmv: function (a, b) { return (b.gmv || 0) - (a.gmv || 0); },
    created: function (a, b) { return String(b.createTime).localeCompare(String(a.createTime)); }
  };

  /** 需要盯的计划：ROI 低于目标、零消耗、预算告警。 */
  function isAbnormal(plan) {
    if (!plan) return false;
    if (plan.kind === 'warning') return true;
    if (plan.spend === 0 || plan.spend === null) return true;
    if (plan.roiTarget !== null && plan.roiTarget > 0) {
      return plan.roi === null || plan.roi < plan.roiTarget;
    }
    return false;
  }

  function filterPlans(plans, options) {
    options = options || {};
    var keyword = (options.keyword || '').trim().toLowerCase();
    return (plans || []).filter(function (plan) {
      if (options.onlyRunning && plan.kind !== 'running') return false;
      if (options.onlyAbnormal && !isAbnormal(plan)) return false;
      if (keyword) {
        var haystack = (plan.name || '') + ' ' + (plan.id || '');
        if (haystack.toLowerCase().indexOf(keyword) < 0) return false;
      }
      return true;
    });
  }

  function sortPlans(plans, by) {
    var fn = SORTS[by] || SORTS.spend;
    return (plans || []).slice().sort(fn);
  }

  function csv(plans) {
    var head = ['计划ID', '计划名称', '状态', '消耗', '成交金额', '订单数', 'ROI', '目标ROI', '预算', '创建时间'];
    var lines = [head.join(',')];
    (plans || []).forEach(function (plan) {
      var row = [
        plan.id,
        plan.name,
        plan.status,
        plan.spend === null ? '' : plan.spend,
        plan.gmv === null ? '' : plan.gmv,
        plan.orders === null ? '' : plan.orders,
        plan.roi === null ? '' : plan.roi.toFixed(2),
        plan.roiTarget === null ? '' : plan.roiTarget,
        plan.budget === null ? '' : plan.budget,
        plan.createTime
      ];
      lines.push(row.map(escapeCsv).join(','));
    });
    return '\ufeff' + lines.join('\r\n');
  }

  function escapeCsv(value) {
    var text = value === null || value === undefined ? '' : String(value);
    if (/[",\r\n]/.test(text)) return '"' + text.replace(/"/g, '""') + '"';
    return text;
  }

  /* ------------------------------------------------------------ 写操作
   * 下面这些接口口径都来自网页端自己的请求，直接同源 fetch 就能用（不需要自己造签名）：
   *   GET  /ad/api/creation/v1/ad/ad-detail-plus?adid=&aavid=        计划详情
   *   POST /ad/api/pmc/v1/uni-promotion/ad/update_uni_promotion_roi  批量 ROI（≤10 条）
   *   POST /ad/api/creation/v1/ad/update?aavid=                      改预算/名称/ROI（必须整包）
   *   POST /ad/api/pmc/v1/batch_update_operation                     批量启停/删除
   *   GET  /ad/api/pmc/v1/ad/get_opt_log                             操作日志
   */

  var PATHS = {
    detail: '/ad/api/creation/v1/ad/ad-detail-plus',
    update: '/ad/api/creation/v1/ad/update',
    roi: '/ad/api/pmc/v1/uni-promotion/ad/update_uni_promotion_roi',
    batch: '/ad/api/pmc/v1/batch_update_operation',
    logs: '/ad/api/pmc/v1/ad/get_opt_log'
  };

  /* 账户余额 / 首页汇总：2026-12-18 在真实账户上抓到并直连验证过。
   * 余额单位是 1/100000 元（和预算同一个量纲）：49209000 → 492.09 元。 */
  var BALANCE_PATH = '/ad/api/v1/account/finance/get-adv-balance';
  var STATS_PATH = '/ad/api/data/v1/common/statQuery';
  var STATS_GFVERSION = '1.0.1.2102';
  var BALANCE_SCALE = 100000;

  function balanceUrl(aavid) {
    var account = String(aavid || '').replace(/[^0-9]/g, '');
    if (!account) throw new Error('缺少账户 ID（aavid）');
    return BALANCE_PATH + '?aavid=' + encodeURIComponent(account) + '&gfversion=' + STATS_GFVERSION;
  }

  /** data.balanceInfos["1"].valid 是现金账户可用余额。 */
  function parseBalance(payload) {
    var infos = payload && payload.data && payload.data.balanceInfos;
    if (!infos) return null;
    var pick = infos['1'] || infos['9'] || infos['10'] || null;
    if (!pick) return null;
    var valid = num(pick.valid);
    if (valid === null) return null;
    return valid / BALANCE_SCALE;
  }

  /** 首页「数据概览」用的是同一套 statQuery，不带 Dimensions 就是区间合计。 */
  function statsRequest(aavid, opts) {
    opts = opts || {};
    var account = String(aavid || '').replace(/[^0-9]/g, '');
    if (!account) throw new Error('缺少账户 ID（aavid）');
    var range = dataRange(1);
    var metrics = opts.metrics && opts.metrics.length ? opts.metrics : ['stat_cost'];
    var body = {
      StartTime: opts.start || range.StartTime,
      EndTime: opts.end || range.EndTime,
      DataSetKey: opts.dataset || 'home_cost_total_prom',
      Dimensions: opts.dimensions || [],
      Metrics: metrics,
      Filters: {
        ConditionRelationshipType: 1,
        Conditions: [
          { Field: 'advertiser_id', Operator: 7, Values: [account] },
          { Field: 'ecp_app_id', Operator: 7, Values: ['1', '2'] },
          { Field: 'query_self_data', Operator: 7, Values: ['off'] }
        ]
      }
    };
    return {
      url: STATS_PATH + '?aavid=' + encodeURIComponent(account) + '&gfversion=' + STATS_GFVERSION +
        '&reqFrom=data-summary-overall',
      body: JSON.stringify(body)
    };
  }

  /** data.StatsData.Totals 里每个指标是 {Value, ValueStr}。 */
  function parseStats(payload) {
    var totals = payload && payload.data && payload.data.StatsData && payload.data.StatsData.Totals;
    if (!totals) return { cost: null, gmv: null };
    function pick(key) {
      var item = totals[key];
      if (!item) return null;
      var value = item.Value;
      if (value === undefined) value = item.value;
      return num(value);
    }
    return { cost: pick('stat_cost'), gmv: pick('total_pay_order_gmv_for_roi2') };
  }

  var BATCH_ROI_MAX = 10;
  var BUDGET_SCALE = 100000;
  var MIN_BUDGET_DELTA = 100;
  /* 三个 optType 都是 2026-12-18 在真实千川列表上点出来的，不是猜的：
   *   1 开启（批量条「开启」，确认后直接发；计划已暂停时点）
   *   2 暂停（批量条「暂停」→「确定要暂停N条计划吗?」→ 确认）
   *   3 删除（「更多 → 删除」）
   * 请求体固定是 {"objects":[{"objectID":..,"type":1}],"optType":N,"isBatch":true}，
   * 返回 {"data":{"results":[{"flag":true,"object":{...}}]},"status_code":0}，
   * 所以只看 HTTP 200 会误判：必须逐条看 results[].flag。 */
  var OPT_RESUME = 1;
  var OPT_PAUSE = 2;
  var OPT_DELETE = 3;

  /** 预算：页面用 1/100000 元的整数串，300 元 → "30000000"。 */
  function budgetRaw(yuan) {
    var amount = num(yuan);
    if (amount === null || amount < 0) throw new Error('预算不是有效数字：' + yuan);
    return String(Math.round(amount * BUDGET_SCALE));
  }

  function budgetYuan(raw) {
    var amount = num(raw);
    if (amount === null) return null;
    return amount / BUDGET_SCALE;
  }

  /** 批量改 ROI：一次最多 10 条（平台硬限制，超了整批 3001 不写入）。 */
  function roiBody(updates) {
    var list = [];
    var seen = Object.create(null);
    (updates || []).forEach(function (item) {
      var id = String((item && item.id) || '').trim();
      var value = num(item && item.roi);
      if (!id) throw new Error('改 ROI：计划 ID 为空');
      if (value === null || value <= 0) throw new Error('改 ROI：目标必须是大于 0 的数字（' + id + '）');
      if (seen[id]) throw new Error('改 ROI：同一批里计划重复（' + id + '）');
      seen[id] = true;
      list.push({ value: value, ID: id });
    });
    if (!list.length) throw new Error('改 ROI：没有要改的计划');
    if (list.length > BATCH_ROI_MAX) {
      throw new Error('改 ROI：一次最多 ' + BATCH_ROI_MAX + ' 条，当前 ' + list.length + ' 条');
    }
    return { ForceAsync: false, OptType: 25, UpdateRoi2Infos: list };
  }

  function creativeList(detail) {
    var rows = detail && detail.createMultiProductsCreative;
    return Array.isArray(rows) ? rows : [];
  }

  /** 详情里绑定的抖音号（更新接口必须原样带回，否则 3001）。 */
  function boundUserId(detail) {
    var rows = creativeList(detail);
    for (var i = 0; i < rows.length; i++) {
      var info = rows[i] && rows[i].createCreativeInfo;
      var setting = info && info.creativeSetting;
      var value = setting && setting.iesCoreUserId;
      if (value) return String(value);
    }
    return '';
  }

  /**
   * 改预算 / 名称 / ROI 要提交完整 payload（只带片段会 3001），
   * 所以先读详情，再把详情原样拼回去，只改目标字段。
   */
  function buildUpdateBody(detail, changes) {
    changes = changes || {};
    if (!detail || typeof detail !== 'object') throw new Error('计划详情为空，改不了');
    var id = String(detail.id || '');
    var orderId = String(detail.orderId || '');
    if (!id || !orderId) throw new Error('计划详情缺 id/orderId，拒绝提交');
    var creatives = creativeList(detail);
    if (!creatives.length) throw new Error('计划详情缺 createMultiProductsCreative，拒绝提交');
    var bound = boundUserId(detail);
    if (!bound) throw new Error('计划详情缺 iesCoreUserId，拒绝提交');
    var productIds = [];
    creatives.forEach(function (item) {
      if (item && item.productId) productIds.push(String(item.productId));
    });
    if (!productIds.length) throw new Error('计划详情没有商品 ID，拒绝提交');

    var currentRoi = num(detail.ecpRoi2Goal);
    var targetRoi = changes.roi === undefined || changes.roi === null ? currentRoi : num(changes.roi);
    if (targetRoi === null || targetRoi <= 0) throw new Error('计划没有 ROI 目标，没法提交');

    var currentRaw = detail.budget === undefined || detail.budget === null ? '' : String(detail.budget);
    var targetRaw = currentRaw;
    if (changes.budget !== undefined && changes.budget !== null) {
      var want = num(changes.budget);
      if (want === null || want <= 0) throw new Error('预算必须是大于 0 的数字（元）');
      if (currentRaw) {
        var now = budgetYuan(currentRaw);
        if (now !== null && Math.abs(want - now) < MIN_BUDGET_DELTA) {
          throw new Error('预算单次调整不能小于 ' + MIN_BUDGET_DELTA + ' 元（当前 ' + money(now) + ' 元，目标 ' + money(want) + ' 元）');
        }
      }
      targetRaw = budgetRaw(want);
    }
    if (!targetRaw) throw new Error('计划详情没有预算，拒绝提交');

    var name = detail.name === undefined || detail.name === null ? '' : String(detail.name);
    if (changes.name !== undefined && changes.name !== null) {
      name = String(changes.name).trim();
      if (!name) throw new Error('计划名称不能为空');
    }

    var auto = detail.autoManageCmd && typeof detail.autoManageCmd === 'object' ? detail.autoManageCmd : {};
    var tags = {};
    productIds.forEach(function (pid) { tags[pid] = [17, 1]; });

    var updateInfo = {
      deepExternalAction: detail.deepExternalAction,
      overallROICostItems: [],
      ecpRoi2Goal: Number(targetRoi),
      budget: String(targetRaw),
      scheduleType: detail.scheduleType,
      QCPXMode: detail.qcpxMode,
      uniPromDeleteAllMaterials: false,
      enableAigcCreative: !!auto.enableAigcCreative,
      enableStarCreative: !!auto.enableStarCreative
    };

    return {
      adId: id,
      orderId: orderId,
      boundUserID: bound,
      adName: name,
      orderInfo: {
        creativeSetting: { iesCoreUserId: bound },
        productChannelMap: {},
        productTagsMap: tags,
        adUpdateInfo: updateInfo,
        createMultiProductsCreative: JSON.parse(JSON.stringify(creatives))
      }
    };
  }

  /** 批量操作：1 开启 / 2 暂停 / 3 删除，body 与网页端逐字一致（含 isBatch）。 */
  function batchOperationBody(ids, optType) {
    var objects = [];
    var seen = Object.create(null);
    (ids || []).forEach(function (id) {
      var text = String(id || '').trim();
      if (!text || seen[text]) return;
      seen[text] = true;
      objects.push({ objectID: text, type: 1 });
    });
    if (!objects.length) throw new Error('没有选中计划');
    return { objects: objects, optType: optType === undefined ? OPT_DELETE : optType, isBatch: true };
  }

  /** 逐条解析批量回执：data.results[].flag 才是真结果。 */
  function batchResults(payload, ids) {
    var data = payload && payload.data ? payload.data : {};
    var results = Array.isArray(data.results) ? data.results : [];
    var flags = Object.create(null);
    var errors = Object.create(null);
    results.forEach(function (item) {
      if (!item || typeof item !== 'object') return;
      var target = item.object || {};
      var id = String(target.objectId || target.objectID || '');
      if (!id) return;
      flags[id] = item.flag === true;
      var message = item.message || item.errorMsg || item.toast;
      if (message) errors[id] = String(message);
    });
    var wanted = (ids || []).map(function (id) { return String(id); });
    var lines = wanted.map(function (id) {
      if (flags[id] === true) return id + ' 成功';
      if (flags[id] === false) return id + ' 失败' + (errors[id] ? '（' + errors[id] + '）' : '');
      return id + ' 无回执';
    });
    return {
      flags: flags,
      errors: errors,
      lines: lines,
      ok: wanted.every(function (id) { return flags[id] === true; })
    };
  }

  function logQuery(id, aavid, days, pageSize) {
    var range = dataRange(days || 1);
    return {
      objectID: String(id || ''),
      startTime: range.StartTime,
      endTime: range.EndTime,
      currentPage: '1',
      pageSize: String(pageSize || 20),
      type: '1',
      aavid: String(aavid || '')
    };
  }

  /** 详情归一化：面板只认这一层字段，页面改结构也只改这里。 */
  function parseDetail(detail) {
    if (!detail || typeof detail !== 'object') throw new Error('详情接口没返回对象');
    var rows = creativeList(detail);
    var products = [];
    rows.forEach(function (item) {
      if (!item || typeof item !== 'object') return;
      products.push({
        id: String(item.productId || ''),
        creativeType: num(item.createCreativeInfo && item.createCreativeInfo.creativeType)
      });
    });
    return {
      id: String(detail.id || ''),
      name: String(detail.name || '未命名计划'),
      status: String(detail.adDeliveryName || detail.status || '未知'),
      kind: kindOf(detail.adDeliveryName || detail.status),
      budget: budgetYuan(detail.budget),
      roiTarget: num(detail.ecpRoi2Goal),
      scheduleType: detail.scheduleType === undefined ? null : num(detail.scheduleType),
      startTime: detail.startTime ? String(detail.startTime) : '',
      endTime: detail.endTime ? String(detail.endTime) : '',
      smartBidType: num(detail.smartBidType),
      createTime: detail.createTime ? String(detail.createTime) : '',
      products: products,
      creativeCount: rows.length,
      aigc: !!(detail.autoManageCmd && detail.autoManageCmd.enableAigcCreative),
      star: !!(detail.autoManageCmd && detail.autoManageCmd.enableStarCreative)
    };
  }

  function logRows(payload) {
    var rows = payload && payload.logs;
    if (!Array.isArray(rows)) return [];
    return rows.map(function (item) {
      var content = item && item.contentLog;
      var lines = [];
      if (Array.isArray(content)) lines = content.map(String);
      else if (content) lines = [String(content)];
      return {
        time: item && item.createTime ? String(item.createTime) : '',
        title: item && item.contentTitle ? String(item.contentTitle) : '',
        detail: lines.join('；')
      };
    });
  }

  /** 模板重放：把上一次抓到的请求体里的旧计划 ID 全部换成新的。 */
  function substituteIds(bodyText, oldIds, newId) {
    var text = String(bodyText || '');
    if (!newId) return text;
    var olds = Array.isArray(oldIds) ? oldIds : [oldIds];
    olds.forEach(function (old) {
      var from = String(old || '').trim();
      if (!from) return;
      text = text.split(from).join(String(newId));
    });
    return text;
  }

  root.QC = {
    LIST_MARK: LIST_MARK,
    LIST_PATH: LIST_PATH,
    LIST_PAGE_SIZES: LIST_PAGE_SIZES,
    snapPageSize: snapPageSize,
    listRequest: listRequest,
    PATHS: PATHS,
    BALANCE_PATH: BALANCE_PATH,
    STATS_PATH: STATS_PATH,
    balanceUrl: balanceUrl,
    parseBalance: parseBalance,
    statsRequest: statsRequest,
    parseStats: parseStats,
    BATCH_ROI_MAX: BATCH_ROI_MAX,
    BUDGET_SCALE: BUDGET_SCALE,
    MIN_BUDGET_DELTA: MIN_BUDGET_DELTA,
    OPT_RESUME: OPT_RESUME,
    OPT_PAUSE: OPT_PAUSE,
    OPT_DELETE: OPT_DELETE,
    budgetRaw: budgetRaw,
    budgetYuan: budgetYuan,
    roiBody: roiBody,
    buildUpdateBody: buildUpdateBody,
    batchOperationBody: batchOperationBody,
    batchResults: batchResults,
    logQuery: logQuery,
    parseDetail: parseDetail,
    logRows: logRows,
    substituteIds: substituteIds,
    buildBody: buildBody,
    dataRange: dataRange,
    parsePages: parsePages,
    normalizePlan: normalizePlan,
    summarize: summarize,
    diagnose: diagnose,
    sortPlans: sortPlans,
    filterPlans: filterPlans,
    isAbnormal: isAbnormal,
    csv: csv,
    money: money,
    ratio: ratio,
    whole: whole,
    kindOf: kindOf
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
