import SwiftUI
import UIKit
import WebKit

struct WebView: UIViewRepresentable {
    let url: URL
    let reloadID: UUID
    let onStartLoading: () -> Void
    let onProgress: (Double) -> Void
    let onFinishLoading: () -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 内联播放 + 无需用户手势即可播放，避免自动连播被系统拦截。
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // 避免长按播放器画面时系统弹出链接预览/数据探测器菜单，干扰长按倍速手势
        configuration.dataDetectorTypes = []
        // 注入基础手势保护样式：屏蔽长按 callout/放大镜/文字选择，同时保留输入框可编辑
        let guardScript = WKUserScript(source: """
        (function () {
          var css = 'html,body{-webkit-touch-callout:none!important;-webkit-user-select:none!important;user-select:none!important;}'
            + 'input,textarea,select,[contenteditable="true"]{-webkit-user-select:text!important;user-select:text!important;-webkit-touch-callout:default!important;}'
            + '#player,#player *{-webkit-touch-callout:none!important;-webkit-user-select:none!important;user-select:none!important;-webkit-tap-highlight-color:transparent!important;}';
          var style = document.createElement('style');
          style.id = 'hg-ios-guard';
          style.textContent = css;
          (document.head || document.documentElement).appendChild(style);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        configuration.userContentController.addUserScript(guardScript)
        // 默认 WKWebsiteDataStore.default()，登录 Cookie / localStorage 持久化。

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor.appBackground
        webView.underPageBackgroundColor = UIColor.appBackground
        webView.scrollView.backgroundColor = UIColor.appBackground
        // 铺满全屏，安全区交给网页自己的 env(safe-area-inset-*) 处理。
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.scrollView.delaysContentTouches = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observe(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.lastRequestedURL != url || coordinator.lastReloadID != reloadID {
            coordinator.lastRequestedURL = url
            coordinator.lastReloadID = reloadID
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebView
        var lastRequestedURL: URL?
        var lastReloadID: UUID?
        private var progressObservation: NSKeyValueObservation?

        init(parent: WebView) {
            self.parent = parent
        }

        func observe(_ webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                let value = webView.estimatedProgress
                DispatchQueue.main.async {
                    self?.parent.onProgress(value)
                }
            }
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.onStartLoading()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.onProgress(1)
                self?.parent.onFinishLoading()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handle(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handle(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if ["http", "https", "about", "data", "blob", "javascript", "file"].contains(scheme) {
                decisionHandler(.allow)
            } else {
                // 非 http/https 链接交给系统打开对应 App。
                DispatchQueue.main.async {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
                decisionHandler(.cancel)
            }
        }

        private func handle(_ error: Error) {
            if shouldIgnore(error) { return }
            let message = describe(error)
            DispatchQueue.main.async { [weak self] in
                self?.parent.onFailure(message)
            }
        }

        private func shouldIgnore(_ error: Error) -> Bool {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
            // 102 = NSURLErrorFrameLoadInterruptedByPolicyChange（Swift 未导出该常量）
            if ns.domain == NSURLErrorDomain && ns.code == 102 { return true }
            if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return true }
            return false
        }

        private func describe(_ error: Error) -> String {
            let ns = error as NSError
            guard ns.domain == NSURLErrorDomain else { return ns.localizedDescription }
            switch ns.code {
            case NSURLErrorNotConnectedToInternet:
                return "网络未连接，请检查网络后重试"
            case NSURLErrorTimedOut:
                return "连接超时，服务器暂时没有响应"
            case NSURLErrorCannotFindHost:
                return "无法找到服务器，请检查地址是否正确"
            case NSURLErrorCannotConnectToHost:
                return "无法连接到服务器，请确认服务已启动"
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorServerCertificateHasUnknownRoot:
                return "HTTPS 安全连接失败（证书不受信任）"
            case NSURLErrorAppTransportSecurityRequiresSecureConnection:
                return "该地址不被允许加载（仅支持 HTTPS）"
            default:
                return ns.localizedDescription
            }
        }

        // MARK: - WKUIDelegate

        /// 彻底禁用 WKWebView 原生长按上下文菜单（玻璃预览框 / 放大镜 / 图片与视频长按菜单）
        func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo, completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
            completionHandler(nil)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, forNavigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // target=_blank / window.open：在当前 webView 打开，返回 nil。
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            present(alert, from: webView, fallback: completionHandler)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            present(alert, from: webView, fallback: { completionHandler(false) })
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { field in
                field.text = defaultText
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak alert] _ in
                completionHandler(alert?.textFields?.first?.text)
            })
            present(alert, from: webView, fallback: { completionHandler(nil) })
        }

        private func present(_ alert: UIAlertController, from webView: WKWebView, fallback: @escaping () -> Void) {
            guard let top = topViewController(from: webView) else {
                fallback()
                return
            }
            if top.presentedViewController != nil {
                top.dismiss(animated: false) {
                    self.topViewController(from: webView)?.present(alert, animated: true)
                }
            } else {
                top.present(alert, animated: true)
            }
        }

        private func topViewController(from webView: WKWebView) -> UIViewController? {
            guard let window = webView.window ?? UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
                .first else {
                return nil
            }
            var top = window.rootViewController
            while let presented = top?.presentedViewController {
                top = presented
            }
            return top
        }
    }
}

extension UIColor {
    static let appBackground = UIColor(red: 0x0e / 255.0, green: 0x0f / 255.0, blue: 0x13 / 255.0, alpha: 1)
}
