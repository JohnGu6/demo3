'use strict';

(function () {
  const $ = QCUI.$;
  const dot = $('dot');
  const status = $('status');
  const tabline = $('tabline');
  const errorBox = $('error');
  const resultCard = $('resultCard');
  const emptyCard = $('emptyCard');
  const summary = $('summary');
  const list = $('list');
  const meta = $('meta');
  const countTitle = $('countTitle');

  let current = { capture: null, running: false, progress: null, result: null };

  function paintStatus() {
    status.innerHTML = QCUI.statusHtml(current.capture, current.running, current.progress);
    dot.className = 'dot' + (current.capture ? '' : ' off');
  }

  function visiblePlans() {
    const result = current.result;
    if (!result || !result.plans) return [];
    let plans = result.plans;
    if ($('onlyRunning').checked) {
      plans = plans.filter((plan) => plan.kind === 'running');
    }
    return QC.sortPlans(plans, $('sort').value);
  }

  function paintResult() {
    const result = current.result;
    if (!result || !result.plans || !result.plans.length) {
      resultCard.style.display = 'none';
      emptyCard.style.display = '';
      return;
    }
    resultCard.style.display = '';
    emptyCard.style.display = 'none';
    summary.innerHTML = QCUI.summaryHtml(result.summary);
    const plans = visiblePlans();
    list.innerHTML = plans.map(QCUI.planHtml).join('');
    countTitle.textContent = '计划 · ' + plans.length;
    meta.textContent = result.pages + ' 页 · ' + QCUI.clock(result.at);
  }

  function showError(text) {
    if (!text) {
      errorBox.style.display = 'none';
      errorBox.textContent = '';
      return;
    }
    errorBox.style.display = '';
    errorBox.textContent = text;
  }

  async function refresh() {
    const state = await QCUI.send({ type: 'state' });
    if (state) {
      current = state;
      paintStatus();
      paintResult();
    }
    const tab = await QCUI.send({ type: 'tabInfo' });
    if (tab && tab.ok) {
      if (tab.aavid) localStorage.setItem('qc.aavid', tab.aavid);
      tabline.textContent = tab.aavid ? '当前账户 ' + tab.aavid : '当前页：' + (tab.url || '千川');
    } else if (tab && tab.error) {
      tabline.textContent = tab.error;
    }
  }

  QCUI.bindQuery('query', function (result, error) {
    if (error) {
      showError(error);
      return;
    }
    showError('');
    current.result = result;
    paintResult();
  });

  $('sort').addEventListener('change', paintResult);
  $('onlyRunning').addEventListener('change', paintResult);

  $('export').addEventListener('click', function () {
    const plans = visiblePlans();
    if (!plans.length) {
      showError('没有可导出的数据');
      return;
    }
    const blob = new Blob([QC.csv(plans)], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = '千川计划-' + new Date().toISOString().slice(0, 10) + '.csv';
    document.body.appendChild(link);
    link.click();
    setTimeout(function () {
      URL.revokeObjectURL(url);
      link.remove();
    }, 3000);
  });

  $('copy').addEventListener('click', async function () {
    const plans = visiblePlans();
    if (!plans.length) {
      showError('没有可复制的数据');
      return;
    }
    try {
      await navigator.clipboard.writeText(JSON.stringify(plans, null, 2));
      showError('');
    } catch (error) {
      showError('复制失败：' + String(error));
    }
  });

  const api = typeof browser !== 'undefined' ? browser : chrome;
  api.runtime.onMessage.addListener(function (message) {
    if (!message) return;
    if (message.type === 'capture') {
      current.capture = { at: message.at };
      paintStatus();
    }
    if (message.type === 'progress') {
      current.running = !!message.progress;
      current.progress = message.progress;
      paintStatus();
    }
  });

  refresh().catch(function (error) {
    showError(String(error));
  });
})();
