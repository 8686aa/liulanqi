import Foundation
import WebKit

/// 内置「网页雷达」离线站点：
/// RadarWeb/ 整站（HTML/CSS/JS/地图图片）以 folder reference 打进 bundle，
/// 用 loadFileURL 直接从本地加载，不依赖自定义 scheme，也不需要 127.0.0.1:4399 服务器。
enum LocalRadar {
    static let room = "646169"

    /// bundle 内的入口 HTML
    static var startURL: URL? {
        let fm = FileManager.default
        if let candidate = Bundle.main.resourceURL?.appendingPathComponent("RadarWeb/radar.html"),
           fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        return Bundle.main.url(forResource: "radar", withExtension: "html", subdirectory: "RadarWeb")
    }

    static func isLocal(_ url: URL) -> Bool {
        url.isFileURL
    }

    /// 页面级兼容层：让 WKWebView 支持原站的 element.requestFullscreen()
    static let compatScript = #"""
(function () {
  'use strict';

  /* ---- 1. 全屏 API 适配 ----
     iOS WKWebView 不提供普通元素的 Fullscreen API，原站点调用
     stage.requestFullscreen() 会抛错并提示「当前浏览器暂不支持全屏」。
     这里用 CSS fixed 实现等价效果，并补齐 fullscreenElement /
     exitFullscreen / fullscreenchange，让原站逻辑无需改动即可工作。 */
  var fsEl = null;
  var FS_CLASS = 'wk-local-fullscreen';
  var css = '.wk-local-fullscreen{position:fixed!important;inset:0!important;top:0!important;left:0!important;right:0!important;bottom:0!important;width:100vw!important;height:100dvh!important;max-width:none!important;max-height:none!important;margin:0!important;border:0!important;border-radius:0!important;z-index:2147483000!important;background:#090e11!important;transform:none!important;}' +
            '.wk-local-fullscreen #radar{width:100%!important;height:100%!important;}' +
            /* 给右上角悬浮返回按钮让位，避免与页面自带工具条 / 分享按钮重叠 */
            '.map-tools{top:78px!important;}' +
            '.topbar{padding-right:78px!important;}';
  function addStyle() {
    if (document.getElementById('wk-fs-style')) return;
    try {
      var s = document.createElement('style');
      s.id = 'wk-fs-style';
      s.textContent = css;
      (document.head || document.documentElement || document).appendChild(s);
    } catch (e) {}
  }
  try { addStyle(); } catch (e) {}
  try { document.addEventListener('DOMContentLoaded', addStyle); } catch (e) {}

  function emit() {
    try { document.dispatchEvent(new Event('fullscreenchange')); } catch (e) {}
    try { document.dispatchEvent(new Event('webkitfullscreenchange')); } catch (e) {}
  }
  try {
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, get: function () { return true; } });
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, get: function () { return fsEl; } });
    Object.defineProperty(document, 'webkitFullscreenElement', { configurable: true, get: function () { return fsEl; } });
  } catch (e) {}
  if (typeof Element !== 'undefined') {
    Element.prototype.requestFullscreen = function () {
      if (fsEl && fsEl !== this) { try { document.exitFullscreen(); } catch (e) {} }
      fsEl = this;
      this.classList.add(FS_CLASS);
      addStyle();
      emit();
      setTimeout(function () { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }, 60);
      return Promise.resolve();
    };
    Element.prototype.webkitRequestFullscreen = Element.prototype.requestFullscreen;
  }
  document.exitFullscreen = function () {
    if (fsEl) { fsEl.classList.remove(FS_CLASS); fsEl = null; }
    emit();
    setTimeout(function () { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }, 60);
    return Promise.resolve();
  };
  document.webkitExitFullscreen = document.exitFullscreen;

  /* ---- 2. WebSocket 重写 ----
     离线页 location.host 为空，原站会拼出 ws:///ws/view?room=...。
     若本机中转服务在跑就接到 127.0.0.1:4399 拿实时数据；
     不在跑时 onerror/onclose 静默重连，不影响离线地图浏览。 */
  var NativeWS = window.WebSocket;
  if (NativeWS) {
    function LocalWS(url, protocols) {
      var target = String(url)
        .replace(/^ws(s?):\/\/localhost(?:[/:?]|$)/, 'ws$1://127.0.0.1:4399/')
        .replace(/^ws(s?):\/\/\//, 'ws$1://127.0.0.1:4399/');
      return new NativeWS(target, protocols);
    }
    LocalWS.CONNECTING = 0;
    LocalWS.OPEN = 1;
    LocalWS.CLOSING = 2;
    LocalWS.CLOSED = 3;
    LocalWS.prototype = NativeWS.prototype;
    try { window.WebSocket = LocalWS; } catch (e) {}
  }

  /* ---- 3. history 兼容：file:// 下绝对路径 replaceState 可能抛错 ---- */
  try {
    var origReplace = history.replaceState;
    history.replaceState = function (s, t, u) {
      try { return origReplace.call(history, s, t, u); }
      catch (e) { try { return origReplace.call(history, s, t, String(u || '').replace(/^\//, '')); } catch (e2) {} }
    };
  } catch (e) {}
})();
"""#
}

extension WKWebViewConfiguration {
    /// 仅对内置页面注入兼容脚本，避免影响普通网页
    func applyLocalRadarSupport() {
        userContentController.addUserScript(
            WKUserScript(source: LocalRadar.compatScript,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: true)
        )
    }
}
