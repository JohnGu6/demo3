'use strict';

(function () {
  const $ = QCUI.$;
  const status = $('status');

  function flash(text) {
    status.textContent = text;
    clearTimeout(flash.timer);
    flash.timer = setTimeout(() => {
      status.textContent = '';
    }, 2200);
  }

  async function load() {
    const response = await QCUI.send({ type: 'settings' });
    const settings = (response && response.settings) || {};
    $('overlay').checked = settings.overlay !== false;
    $('days').value = String(settings.days || 1);
    $('bid').value = settings.bidType === 0 || settings.bidType === 1 ? String(settings.bidType) : '';
    $('sort').value = settings.sort || 'spend';
    $('targetRoi').value = settings.targetRoi != null ? settings.targetRoi : '';
    loadApis();
  }

  async function loadApis() {
    const response = await QCUI.send({ type: 'apis' });
    if (!response || !response.ok) {
      $('apiCount').textContent = '读取失败';
      return;
    }
    $('apiCount').textContent = response.count + ' 个';
    $('apiList').innerHTML = response.paths.length
      ? response.paths.map((path) => '<div>' + QCUI.esc(path) + '</div>').join('')
      : '<div>还没有模板：先在千川页面里点开「计划」「素材」等页面各一次</div>';
  }

  async function save(patch, note) {
    const response = await QCUI.send({ type: 'settings:set', patch: patch });
    if (response && response.ok) {
      flash(note || '已保存');
    } else {
      flash('保存失败');
    }
  }

  $('overlay').addEventListener('change', (event) => {
    save({ overlay: event.target.checked }, event.target.checked ? '已开启页面内助手' : '已关闭页面内助手（刷新千川页生效）');
  });
  $('days').addEventListener('change', (event) => save({ days: Number(event.target.value) }));
  $('bid').addEventListener('change', (event) => save({ bidType: event.target.value === '' ? null : Number(event.target.value) }));
  $('sort').addEventListener('change', (event) => save({ sort: event.target.value }));
  $('targetRoi').addEventListener('change', (event) => {
    const value = event.target.value === '' ? null : Number(event.target.value);
    save({ targetRoi: value == null ? null : value });
  });

  $('clearApis').addEventListener('click', async () => {
    await QCUI.send({ type: 'clearApis' });
    loadApis();
    flash('接口模板已清空');
  });

  $('clearAll').addEventListener('click', async () => {
    await QCUI.send({ type: 'clear' });
    flash('捕获与结果已清空');
  });

  $('openPanel').addEventListener('click', () => {
    QCUI.send({ type: 'openPanel' });
  });

  load().catch((error) => {
    status.textContent = String(error);
  });
})();
