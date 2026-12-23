// SPDX-License-Identifier: Apache-2.0
import LocalAuthentication
import SwiftUI
import UIKit
import WebKit
import WidgetKit

/// One web view onto the Houses app. Everything a house shows is the page's; this only keeps the page in the app
/// and sends what should leave it to the system browser.
struct HousesWebView: UIViewRepresentable {
    let start: URL
    /// How many times the widget has asked for a house, so asking for the same one again still goes there.
    var taps = 0
    let home: URL
    /// The Houses app's first page has drawn; and loading it failed, so the startup says so while this keeps trying.
    var ready: () -> Void = {}
    var failed: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        let c = Coordinator(start: start, home: home, ready: ready, failed: failed)
        c.taps = taps
        return c
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // The panel opens the payment page a beat after the tap, once the address is claimed (docs/apps.md).
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let messages = HousesMessages(home: home)
        config.userContentController.add(messages, name: "houses")
        context.coordinator.nearby = messages.nearby
        let view = ColumnWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = UIColor(named: "Night")
        view.scrollView.backgroundColor = UIColor(named: "Night")
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsBackForwardNavigationGestures = false
        #if DEBUG
        view.isInspectable = true
        #endif
        view.load(URLRequest(url: start))
        return view
    }

    /// A tap on the widget while the app is open moves the page to that house.
    func updateUIView(_ view: WKWebView, context: Context) {
        if context.coordinator.taps != taps {
            context.coordinator.taps = taps
            view.load(URLRequest(url: start))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let start: URL, home: URL
        var taps = 0
        let ready: () -> Void, failed: () -> Void
        weak var nearby: NearbyShell?
        private var shown = false
        init(start: URL, home: URL, ready: @escaping () -> Void, failed: @escaping () -> Void) {
            self.start = start; self.home = home; self.ready = ready; self.failed = failed
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            nearby?.reset()
            (webView as? ColumnWebView)?.tell()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            (webView as? ColumnWebView)?.tell()
            if !shown { shown = true; ready() }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { retry(webView, error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { retry(webView, error) }

        /// Until the first page has drawn, a failed load is said under the house and tried again every few seconds.
        private func retry(_ webView: WKWebView, _ error: Error) {
            guard !shown, (error as NSError).code != NSURLErrorCancelled else { return }
            failed()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak webView, start] in
                if let webView, !self.shown { webView.load(URLRequest(url: start)) }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            let main = action.targetFrame?.isMainFrame ?? true
            if Shell.opensOutside(url, mainFrame: main, home: home) {
                UIApplication.shared.open(Shell.outside(url, unlock: .here()))
                return decisionHandler(.cancel)
            }
            decisionHandler(.allow)
        }

        /// window.open and target="_blank", from the page or any house inside it: never a second web view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if Shell.opensOutside(url, mainFrame: true, home: home) { UIApplication.shared.open(Shell.outside(url, unlock: .here())) } else { webView.load(action.request) }
            }
            return nil
        }

        /// The web content process can be ended by the system while the app is behind another; start the page again.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            nearby?.reset()
            webView.reload()
        }
    }
}

/// The Houses app's list, handed over for the widget (`houses:list`), the house it opened (`houses:opened`), its asks
/// for this phone's push identity (`houses:push-identity`, answered as an event) and to stop (`houses:push-off`), and
/// setting up a hub nearby (`nearby:*`, NearbyShell).
final class HousesMessages: NSObject, WKScriptMessageHandler {
    let home: URL
    let nearby = NearbyShell()
    init(home: URL) { self.home = home }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard Shell.trusts(mainFrame: message.frameInfo.isMainFrame, host: message.frameInfo.securityOrigin.host, home: home) else { return }
        if let ask = NearbyAsk.parse(message.body) { return nearby.handle(ask, from: message.webView) }
        guard let said = HousesMessage.parse(message.body) else { return }
        switch said {
        case .list(let houses):
            guard HouseStore.save(houses) else { return }
        case .opened(let id):
            guard HouseStore.opened != id else { return }
            HouseStore.opened = id
        case .pushIdentity:
            let page = message.webView
            Task { @MainActor [weak page] in
                let answer = await PushRegistration.shared.identity()
                answer.tell(page)
            }
            return
        case .pushOff:
            PushAnswer.off.tell(message.webView)
            return
        }
        WidgetCenter.shared.reloadTimelines(ofKind: HouseWidgetKind.kind)
    }
}

extension PushAnswer {
    func tell(_ page: WKWebView?) {
        page?.evaluateJavaScript(script, completionHandler: nil)
    }
}

/// Tells the page where the phone's side column is, whenever it moves (ColumnTests).
final class ColumnWebView: WKWebView {
    private var said: Column??

    override func layoutSubviews() {
        super.layoutSubviews()
        let now = column()
        if said != .some(now) { said = now; tell() }
    }

    func tell() { evaluateJavaScript(Column.script(column()), completionHandler: nil) }

    private func column() -> Column? {
        var occluded: [CGRect] = []
        if #available(iOS 27.1, *) { occluded = reservedRegions(kind: .occlusion).map(\.frame) }
        return Column.of(size: bounds.size, left: safeAreaInsets.left, right: safeAreaInsets.right, occluded: occluded)
    }
}

extension Shell.Unlock {
    /// biometryType is filled in by canEvaluatePolicy even when nothing is enrolled, so a phone whose Touch ID isn't set
    /// up still says touchid, not ready. Locked out after too many tries is still set up.
    static func here() -> Shell.Unlock {
        let context = LAContext()
        var error: NSError?
        let ready = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            || error?.code == LAError.biometryLockout.rawValue
        switch context.biometryType {
        case .faceID: return .init(kind: "faceid", ready: ready)
        case .touchID: return .init(kind: "touchid", ready: ready)
        case .opticID: return .init(kind: "opticid", ready: ready)
        default: return .init(kind: "none", ready: false)
        }
    }
}
