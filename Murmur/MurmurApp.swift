import SwiftUI
import WebKit

@main
struct MurmurApp: App {
    @StateObject private var link = Link()
    @State private var failed = false
    @State private var tries = 0
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color("Paper").ignoresSafeArea()
                if failed || link.address("https", "/") == nil {
                    Offline(link: link) { failed = false; tries += 1 }
                } else {
                    Page(link: link, awake: phase != .background, failed: $failed).id(tries).ignoresSafeArea()
                }
            }
        }
    }
}

/// Shown when the PC, and so the page, can't be reached.
struct Offline: View {
    @ObservedObject var link: Link
    let again: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Can't reach your PC").font(.system(.largeTitle, design: .serif))
            Text("Check that it is awake, Murmur is running on it, and Tailscale is on.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            TextField("my-pc.example.ts.net", text: $link.host)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .multilineTextAlignment(.center).font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
            Spacer()
            Button(action: again) {
                Text("Try again").fontWeight(.semibold).foregroundStyle(Color("Paper"))
                    .frame(maxWidth: .infinity, minHeight: 56).background(Color.primary, in: Capsule())
            }
            if link.on { Button("Stop listening") { link.stop() }.foregroundStyle(.secondary).frame(minHeight: 44) }
        }
        .padding(.horizontal, 24).padding(.bottom, 14)
    }
}

/// The screens. They come from the PC, so changing them there changes the app.
struct Page: UIViewRepresentable {
    let link: Link
    let awake: Bool
    @Binding var failed: Bool

    func makeCoordinator() -> Guide { Guide(link: link, failed: $failed) }

    func makeUIView(context: Context) -> WKWebView {
        let guide = context.coordinator
        let setup = WKWebViewConfiguration()
        setup.userContentController.add(guide, name: "murmur")
        let web = WKWebView(frame: .zero, configuration: setup)
        web.navigationDelegate = guide
        web.uiDelegate = guide
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        guide.web = web
        guide.load()
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.awake = awake }

    static func dismantleUIView(_ web: WKWebView, coordinator: Guide) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "murmur")
        coordinator.link.show = nil
    }

    @MainActor
    final class Guide: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        let link: Link
        private var failed: Binding<Bool>
        weak var web: WKWebView?
        /// A page sleeps while the phone is locked, so it is told nothing then and catches up afterwards.
        var awake = true { didSet { if awake, !oldValue { link.catchUp() } } }

        init(link: Link, failed: Binding<Bool>) {
            self.link = link
            self.failed = failed
            super.init()
            link.show = { [weak self] json in
                guard let self, self.awake else { return }
                self.web?.evaluateJavaScript("window.murmur && murmur(\(json))", completionHandler: nil)
            }
        }

        func load() {
            guard let url = link.address("https", "/") else { return }
            web?.load(URLRequest(url: url, timeoutInterval: 12))
        }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == link.address("https", "/")?.host(),
                  let body = m.body as? [String: Any] else { return }
            link.fromPage(body)
        }

        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            a.request.url?.host() == link.address("https", "/")?.host() ? .allow : .cancel
        }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed.wrappedValue = true }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed.wrappedValue = true }
        func webViewWebContentProcessDidTerminate(_ w: WKWebView) { load() }

        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage text: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
            guard let top = w.window?.rootViewController else { return false }
            return await withCheckedContinuation { done in
                let box = UIAlertController(title: nil, message: text, preferredStyle: .alert)
                box.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
                box.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in done.resume(returning: true) })
                top.present(box, animated: true)
            }
        }
    }
}
