/* 千川计划助手 · 原生桥
 * 这个扩展在 Reynard 里不画界面，只负责：
 *   1. 页面侧抓带签名的接口（hook.js / replay.js / background.js）
 *   2. 把查询结果通过 native port 回传给 Swift 原生面板（QianchuanPanelViewController）
 */
'use strict';

(function () {
  const api = typeof browser !== 'undefined' ? browser : chrome;
  if (!api || !api.runtime || !api.runtime.connectNative) return;
  if (window.__qcNativeBound) return;
  window.__qcNativeBound = true;

  const PORT_NAME = 'qianchuanNative';
  let port = null;

  function send(payload) {
    if (!port) return;
    try {
      port.postMessage(payload);
    } catch (error) {
      /* 原生那边还没挂上，下一次请求会补 */
    }
  }

  // 写操作 / 详情 / 模板：统一走 {action, args} → 回 {type:"reply", action, ok, data, error}
  const ROUTES = {
    detail: 'plan:detail',
    logs: 'plan:logs',
    roi: 'plan:roi',
    update: 'plan:update',
    delete: 'plan:delete',
    pause: 'plan:pause',
    start: 'plan:start',
    apiList: 'api:list',
    apiRun: 'api:run',
    logsList: 'logs:list',
    logsClear: 'logs:clear',
    capturePage: 'capture:page',
    exportApis: 'api:export',
    runCheck: 'check:run',
    balance: 'account:balance',
    stats: 'stats:day'
  };

  function forward(msg) {
    const type = ROUTES[msg.action];
    if (!type) return;
    const payload = Object.assign({ type }, msg.args || {});
    api.runtime.sendMessage(payload).then(function (reply) {
      send({
        type: 'reply',
        action: msg.action,
        ok: !!(reply && reply.ok),
        data: reply || null,
        error: (reply && reply.error) || ''
      });
    }).catch(function (error) {
      send({ type: 'reply', action: msg.action, ok: false, error: String((error && error.message) || error) });
    });
  }

  function connect() {
    if (port) return port;
    try {
      port = api.runtime.connectNative(PORT_NAME);
    } catch (error) {
      port = null;
      return null;
    }
    port.onMessage.addListener(function (msg) {
      if (!msg || !msg.action) return;
      if (msg.action === 'state') {
        api.runtime.sendMessage({ type: 'state' }).then(function (state) {
          send({
            type: 'state',
            capture: state && state.capture ? state.capture : null,
            result: state && state.result ? state.result : null,
            running: !!(state && state.running)
          });
        }).catch(function () {
          send({ type: 'state', capture: null, result: null, running: false });
        });
        return;
      }
      if (msg.action === 'query') {
        api.runtime.sendMessage({ type: 'query', options: msg.options || {} }).then(function (reply) {
          if (reply && reply.ok) {
            send({ type: 'query', ok: true, result: reply.result });
          } else {
            send({ type: 'query', ok: false, error: (reply && reply.error) || '查询失败' });
          }
        }).catch(function (error) {
          send({ type: 'query', ok: false, error: String((error && error.message) || error) });
        });
        return;
      }
      if (ROUTES[msg.action]) {
        forward(msg);
      }
    });
    port.onDisconnect.addListener(function () {
      port = null;
    });
    try {
      api.runtime.sendMessage({ type: 'log', level: 'info', tag: 'port', text: '原生面板已连上扩展' });
    } catch (error) {
      /* 后台不在就算了 */
    }
    return port;
  }

  // 后台的翻页进度，顺手转给原生面板
  api.runtime.onMessage.addListener(function (msg) {
    if (!msg || !msg.type) return undefined;
    if (msg.type === 'log') {
      if (port) send({ type: 'log', row: msg.row || null });
      return undefined;
    }
    if (msg.type !== 'progress') return undefined;
    if (!port) return undefined;
    send({ type: 'progress', progress: msg.progress || null });
    return undefined;
  });

  // 先连一次；连不上说明原生面板还没创建，等面板发 state 时会重试
  connect();
  setInterval(function () {
    if (!port) connect();
  }, 2000);
})();
