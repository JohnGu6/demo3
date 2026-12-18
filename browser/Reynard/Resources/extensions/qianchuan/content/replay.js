/* 千川计划助手 · 页面桥
 * 1. 把 hook.js 注入页面主世界，偷看页面自己发出的 list-required 请求
 * 2. 在页面里同源重放请求（cookie / Referer / 来源都是原装的）
 */
'use strict';

(function () {
  const api = typeof browser !== 'undefined' ? browser : chrome;
  if (!api || !api.runtime || !api.runtime.onMessage) return;
  if (window.__qcBridgeBound) return;
  window.__qcBridgeBound = true;

  /* ------------------------------------------------------------ 注入钩子 */

  function injectHook() {
    try {
      const script = document.createElement('script');
      script.src = api.runtime.getURL('content/hook.js');
      script.async = false;
      script.onload = function () {
        script.remove();
      };
      script.onerror = function () {
        script.remove();
        // 页面 CSP 拦了外部脚本就退到内联注入，两条都失败也不影响 webRequest 那条路
        injectInline();
      };
      const parent = document.head || document.documentElement;
      if (parent) parent.appendChild(script);
    } catch (error) {
      /* 页面 CSP 拦掉也不致命，后台还有 webRequest 那条路 */
    }
  }

  function injectInline() {
    try {
      fetch(api.runtime.getURL('content/hook.js'))
        .then(function (response) { return response.text(); })
        .then(function (code) {
          var inline = document.createElement('script');
          inline.textContent = code;
          var parent = document.head || document.documentElement;
          if (parent) parent.appendChild(inline);
          inline.remove();
        })
        .catch(function () {});
    } catch (error) {
      /* ignore */
    }
  }

  if (document.documentElement) {
    injectHook();
  } else {
    document.addEventListener('DOMContentLoaded', injectHook, { once: true });
  }

  /* ------------------------------------------------------------ 捕获转发 */

  window.addEventListener('message', function (event) {
    if (event.source !== window) return;
    const data = event.data;
    if (!data || data.__qcCapture !== true) return;
    if (!data.url || !data.body) return;
    try {
      const sent = api.runtime.sendMessage({
        type: 'captured',
        url: String(data.url),
        body: String(data.body),
        method: data.method || 'POST',
        kind: data.kind || 'list',
        headers: data.headers || null
      });
      if (sent && typeof sent.catch === 'function') sent.catch(function () {});
    } catch (error) {
      /* 后台暂时不在，下一次捕获会补上 */
    }
  }, false);

  /* ------------------------------------------------------------ 请求重放 */

  /* Gecko 的 fetch 不认相对路径："/ad/api/..." 会直接报「is not a valid URL」，
   * 所以一律先按当前页面地址补成绝对 URL（同源，cookie / 登录态不变）。 */
  function absoluteUrl(url) {
    var text = String(url || '');
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(text)) return text;
    try {
      return new URL(text, location.href).href;
    } catch (error) {
      return text;
    }
  }

  async function replay(msg) {
    const headers = Object.assign({ 'content-type': 'application/json' }, msg.headers || {});
    let response;
    try {
      response = await fetch(absoluteUrl(msg.url), {
        method: 'POST',
        credentials: 'include',
        headers,
        body: msg.body
      });
    } catch (error) {
      return { ok: false, error: '请求发不出去：' + (error && error.message ? error.message : error) };
    }

    const text = await response.text();
    let payload = null;
    try {
      payload = JSON.parse(text);
    } catch (error) {
      payload = null;
    }
    if (!payload) {
      const hint = response.status === 401 || response.status === 403
        ? '登录态过期了，重新扫码登录'
        : '接口没返回 JSON（签名可能过期），刷新页面再点一次「计划」';
      return {
        ok: false,
        error: 'HTTP ' + response.status + '：' + hint,
        status: response.status,
        sample: text.slice(0, 200)
      };
    }
    if (payload.status_code != null && Number(payload.status_code) !== 0) {
      const message = 'code=' + payload.status_code + (payload.message ? ' ' + payload.message : '');
      return { ok: false, error: '接口报错 ' + message };
    }
    return { ok: true, status: response.status, data: payload.data || {} };
  }

  /* ------------------------------------------------------- 通用请求（写操作） */

  // 网页自己能发的请求，这里原样发一次，返回原始文本给接口控制台看
  async function rawRequest(msg) {
    const method = String(msg.method || 'POST').toUpperCase();
    const init = {
      method,
      credentials: 'include',
      // 页面自己发 XHR 时带的就是这套头；少了 Accept，部分接口会回页面壳（HTTP 200 但 HTML）
      headers: {
        accept: 'application/json, text/plain, */*',
        'content-type': 'application/json',
        'x-requested-with': 'XMLHttpRequest'
      },
      referrer: location.href,
      referrerPolicy: 'strict-origin-when-cross-origin'
    };
    if (method !== 'GET' && method !== 'HEAD' && msg.body != null && msg.body !== '') {
      init.body = String(msg.body);
    }
    let response;
    try {
      response = await fetch(absoluteUrl(msg.url), init);
    } catch (error) {
      return {
        ok: false,
        http: 0,
        text: '',
        error: '请求发不出去：' + (error && error.message ? error.message : error)
      };
    }
    let text = '';
    try {
      text = await response.text();
    } catch (error) {
      text = '';
    }
    let json = null;
    try {
      json = text ? JSON.parse(text) : null;
    } catch (error) {
      json = null;
    }
    if (!json) {
      const type = (response.headers && response.headers.get ? response.headers.get('content-type') : '') || '未知类型';
      const body = String(text || '').trim();
      const head = body.slice(0, 120).replace(/\s+/g, ' ');
      const expired = response.status === 401 || response.status === 403 || /login|verify|passport/i.test(head);
      const hint = expired
        ? '登录态过期或触发校验：回到千川页面刷新后重新登录再试'
        : (body
          ? '接口回的不是 JSON（HTTP ' + response.status + ' · ' + type + '）：' + head
          : '接口回空包（HTTP ' + response.status + ' · ' + type + '）');
      return {
        ok: false,
        http: response.status,
        text: body.slice(0, 4000),
        error: hint
      };
    }
    return { ok: true, http: response.status, text: String(text).slice(0, 20000), json };
  }

  api.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
    if (!msg || !msg.cmd) return undefined;
    if (msg.cmd === 'ping') {
      sendResponse({ ok: true, href: location.href, title: document.title });
      return undefined;
    }
    if (msg.cmd === 'reload') {
      sendResponse({ ok: true });
      location.reload();
      return true;
    }

    if (msg.cmd === 'fetch') {
      rawRequest(msg).then(sendResponse).catch(function (error) {
        sendResponse({ ok: false, http: 0, text: '', error: String(error) });
      });
      return true;
    }
    if (msg.cmd === 'replay') {
      replay(msg).then(sendResponse).catch(function (error) {
        sendResponse({ ok: false, error: String(error) });
      });
      return true;
    }
    return undefined;
  });
})();
