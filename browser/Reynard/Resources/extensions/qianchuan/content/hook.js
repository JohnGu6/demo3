/* 千川计划助手 · 页面主世界钩子
 * 由 content script 以 <script> 注入到页面自己的执行环境里，
 * 用来偷看页面发出的 list-required 请求（带签名的 URL + 请求体）。
 * 这条路径不依赖 webRequest，某些 GeckoView 宿主没实现 webRequest 时靠它。
 */
(function () {
  'use strict';
  if (window.__qcHookInstalled) return;
  window.__qcHookInstalled = true;

  var MARK = 'list-required';

  function send(url, body, headers) {
    try {
      if (!url || String(url).indexOf(MARK) < 0) return;
      if (!body) return;
      var picked = null;
      if (headers) {
        picked = {};
        if (typeof headers.forEach === 'function' && !Array.isArray(headers)) {
          try {
            headers.forEach(function (value, key) {
              picked[key] = value;
            });
          } catch (e) {
            picked = null;
          }
        } else if (Array.isArray(headers)) {
          headers.forEach(function (pair) {
            if (pair && pair.length === 2) picked[pair[0]] = pair[1];
          });
        } else if (typeof headers === 'object') {
          Object.keys(headers).forEach(function (key) {
            picked[key] = headers[key];
          });
        }
      }
      window.postMessage({ __qcCapture: true, url: String(url), body: String(body), headers: picked }, '*');
    } catch (e) {
      /* 钩子永远不能影响页面本身 */
    }
  }

  var rawFetch = window.fetch;
  if (typeof rawFetch === 'function') {
    window.fetch = function (input, init) {
      try {
        var url = typeof input === 'string' ? input : (input && input.url) || '';
        if (url && url.indexOf(MARK) >= 0) {
          var options = init || {};
          var method = String(options.method || (input && input.method) || 'GET').toUpperCase();
          if (typeof options.body === 'string') {
            send(url, options.body, options.headers);
          } else if (method === 'POST' && input && typeof input.clone === 'function') {
            input.clone().text().then(function (text) {
              send(url, text, options.headers);
            }).catch(function () {});
          }
        }
      } catch (e) {
        /* ignore */
      }
      return rawFetch.apply(this, arguments);
    };
  }

  var rawOpen = XMLHttpRequest.prototype.open;
  var rawSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (method, url) {
    try {
      this.__qcUrl = url;
    } catch (e) {
      /* ignore */
    }
    return rawOpen.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function (body) {
    try {
      if (this.__qcUrl && String(this.__qcUrl).indexOf(MARK) >= 0 && typeof body === 'string') {
        send(this.__qcUrl, body, null);
      }
    } catch (e) {
      /* ignore */
    }
    return rawSend.apply(this, arguments);
  };
})();
