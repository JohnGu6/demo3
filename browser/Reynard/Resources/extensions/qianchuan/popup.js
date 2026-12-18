'use strict';

(function () {
  const $ = QCUI.$;
  const dot = $('dot');
  const status = $('status');
  const tabline = $('tabline');
  const errorBox = $('error');
  const resultCard = $('resultCard');
  const summary = $('summary');
  const list = $('list');
  const meta = $('meta');

  let current = { capture: null, running: false, progress: null, result: null };

  function paintStatus() {
    status.innerHTML = QCUI.statusHtml(current.capture, current.running, current.progress);
    dot.className = 'dot' + (current.capture ? '' : ' off');
  }

  function paintResult(result) {
    if (!result || !result.plans || !result.plans.length) {
      resultCard.style.display = 'none';
      return;
    }
    resultCard.style.display = '';
    summary.innerHTML = QCUI.summaryHtml(result.summary);
    const sorted = QC.sortPlans(result.plans, 'spend').slice(0, 3);
    list.innerHTML = sorted.map(QCUI.planHtml).join('');
    meta.textContent = result.plans.length + ' 条 · ' + QCUI.clock(result.at);
  }

  function showError(text) {
    if (!text) {
      errorBox.style.display = 'none';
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
      paintResult(state.result);
    }
    const tab = await QCUI.send({ type: 'tabInfo' });
    if (tab && tab.ok) {
      const aavid = tab.aavid || '';
      if (aavid) localStorage.setItem('qc.aavid', aavid);
      tabline.textContent = aavid ? '账户 ' + aavid : '当前页：' + (tab.url || '千川');
    } else {
      tabline.textContent = (tab && tab.error) || '先打开千川后台';
      if (tab && tab.error) {
        tabline.textContent = tab.error;
      }
    }
  }

  QCUI.bindQuery('query', function (result, error) {
    if (error) {
      showError(error);
      return;
    }
    showError('');
    paintResult(result);
    if (result) {
      meta.textContent = result.plans.length + ' 条 · ' + QCUI.clock(result.at);
    }
  });

  $('open').addEventListener('click', function () {
    QCUI.send({ type: 'openPanel' });
  });

  $('clear').addEventListener('click', async function () {
    await QCUI.send({ type: 'clear' });
    current = { capture: null, running: false, progress: null, result: null };
    paintStatus();
    paintResult(null);
    showError('');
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
