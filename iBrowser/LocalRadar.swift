import Foundation
import WebKit

/// 内置「网页雷达」离线站点：
/// 用自定义 URL scheme 把 RadarWeb/ 整站（HTML/CSS/JS/地图图片）从 App bundle 里提供出来，
/// 从而脱离 127.0.0.1:4399 服务器也能打开。
enum LocalRadar {
    static let scheme = "radar"
    static let host = "localhost"
    static let room = "646169"

    static var startURL: URL {
        URL(string: "\(scheme)://\(host)/radar?room=\(room)")!
    }

    static func isLocal(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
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
  addStyle();
  document.addEventListener('DOMContentLoaded', addStyle);

  function emit() {
    try { document.dispatchEvent(new Event('fullscreenchange')); } catch (e) {}
    try { document.dispatchEvent(new Event('webkitfullscreenchange')); } catch (e) {}
  }
  try {
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, get: function () { return true; } });
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, get: function () { return fsEl; } });
    Object.defineProperty(document, 'webkitFullscreenElement', { configurable: true, get: function () { return fsEl; } });
  } catch (e) {}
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
  document.exitFullscreen = function () {
    if (fsEl) { fsEl.classList.remove(FS_CLASS); fsEl = null; }
    emit();
    setTimeout(function () { try { window.dispatchEvent(new Event('resize')); } catch (e) {} }, 60);
    return Promise.resolve();
  };
  document.webkitExitFullscreen = document.exitFullscreen;

  /* ---- 2. WebSocket 重写 ----
     原站用 location.host 拼 ws 地址，自定义 scheme 下得到 ws://localhost/...。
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

  /* ---- 3. history 兼容：自定义 scheme 下绝对路径 replaceState 可能抛错 ---- */
  var origReplace = history.replaceState;
  history.replaceState = function (s, t, u) {
    try { return origReplace.call(history, s, t, u); }
    catch (e) { try { return origReplace.call(history, s, t, String(u || '').replace(/^\//, '')); } catch (e2) {} }
  };
})();
"""#
}

/// 把 bundle 内的 RadarWeb/ 目录映射成 radar://localhost/ 站点
final class LocalRadarSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let (data, mime) = payload(for: url)
        let body = data ?? Data()
        let contentType = (mime.hasPrefix("text/") || mime == "application/json") ? "\(mime); charset=utf-8" : mime
        // 带 CORS 头，保证页面内 fetch('/api/session')、ES module import 都能取到资源
        let headers = [
            "Content-Type": contentType,
            "Content-Length": "\(body.count)",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-cache"
        ]
        let response: URLResponse = HTTPURLResponse(url: url,
                                                    statusCode: data == nil ? 404 : 200,
                                                    httpVersion: "HTTP/1.1",
                                                    headerFields: headers)
            ?? URLResponse(url: url, mimeType: mime,
                           expectedContentLength: body.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(body)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func payload(for url: URL) -> (Data?, String) {
        switch url.path {
        case "/api/session":
            // 原站 /api/session 返回 { room, csrfToken }，这里直接给本地房间
            return ("{\"room\":\"\(LocalRadar.room)\",\"csrfToken\":\"local\"}".data(using: .utf8), "application/json")
        case "/api/maps":
            return (resource("maps.json"), "application/json")
        case "/auth/logout":
            return ("{}".data(using: .utf8), "application/json")
        case "", "/", "/radar", "/radar.html":
            return (resource("radar.html"), "text/html")
        default:
            let name = String(url.path.dropFirst())
            return (resource(name), mime(for: name))
        }
    }

    private func resource(_ relative: String) -> Data? {
        guard let root else { return nil }
        return try? Data(contentsOf: root.appendingPathComponent(relative))
    }

    /// RadarWeb 在 XcodeGen 里以 folder reference 打包，保留 maps/ 子目录
    private var root: URL? {
        let fm = FileManager.default
        if let candidate = Bundle.main.resourceURL?.appendingPathComponent("RadarWeb", isDirectory: true),
           fm.fileExists(atPath: candidate.appendingPathComponent("maps.json").path) {
            return candidate
        }
        return Bundle.main.url(forResource: "radar", withExtension: "html")?.deletingLastPathComponent()
    }

    private func mime(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "css":         return "text/css"
        case "js", "mjs":   return "application/javascript"
        case "json":        return "application/json"
        case "jpg", "jpeg": return "image/jpeg"
        case "png":         return "image/png"
        case "svg":         return "image/svg+xml"
        default:            return "application/octet-stream"
        }
    }
}

extension WKWebViewConfiguration {
    /// 仅对内置页面启用，避免影响普通网页
    func applyLocalRadarSupport() {
        setURLSchemeHandler(LocalRadarSchemeHandler(), forURLScheme: LocalRadar.scheme)
        userContentController.addUserScript(
            WKUserScript(source: LocalRadar.compatScript,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: true)
        )
    }
}
