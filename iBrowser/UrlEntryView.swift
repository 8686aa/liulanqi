import SwiftUI
import UIKit

/// 页面 1：输入 URL 地址，点击访问进入全屏浏览页面
struct UrlEntryView: View {
    @State private var input: String = "https://www.apple.com"
    @State private var targetURL: URL?
    @State private var showError = false
    @State private var errorText = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer().frame(height: 40)

                Image(systemName: "globe")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tint)

                Text("全屏浏览器")
                    .font(.largeTitle.bold())

                VStack(spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                        TextField("输入网址，例如 https://example.com", text: $input)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .submitLabel(.go)
                            .focused($focused)
                            .onSubmit(open)
                    }
                    .padding(14)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button(action: open) {
                        Text("访问")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.accentColor)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)

                Spacer()
            }
            .navigationDestination(item: $targetURL) { url in
                WebBrowserView(url: url)
                    .ignoresSafeArea()
                    .toolbar(.hidden, for: .navigationBar)
            }
            .alert("网址无效", isPresented: $showError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorText)
            }
        }
    }

    private func open() {
        focused = false
        guard let url = normalize(input) else {
            errorText = "请填写有效的网址，例如 https://example.com"
            showError = true
            return
        }
        targetURL = url
    }

    /// 补全协议头并校验
    private func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }
}

#Preview {
    UrlEntryView()
}
