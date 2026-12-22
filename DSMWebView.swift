import SwiftUI
import WebKit
import UIKit

/// 内嵌浏览器打开 DSM，适配手机 + 畅连：
/// - 手机 Safari UA 触发 DSM 移动版；桌面版入口注入 viewport 缩放适配手机宽度
/// - 加载失败/超时自动重试，仍不行自动切备用地址（局域网 ↔ Tailscale）
/// - 共用持久化 Cookie 存储，保持 DSM 登录状态，重启 App 不用重登
struct DSMWebView: View {
    let title: String
    let primaryURL: URL
    let fallbackURL: URL?
    let mode: WebMode
    /// 非空时在标题栏显示「关闭」（弹窗打开时用）；Tab 内嵌时为 nil。
    var onClose: (() -> Void)?

    @StateObject private var model: WebViewModel

    init(title: String, primaryURL: URL, fallbackURL: URL?, mode: WebMode,
         onClose: (() -> Void)? = nil) {
        self.title = title
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        self.mode = mode
        self.onClose = onClose
        _model = StateObject(wrappedValue: WebViewModel(primaryURL: primaryURL,
                                                         fallbackURL: fallbackURL))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.isLoading {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            if model.usingFallback {
                Label("主地址连不上，已自动切到备用地址", systemImage: "arrow.triangle.swap")
                    .font(.footnote.bold())
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.orange.opacity(0.12))
            }
            ZStack {
                WebViewRepresentable(model: model, mode: mode)
                if let error = model.errorText {
                    errorOverlay(error)
                }
            }
            controlBar
        }
        .background(Color(.systemBackground))
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let onClose {
                Button("关闭") { onClose() }
                    .font(.headline)
            }
            Text(title)
                .font(.title3.bold())
                .lineLimit(1)
            Spacer()
            if model.isRetrying {
                Label("重连中…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
            }
            Button { model.reload() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("刷新")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private func errorOverlay(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 52))
                .foregroundStyle(.orange)
            Text("连不上 NAS")
                .font(.title2.bold())
            Text(error)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("在外面请先打开 Tailscale，再回来重试。")
                .font(.headline)
            Button("重新连接") { model.retryFromStart() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .font(.headline)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    /// 底部大按钮控制条：后退 / 前进 / 首页 / 缩放，全部 52pt 高好点按。
    private var controlBar: some View {
        HStack(spacing: 4) {
            controlButton(icon: "chevron.left", label: "后退",
                          enabled: model.canGoBack) { model.goBack() }
            controlButton(icon: "chevron.right", label: "前进",
                          enabled: model.canGoForward) { model.goForward() }
            controlButton(icon: "house.fill", label: "首页",
                          enabled: true) { model.goHome() }
            controlButton(icon: "minus.magnifyingglass", label: "缩小",
                          enabled: model.zoom > 0.75) { model.zoomOut() }
            Text("\(Int(model.zoom * 100))%")
                .font(.subheadline.bold())
                .frame(width: 52)
            controlButton(icon: "plus.magnifyingglass", label: "放大",
                          enabled: model.zoom < 2.0) { model.zoomIn() }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.thinMaterial)
    }

    private func controlButton(icon: String, label: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

// MARK: - WebView 模型：重试 / 超时 / 备用地址切换

@MainActor
final class WebViewModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var isLoading = true
    @Published var isRetrying = false
    @Published var usingFallback = false
    @Published var errorText: String?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var zoom: CGFloat = 1.0

    let primaryURL: URL
    let fallbackURL: URL?
    weak var webView: WKWebView?

    private var attempts = 0
    private var watchdog: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    /// 单个地址最多自动重试次数（不含首次），之后切备用地址。
    private let maxRetries = 2
    /// 加载超时（秒）：DSM 首次打开较慢，给足时间，超时算失败走重试/切换。
    private let loadTimeout: Int = 15

    init(primaryURL: URL, fallbackURL: URL?) {
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        super.init()
    }

    func loadInitial() {
        load(primaryURL)
    }

    func reload() {
        attempts = 0
        errorText = nil
        if let webView, webView.url != nil {
            webView.reload()
            startWatchdog()
        } else {
            load(usingFallback ? (fallbackURL ?? primaryURL) : primaryURL)
        }
    }

    /// 错误页「重新连接」：从主地址重新走一遍重试 + 备用切换。
    func retryFromStart() {
        attempts = 0
        usingFallback = false
        errorText = nil
        load(primaryURL)
    }

    func goHome() {
        attempts = 0
        usingFallback = false
        errorText = nil
        load(primaryURL)
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func zoomIn() { setZoom(min(2.0, zoom + 0.25)) }
    func zoomOut() { setZoom(max(0.5, zoom - 0.25)) }

    private func setZoom(_ value: CGFloat) {
        zoom = value
        webView?.pageZoom = value
    }

    private func load(_ url: URL) {
        errorText = nil
        isLoading = true
        webView?.load(URLRequest(url: url, timeoutInterval: 20))
        startWatchdog()
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let timeout = loadTimeout
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled, self.isLoading else { return }
            self.webView?.stopLoading()
            self.handleFailure(message: "加载超时")
        }
    }

    /// 失败处理：同地址退避重试 → 切备用地址 → 都不行才报错。
    private func handleFailure(message: String) {
        watchdog?.cancel()
        if attempts < maxRetries {
            attempts += 1
            isRetrying = true
            isLoading = true
            let delay = Double(attempts) * 1.5
            let target = usingFallback ? (fallbackURL ?? primaryURL) : primaryURL
            // 若当前页已在 DSM 内跳转过，重试当前页而不是入口页。
            let retryURL = webView?.url ?? target
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                self.load(retryURL)
            }
            return
        }
        if !usingFallback, let fallbackURL {
            usingFallback = true
            attempts = 0
            isRetrying = true
            load(fallbackURL)
            return
        }
        isLoading = false
        isRetrying = false
        errorText = message
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        errorText = nil
        startWatchdog()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        watchdog?.cancel()
        isLoading = false
        isRetrying = false
        attempts = 0
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        // SPA 内部跳转后重新适配宽度。
        webView.evaluateJavaScript("window.__nasFitFn && window.__nasFitFn();",
                                   completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if isIgnorable(error) { return }
        handleFailure(message: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if isIgnorable(error) { return }
        handleFailure(message: error.localizedDescription)
    }

    private func isIgnorable(_ error: Error) -> Bool {
        let e = error as NSError
        // 主动停止/重定向中断不算失败。
        return e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow)
            return
        }
        if ["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            // tel:、mailto:、App Store 等外部链接交给系统打开。
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    // MARK: WKUIDelegate

    /// target=_blank / window.open 的链接在当前页打开，不丢页面。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        presentAlert(title: nil, message: message, buttons: [("好", .default, {})],
                     completion: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        presentAlert(title: nil, message: message,
                     buttons: [("取消", .cancel, { completionHandler(false) }),
                               ("确定", .default, { completionHandler(true) })],
                     completion: {})
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            completionHandler(nil)
        })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        topViewController()?.present(alert, animated: true) {
            // 呈现失败时 completionHandler 仍需被调用，避免网页卡死。
            if alert.presentingViewController == nil { completionHandler(nil) }
        }
    }

    private func presentAlert(title: String?, message: String,
                              buttons: [(String, UIAlertAction.Style, () -> Void)],
                              completion: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for (label, style, action) in buttons {
            alert.addAction(UIAlertAction(title: label, style: style) { _ in action() })
        }
        guard let presenter = topViewController() else {
            // 没地方呈现也要回调，否则网页 JS 会挂起。
            buttons.last?.2()
            completion()
            return
        }
        presenter.present(alert, animated: true, completion: completion)
    }

    private func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - WKWebView 包装：UA 触发移动版 + 注入适配脚本

struct WebViewRepresentable: UIViewRepresentable {
    let model: WebViewModel
    let mode: WebMode

    /// 所有内嵌浏览器共用进程池 + 默认数据存储：Cookie 持久化，登录状态不丢。
    private static let sharedProcessPool = WKProcessPool()

    private var userAgent: String {
        switch mode {
        case .mobile:
            // 完整 iPhone Safari UA：DSM 靠 UA 识别手机，给移动版界面。
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                + "Version/17.0 Mobile/15E148 Safari/604.1"
        case .desktopFit:
            // File Station 等只有桌面版：用桌面 UA 打开，再注入脚本缩放适配。
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                + "Version/17.0 Safari/605.1.15"
        }
    }

    private var fitScript: String {
        let desktopFit = mode == .desktopFit ? "true" : "false"
        return """
        (function () {
          var DESKTOP_FIT = \(desktopFit);
          function fit() {
            if (!document.head) return;
            var m = document.querySelector('meta[name=viewport]');
            if (!m) {
              m = document.createElement('meta');
              m.name = 'viewport';
              document.head.appendChild(m);
            }
            if (DESKTOP_FIT) {
              // 桌面版 DSM 按 760px 宽排版再整体缩到手机宽度，可双指放大。
              m.content = 'width=760, maximum-scale=5, user-scalable=yes';
            } else {
              m.content = 'width=device-width, initial-scale=1, maximum-scale=5, user-scalable=yes';
            }
          }
          window.__nasFitFn = fit;
          fit();
          setTimeout(fit, 800);
          setTimeout(fit, 2500);
          if (!document.getElementById('nas-fit-style') && document.head) {
            var s = document.createElement('style');
            s.id = 'nas-fit-style';
            s.textContent =
              'html{-webkit-text-size-adjust:100%}' +
              'input,select,textarea{font-size:16px!important}' +
              'button{min-height:36px}';
            document.head.appendChild(s);
          }
          // 登录页自动勾上「保持登录状态」，免得反复登录。
          function remember() {
            var nodes = document.querySelectorAll('label,span,div');
            for (var i = 0; i < nodes.length; i++) {
              var el = nodes[i];
              var text = (el.textContent || '').trim();
              if (text.length > 30) continue;
              if (!/保持登录|Stay signed in|Remember me/.test(text)) continue;
              var cb = el.querySelector('input[type=checkbox]');
              if (!cb && el.parentElement) {
                cb = el.parentElement.querySelector('input[type=checkbox]');
              }
              if (cb && !cb.checked) cb.click();
            }
          }
          setTimeout(remember, 1000);
          setTimeout(remember, 3000);
        })();
        """
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        config.websiteDataStore = .default()   // 持久化 Cookie，保留登录
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true

        let script = WKUserScript(source: fitScript,
                                  injectionTime: .atDocumentEnd,
                                  forMainFrameOnly: false)
        config.userContentController.addUserScript(script)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = userAgent
        webView.navigationDelegate = model
        webView.uiDelegate = model
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.minimumZoomScale = 0.5
        webView.scrollView.maximumZoomScale = 5.0
        model.webView = webView
        model.loadInitial()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
