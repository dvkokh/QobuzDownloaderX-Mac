import AppKit
import QobuzCore
import SwiftUI
import WebKit

@MainActor
final class BrowserLoginController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    @Published var location = "play.qobuz.com"
    @Published var message: String?
    private let completion: @MainActor (BrowserSession) -> Void
    private var poller: Task<Void, Never>?
    private var completed = false
    private static let sessionHandler = "qbdlxSession"

    // The player writes the session to localStorage after login. Observing that
    // write closes the sheet immediately instead of relying on page load state.
    private static let sessionObserverScript = """
    (function () {
        if (window.__qbdlxSessionHook) { return; }
        window.__qbdlxSessionHook = true;
        function send(value) {
            try { window.webkit.messageHandlers.\(sessionHandler).postMessage(String(value)); } catch (e) {}
        }
        try {
            var original = Storage.prototype.setItem;
            Storage.prototype.setItem = function (key, value) {
                original.call(this, key, value);
                if (key === 'localuser') { send(value); }
            };
        } catch (e) {}
        try {
            var current = localStorage.getItem('localuser');
            if (current) { send(current); }
        } catch (e) {}
    })();
    """

    init(completion: @escaping @MainActor (BrowserSession) -> Void) {
        self.completion = completion
        let configuration = WKWebViewConfiguration()
        // Each attempt has its own cookies and storage, fixing the fork's stale-account issue.
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        let content = webView.configuration.userContentController
        content.add(self, name: Self.sessionHandler)
        content.addUserScript(WKUserScript(source: Self.sessionObserverScript,
                                           injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    func start() {
        guard poller == nil else { return }
        webView.load(URLRequest(url: URL(string: "https://play.qobuz.com/login")!))
        poller = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.completed else { return }
                await self.readSession()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    func stop() {
        poller?.cancel()
        poller = nil
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.sessionHandler)
    }

    func checkNow() {
        Task { await readSession() }
    }

    private func readSession() async {
        location = webView.url?.host ?? "play.qobuz.com"
        guard BrowserSession.acceptsOrigin(webView.url) else { return }
        // No password injection, interception, or third-party frames. Read only the trusted player's own session.
        let script = """
        (function () {
            try { return localStorage.getItem('localuser') || sessionStorage.getItem('localuser'); }
            catch (e) { return null; }
        })()
        """
        do {
            let result = try await webView.evaluateJavaScript(script)
            guard !Task.isCancelled, BrowserSession.acceptsOrigin(webView.url) else { return }
            if let text = result as? String { consume(localUser: text) }
        } catch { /* The player can navigate while its storage is being read. Retry on the next poll. */ }
    }

    private func consume(localUser text: String) {
        guard !completed, BrowserSession.acceptsOrigin(webView.url) else { return }
        guard let session = BrowserSession(localUser: text) else {
            message = "Вход выполнен, но формат сессии Qobuz изменился. Используйте вход по токену."
            return
        }
        completed = true
        poller?.cancel()
        poller = nil
        completion(session)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.sessionHandler, let text = message.body as? String else { return }
        consume(localUser: text)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        location = webView.url?.host ?? "play.qobuz.com"
        message = nil
        // The hook can miss a write that happened before it was installed on a new document.
        Task { await readSession() }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if (error as NSError).code != NSURLErrorCancelled { message = "Страница входа не загрузилась. Проверьте подключение и повторите попытку." }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(), ["https", "about"].contains(scheme) else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
}

private struct BrowserCanvas: NSViewRepresentable {
    let controller: BrowserLoginController
    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct BrowserLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: BrowserLoginController
    init(completion: @escaping @MainActor (BrowserSession) -> Void) {
        _controller = StateObject(wrappedValue: BrowserLoginController(completion: completion))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.shield")
                VStack(alignment: .leading) {
                    Text("Вход в Qobuz").font(.headline)
                    Text(controller.location).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Проверить вход") { controller.checkNow() }
                Button("Перезагрузить") { controller.webView.reload() }
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            if let message = controller.message { Text(message).foregroundStyle(.red).padding(10) }
            BrowserCanvas(controller: controller)
        }
        // The Qobuz player itself refuses viewports narrower than 1024 CSS pixels.
        .frame(minWidth: 1100, idealWidth: 1120, minHeight: 600, idealHeight: 740)
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
    }
}
