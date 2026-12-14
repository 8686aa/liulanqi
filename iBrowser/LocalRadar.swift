import Foundation
import WebKit

/// 内置「网页雷达」离线站点：
/// RadarWeb/ 整站（HTML/CSS/JS/地图图片）以 folder reference 打进 bundle，
/// 用 loadFileURL 直接从本地加载，不依赖自定义 scheme，离线也能看图；
/// 同时会向原服务器握手拿 cookie，接入 /ws/view 实时数据。
enum LocalRadar {
    static let room = "646169"

    /// 原服务器（radar-mirror）地址。默认写本机局域网地址，可在首页「数据服务器」处修改。
    static let defaultServerHost = "192.168.1.3:4399"
    private static let serverKey = "radar.serverHost"

    static var serverHost: String {
        get {
            let value = UserDefaults.standard.string(forKey: serverKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? defaultServerHost : value
        }
        set { UserDefaults.standard.set(newValue, forKey: serverKey) }
    }

    /// 规范化成 host[:port]，允许用户输入带 http:// 或路径的完整地址
    static func normalizedHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        if let first = value.split(separator: "/").first { value = String(first) }
        return value
    }

    /// 在文档起始注入服务器地址，供 compatScript 的 WebSocket 重写使用
    static var serverConfigScript: String {
        let host = normalizedHost(serverHost)
        let safe = host.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == ":" || $0 == "-" }
        return "window.__RADAR_SERVER__=\"\(safe)\";window.__RADAR_ROOM__=\"\(room)\";"
    }

    /// 向原服务器握手并注入会话 cookie。
    /// 服务端 GET /radar?room=xxx 在无会话时会自动用房间号登录并下发 radar-access cookie，
    /// /ws/view 的 WebSocket 升级正是凭这个 cookie 授权。
    static func handshake(completion: @escaping (Bool) -> Void) {
        let host = normalizedHost(serverHost)
        guard !host.isEmpty, let url = URL(string: "http://\(host)/radar?room=\(room)") else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let configuration = URLSessionConfiguration.default
        configuration.httpCookieAcceptPolicy = .always
        let session = URLSession(configuration: configuration,
                                 delegate: NoRedirectDelegate(),
                                 delegateQueue: nil)
        let finish: (Bool) -> Void = { ok in
            session.finishTasksAndInvalidate()
            DispatchQueue.main.async { completion(ok) }
        }

        let task = session.dataTask(with: request) { _, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...399).contains(http.statusCode),
                  let raw = http.value(forHTTPHeaderField: "Set-Cookie")
            else {
                finish(false)
                return
            }
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url)
            guard let cookie = cookies.first(where: { $0.name == "radar-access" }) else {
                finish(false)
                return
            }
            WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie) {
                finish(true)
            }
        }
        task.resume()
    }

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
     改接到原服务器（__RADAR_SERVER__，默认 192.168.1.3:4399），
     握手前 Swift 侧已注入 radar-access cookie，升级即可通过服务端授权拿实时数据；
     服务器不在时 onerror/onclose 静默重连，自动回退离线地图预览。 */
  var NativeWS = window.WebSocket;
  var SERVER = window.__RADAR_SERVER__ || '127.0.0.1:4399';
  if (NativeWS) {
    function LocalWS(url, protocols) {
      var target = String(url)
        .replace(/^ws(s?):\/\/localhost(?:[/:?]|$)/, 'ws$1://' + SERVER + '/')
        .replace(/^ws(s?):\/\/\//, 'ws$1://' + SERVER + '/');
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

/// 阻止跟随 302，才能直接读到服务端下发 radar-access 的那次响应头
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension WKWebViewConfiguration {
    /// 仅对内置页面注入兼容脚本，避免影响普通网页
    func applyLocalRadarSupport() {
        // 地址配置必须先于兼容脚本注入
        userContentController.addUserScript(
            WKUserScript(source: LocalRadar.serverConfigScript,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: true)
        )
        userContentController.addUserScript(
            WKUserScript(source: LocalRadar.compatScript,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: true)
        )
    }
}
