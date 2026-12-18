/* 千川计划助手 · 纯逻辑层
 * 不碰浏览器 API，便于用 node 直接跑测试。
 * 挂到 globalThis.QC。
 */
(function (root) {
  'use strict';

  var LIST_MARK = 'list-required';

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

  root.QC = {
    LIST_MARK: LIST_MARK,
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
