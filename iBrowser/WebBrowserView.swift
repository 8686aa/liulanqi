import SwiftUI
import WebKit
import Combine
import UIKit

/// 页面 2：全屏 WKWebView 浏览页面
/// - 全屏显示，隐藏状态栏与导航栏
/// - 支持横屏（由 Info.plist 的 UISupportedInterfaceOrientations 放开）
/// - 左上角悬浮按钮返回页面 1
struct WebBrowserView: View {
    let url: URL

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WebViewModel()
    @State private var progress: Double = 0
    @State private var isLoading = true
    @State private var loadError: String?

    private let trackGray = Color(red: 0.898, green: 0.898, blue: 0.906)
    private let barGray = Color(red: 0.42, green: 0.42, blue: 0.44)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                WebViewRepresentable(model: model, url: url)
                    .ignoresSafeArea()
                    .statusBarHidden(true)

                VStack(spacing: 0) {
                    if isLoading && progress < 1 {
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(trackGray)
                                .frame(height: 2)
                            GeometryReader { barGeo in
                                Rectangle()
                                    .fill(barGray)
                                    .frame(width: barGeo.size.width * progress, height: 2)
                            }
                            .frame(height: 2)
                        }
                        .transition(.opacity)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .animation(.easeInOut(duration: 0.25), value: progress)

                if let loadError {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(Color(red: 0.56, green: 0.56, blue: 0.58))
                        Text("页面加载失败")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                        Text(loadError)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(red: 0.56, green: 0.56, blue: 0.58))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 36)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.99, green: 0.99, blue: 0.99))
                }

                floatingBackButton
                    .padding(.trailing, 14 + geo.safeAreaInsets.trailing)
                    .padding(.top, geo.safeAreaInsets.top + 14)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            OrientationHelper.allowAllOrientations()
            model.onProgress = { value in
                progress = value
            }
            model.onLoadingChanged = { loading in
                isLoading = loading
            }
            model.onError = { message in
                loadError = message
            }
        }
        .onDisappear {
            OrientationHelper.lockPortrait()
        }
    }

    private var floatingBackButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(red: 0.25, green: 0.25, blue: 0.27))
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("返回")
    }
}

/// WKWebView 的 SwiftUI 包装
struct WebViewRepresentable: UIViewRepresentable {
    @ObservedObject var model: WebViewModel
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // 内置离线站点：注册自定义 scheme 资源服务 + 全屏兼容脚本
        if LocalRadar.isLocal(url) {
            config.applyLocalRadarSupport()
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white

        // 禁用双击缩放（含双指缩放手势）
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        // 阻止 WKWebView 内部的缩放动作（UIScrollView pinch / 内部双击缩放）
        for gesture in webView.scrollView.gestureRecognizers ?? [] {
            if gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
            }
            if gesture is UIPinchGestureRecognizer {
                gesture.isEnabled = false
            }
        }
        // 自定义双击手势：吞掉普通网页的双击缩放。
        // 内置雷达页需要 canvas 的 dblclick 放大，故不添加（scrollView 的缩放手势上面已禁用）。
        if !LocalRadar.isLocal(url) {
            let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.cancelsTouchesInView = false
            doubleTap.delaysTouchesEnded = false
            doubleTap.delegate = context.coordinator
            webView.addGestureRecognizer(doubleTap)
        }

        model.webView = webView
        if LocalRadar.isLocal(url) {
            // 先向原服务器握手注入 radar-access cookie，再加载内置页；
            // 页面里的 WebSocket 升级才能通过服务端授权拿到实时数据。
            // 握手超时/服务器不在也照常加载，自动回退离线地图预览。
            LocalRadar.handshake { _ in
                model.load(url)
            }
        } else {
            model.load(url)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
        private let parent: WebViewRepresentable

        init(_ parent: WebViewRepresentable) {
            self.parent = parent
        }

        /// 只吞掉双击，不做任何事；同时阻止 WebView 内部的双击缩放
        @objc func handleDoubleTap() {
            // 无操作：双击不再触发任何缩放
        }

        /// 让自定义双击手势优先于 WebView 内部的双击缩放
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return false
        }

        /// 让自定义双击手势优先识别（内部双击缩放必须先等待它失败）
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return gestureRecognizer is UITapGestureRecognizer
        }

        /// 单页应用/动态内容改动 viewport 后，重新收敛缩放
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.model.onLoadingChanged?(false)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.model.onLoadingChanged?(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.model.onLoadingChanged?(false)
            parent.model.onProgress?(1.0)
            parent.model.onError?(nil)
            lockPageZoom(on: webView)
        }

        /// 页面级兜底：锁死 viewport；普通网页额外屏蔽双击/多指缩放
        private func lockPageZoom(on webView: WKWebView) {
            let viewport = """
            (function(){
                var m = document.querySelector('meta[name=viewport]');
                if(!m){ m = document.createElement('meta'); m.name = 'viewport'; (document.head || document.documentElement).appendChild(m); }
                m.setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=1.0, minimum-scale=1.0, user-scalable=no, viewport-fit=cover');
            })();
            """
            webView.evaluateJavaScript(viewport, completionHandler: nil)

            // 内置雷达页依赖 canvas 自身的双击放大 / 双指缩放，不能拦截触摸事件
            guard !LocalRadar.isLocal(parent.url) else { return }
            let js = """
            (function(){
                document.documentElement.style.webkitTouchCallout = 'none';
                document.documentElement.style.webkitUserSelect = 'none';
                document.addEventListener('gesturestart', function(e){ e.preventDefault(); }, false);
                document.addEventListener('dblclick', function(e){ e.preventDefault(); }, false);
                var lastTouch = 0;
                document.addEventListener('touchend', function(e){
                    var now = Date.now();
                    if(now - lastTouch <= 300){ e.preventDefault(); }
                    lastTouch = now;
                }, false);
                document.addEventListener('touchstart', function(e){
                    if(e.touches.length > 1){ e.preventDefault(); }
                }, false);
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.model.onLoadingChanged?(false)
            parent.model.onError?(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.model.onLoadingChanged?(false)
            parent.model.onError?(error.localizedDescription)
        }

        /// 显式放行，避免自定义/本地导航被默认策略拦掉
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            parent.model.onProgress?(webView.estimatedProgress)
        }

        /// target="_blank" 等新窗口在同一个 WebView 中打开，避免全屏页面被打断
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let requestURL = navigationAction.request.url {
                webView.load(URLRequest(url: requestURL))
            }
            return nil
        }
    }
}

/// 网页加载模型
final class WebViewModel: NSObject, ObservableObject {
    weak var webView: WKWebView?
    var onProgress: ((Double) -> Void)?
    var onLoadingChanged: ((Bool) -> Void)?
    var onError: ((String?) -> Void)?
    private var observation: NSKeyValueObservation?

    func load(_ url: URL) {
        guard let webView else { return }
        observation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.onProgress?(wv.estimatedProgress)
            }
        }
        if url.isFileURL {
            // 内置站点：授予整个 RadarWeb 目录读取权限，CSS/JS/地图图片才能加载
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }
}