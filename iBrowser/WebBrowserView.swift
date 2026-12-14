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

    private let trackGray = Color(red: 0.898, green: 0.898, blue: 0.906)
    private let barGray = Color(red: 0.42, green: 0.42, blue: 0.44)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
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
                .animation(.easeInOut(duration: 0.25), value: progress)

                floatingBackButton
                    .padding(.leading, 14)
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

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white

        model.webView = webView
        model.load(url)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let parent: WebViewRepresentable

        init(_ parent: WebViewRepresentable) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.model.onLoadingChanged?(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.model.onLoadingChanged?(false)
            parent.model.onProgress?(1.0)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.model.onLoadingChanged?(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.model.onLoadingChanged?(false)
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
    private var observation: NSKeyValueObservation?

    func load(_ url: URL) {
        guard let webView else { return }
        observation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.onProgress?(wv.estimatedProgress)
            }
        }
        webView.load(URLRequest(url: url))
    }
}
