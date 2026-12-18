/* 千川计划助手 · 界面公共件（popup 和 panel 共用） */
'use strict';

const QCUI = (function () {
  const api = typeof browser !== 'undefined' ? browser : chrome;

  function $(id) {
    return document.getElementById(id);
  }

  function esc(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, (ch) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    }[ch]));
  }

  function send(message) {
    return api.runtime.sendMessage(message);
  }

  function clock(ts) {
    if (!ts) return '';
    const date = new Date(ts);
    const pad = (n) => (n < 10 ? '0' + n : '' + n);
    return pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds());
  }

  function badge(kind, text) {
    return '<span class="badge ' + esc(kind) + '">' + esc(text) + '</span>';
  }

  function tile(label, value, extraClass) {
    return '<div class="tile"><div class="k">' + esc(label) + '</div>' +
      '<div class="v ' + (extraClass || '') + '">' + esc(value) + '</div></div>';
  }

  function summaryHtml(summary) {
    if (!summary) return '';
    return [
      tile('计划数', summary.count),
      tile('消耗', QC.money(summary.spend)),
      tile('成交', QC.money(summary.gmv)),
      tile('ROI', QC.ratio(summary.roi))
    ].join('');
  }

  function planHtml(plan) {
    const roiClass = plan.roi === null ? ''
      : (plan.roiTarget !== null ? (plan.roi >= plan.roiTarget ? 'good' : 'bad') : '');
    const cells = [
      ['消耗', QC.money(plan.spend)],
      ['成交', QC.money(plan.gmv)],
      ['订单', QC.whole(plan.orders)],
      ['ROI', QC.ratio(plan.roi)],
      ['目标ROI', plan.roiTarget === null ? '-' : QC.ratio(plan.roiTarget)],
      ['单单成本', QC.money(plan.cpa)]
    ];
    return '<div class="plan">' +
      '<div class="name">' + badge(plan.kind, plan.status) + esc(plan.name) + '</div>' +
      '<div class="metrics">' + cells.map(function (cell, index) {
        const cls = index === 3 ? roiClass : '';
        return '<div class="m">' + cell[0] + '<b class="' + cls + '">' + esc(cell[1]) + '</b></div>';
      }).join('') + '</div>' +
      '</div>';
  }

  function statusHtml(capture, running, progress) {
    if (running) {
      const page = progress && progress.page ? progress.page : 0;
      const count = progress && progress.count ? progress.count : 0;
      return '<div class="hint">正在拉取第 ' + page + ' 页 · 已拿到 ' + count + ' 条</div>' +
        '<div class="bar"><i></i></div>';
    }
    if (!capture) {
      return '<div class="hint">还没抓到接口：登录后进入「全域推广」，点一下「计划」页签，助手会自动捕获。</div>';
    }
    return '<div class="hint">接口已捕获 · ' + esc(clock(capture.at)) + '（签名有有效期，过期就再点一次「计划」）</div>';
  }

  function readOptions() {
    const days = Number(($('days') || {}).value || 1);
    const bid = ($('bid') || {}).value;
    const bidType = bid === '' ? null : Number(bid);
    return { days: days, bidType: bidType, aavid: localStorage.getItem('qc.aavid') || '' };
  }

  function bindQuery(buttonId, onResult) {
    const button = $(buttonId);
    if (!button) return;
    button.addEventListener('click', async function () {
      button.disabled = true;
      const label = button.textContent;
      button.textContent = '查询中…';
      try {
        const response = await send({ type: 'query', options: readOptions() });
        if (!response || !response.ok) {
          onResult(null, (response && response.error) || '查询失败');
        } else {
          onResult(response.result, null);
        }
      } catch (error) {
        onResult(null, error && error.message ? error.message : String(error));
      } finally {
        button.disabled = false;
        button.textContent = label;
      }
    });
  }

  return {
    $: $,
    esc: esc,
    send: send,
    clock: clock,
    badge: badge,
    tile: tile,
    summaryHtml: summaryHtml,
    planHtml: planHtml,
    statusHtml: statusHtml,
    bindQuery: bindQuery,
    readOptions: readOptions
  };
})();
