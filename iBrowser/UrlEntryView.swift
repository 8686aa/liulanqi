import SwiftUI

/// 页面 1：输入 URL 地址，点击访问进入全屏浏览页面
/// 设计：白底 + 灰阶，无彩色强调色
struct UrlEntryView: View {
    @State private var input: String = ""
    @State private var targetURL: URL?
    @State private var showError = false
    @State private var errorText = ""
    @FocusState private var focused: Bool

    private let bg = Color(red: 0.99, green: 0.99, blue: 0.99)
    private let fieldBG = Color(red: 0.952, green: 0.952, blue: 0.955)
    private let lineGray = Color(red: 0.878, green: 0.878, blue: 0.886)
    private let textPrimary = Color(red: 0.11, green: 0.11, blue: 0.12)
    private let textSecondary = Color(red: 0.56, green: 0.56, blue: 0.58)

    var body: some View {
        NavigationStack {
            ZStack {
                bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    Spacer().frame(height: 72)

                    // 标题区
                    VStack(spacing: 10) {
                        Text("浏览器")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(textPrimary)
                            .tracking(-0.5)

                        Text("输入网址并全屏浏览")
                            .font(.system(size: 14))
                            .foregroundStyle(textSecondary)
                    }

                    Spacer().frame(height: 52)

                    // 输入区
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            TextField("example.com", text: $input)
                                .font(.system(size: 16))
                                .foregroundStyle(textPrimary)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .submitLabel(.go)
                                .focused($focused)
                                .onSubmit(open)

                            if !input.isEmpty {
                                Button {
                                    input = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(lineGray)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .background(fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(focused ? textSecondary : Color.clear, lineWidth: 1)
                        )
                        .animation(.easeOut(duration: 0.15), value: focused)

                        Button(action: open) {
                            Text("访问")
                                .font(.system(size: 16, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(canOpen ? textPrimary : lineGray)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canOpen)
                    }
                    .padding(.horizontal, 28)

                    Spacer()
                }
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
        .tint(textPrimary)
    }

    private var canOpen: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func open() {
        focused = false
        guard let url = normalize(input) else {
            errorText = "请填写有效的网址，例如 example.com"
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
