import SwiftUI
import WebKit

enum WebMode: Equatable {
    case tab(AppTab)
    case reel(id: String)

    var context: NavContext {
        switch self {
        case .tab: .main
        case .reel(let id): .isolatedReel(id: id)
        }
    }

    var tab: AppTab? {
        if case .tab(let t) = self { return t }
        return nil
    }
}

/// instagram.com in a WKWebView, with CalmGram's CSS/JS injected and every
/// URL change checked by `NavigationGuard`.
struct CalmWebView: UIViewRepresentable {
    /// Exactly what Safari on iPhone sends, so Instagram serves its real mobile layout.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

    let mode: WebMode
    let model: BrowserModel

    func makeCoordinator() -> Coordinator { Coordinator(mode: mode, model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // stay logged in, shared by every tab (accounts swap cookies)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let ucc = config.userContentController
        ucc.add(WeakScriptHandler(coordinator), name: "calm")
        Self.installScripts(ucc, mode: mode, dark: model.effectiveDark)

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        // WebKit's own back swipe swaps a stale snapshot for the live page at the
        // end (a visible flash). Our edge swipe slides the live page instead.
        web.allowsBackForwardNavigationGestures = false
        if mode.tab != nil {
            let edge = UIScreenEdgePanGestureRecognizer(target: coordinator, action: #selector(Coordinator.edgeSwipe(_:)))
            edge.edges = .left
            web.addGestureRecognizer(edge)
        }
        web.allowsLinkPreview = false
        web.hideKeyboardAccessoryBar()
        // Exactly what Safari on iPhone sends, so Instagram serves its real mobile layout.
        web.customUserAgent = Self.userAgent
        web.isOpaque = false
        web.backgroundColor = model.pageBackground
        web.scrollView.backgroundColor = model.pageBackground
        #if DEBUG
        if #available(iOS 16.4, *) { web.isInspectable = true }
        #endif

        if mode.tab != nil {
            let refresh = UIRefreshControl()
            refresh.addTarget(coordinator, action: #selector(Coordinator.pullToRefresh(_:)), for: .valueChanged)
            web.scrollView.refreshControl = refresh
        }

        coordinator.attach(web)
        let start: URL = switch mode {
        case .tab(let tab): model.takeStartURL(for: tab)
        case .reel(let id): NavigationGuard.canonicalReelURL(id: id)
        }
        web.load(URLRequest(url: start))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if let tab = coordinator.mode.tab, coordinator.model.webViews[tab] === uiView { coordinator.model.webViews[tab] = nil }
        // Closing the reel sheet must silence it right away.
        uiView.pauseAllMediaPlayback()
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    static func resource(_ name: String, _ ext: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing \(name).\(ext) in bundle")
            return ""
        }
        return text
    }

    /// (Re)installs the page scripts. Called again when the appearance changes,
    /// so the next full page load starts in the right colors.
    static func installScripts(_ ucc: WKUserContentController, mode: WebMode, dark: Bool) {
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: bootstrapScript(mode: mode, dark: dark),
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: resource("calm", "js"),
                                       injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private static func jsString(_ s: String) -> String {
        let data = (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Sets the mode and injects calm.css before Instagram renders anything.
    #if DEBUG
    private static let isDebug = "true"
    #else
    private static let isDebug = "false"
    #endif

    static func bootstrapScript(mode: WebMode, dark: Bool) -> String {
        let modeName: String, tabName: String, reelID: String
        switch mode {
        case .tab(let tab): modeName = "main"; tabName = jsString(tab.rawValue); reelID = "null"
        case .reel(let id): modeName = "reel"; tabName = "null"; reelID = jsString(id)
        }
        return """
        window.__calmMode = \(jsString(modeName));
        window.__calmTab = \(tabName);
        window.__calmReelId = \(reelID);
        window.__calmDebug = \(isDebug);
        if (window.__calmDebug) {
          window.addEventListener('error', function (e) {
            try { window.webkit.messageHandlers.calm.postMessage({type: 'log', m: 'JS error: ' + e.message + ' @' + (e.filename || '') + ':' + e.lineno}); } catch (_) {}
          });
        }
        // The app decides light or dark, not Instagram's own setting: its colors
        // hang on one class on <html>, so we set that class and keep it set.
        (function () {
          window.__calmDark = \(dark);
          function apply() {
            var h = document.documentElement; if (!h) return;
            var want = window.__calmDark ? '__fb-dark-mode' : '__fb-light-mode';
            var other = window.__calmDark ? '__fb-light-mode' : '__fb-dark-mode';
            if (h.classList.contains(other)) h.classList.remove(other);
            if (!h.classList.contains(want)) h.classList.add(want);
            var cs = window.__calmDark ? 'dark' : 'light';
            if (h.style.colorScheme !== cs) h.style.colorScheme = cs;
          }
          window.__calmSetDark = function (on) { window.__calmDark = !!on; apply(); };
          apply();
          new MutationObserver(apply).observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'style'] });
        })();
        (function () {
          var s = document.createElement('style');
          s.id = 'calm-style';
          s.textContent = \(jsString(resource("calm", "css")));
          (document.head || document.documentElement).appendChild(s);
        })();
        """
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let mode: WebMode
        let model: BrowserModel
        private weak var webView: WKWebView?
        private var urlObservation: NSKeyValueObservation?
        private var lastAllowedURL: URL?
        private var reelReloads = 0
        private var cover: UIView?
        private var isPullRefresh = false

        init(mode: WebMode, model: BrowserModel) {
            self.mode = mode
            self.model = model
        }

        func attach(_ web: WKWebView) {
            webView = web
            if let tab = mode.tab { model.webViews[tab] = web } else { model.reelWebView = web }
            // Instagram is a single-page app: in-app navigation uses pushState,
            // which never reaches decidePolicyFor. Watching `url` catches it.
            urlObservation = web.observe(\.url, options: [.old, .new]) { [weak self] _, change in
                let new = change.newValue ?? nil
                let old = change.oldValue ?? nil
                MainActor.assumeIsolated { self?.urlChanged(to: new, from: old) }
            }
        }

        private func urlChanged(to new: URL?, from old: URL?) {
            guard let new, new != old else { return }
            // Home is always the Following feed, never the "For you" mix.
            if mode == .tab(.home), NavigationGuard.isInstagramHost(new.host), new.path == "/" || new.path.isEmpty,
               !(new.query ?? "").contains("variant=following") {
                // Logged out, Instagram keeps returning to "/": don't loop, let it show the login.
                let now = Date()
                if now.timeIntervalSince(lastHomeForce) > 5 { homeForces = 0 }
                lastHomeForce = now
                homeForces += 1
                if homeForces <= 2 {
                    webView?.load(URLRequest(url: NavigationGuard.followingFeed))
                    return
                }
            }
            // Outside the chat (the inbox's "<" leads to the feed): go home
            // instead, and put the messages tab back on the inbox.
            if mode == .tab(.messages), NavigationGuard.isInstagramHost(new.host),
               !new.path.hasPrefix("/direct"), NavigationGuard.reelID(new.pathComponents.filter { $0 != "/" }) == nil,
               !new.path.hasPrefix("/accounts"), !new.path.hasPrefix("/challenge") {
                webView?.load(URLRequest(url: model.rootURL(for: .messages)))
                if new.path == "/" || new.path.isEmpty {
                    model.select(.home)
                } else {
                    model.open(new, in: .home)
                }
                return
            }
            let decision = NavigationGuard.decide(new, from: old ?? lastAllowedURL, context: mode.context)
            if decision == .allow {
                lastAllowedURL = new
            } else {
                apply(decision, alreadyNavigated: true)
            }
        }

        /// Runs a non-allow decision. `alreadyNavigated` means the page is
        /// already on the forbidden URL (SPA route change) and must be undone.
        private func apply(_ decision: NavDecision, alreadyNavigated: Bool) {
            guard let web = webView else { return }
            switch decision {
            case .allow:
                return
            case .block(let reason):
                model.showToast(reason)
            case .redirect(let url):
                if url == NavigationGuard.search, mode.tab != nil, mode.tab != .search {
                    model.open(nil, in: .search)
                    if alreadyNavigated { undoNavigation(web) }
                } else {
                    web.load(URLRequest(url: url))
                }
                return
            case .openIsolatedReel(let id):
                model.openReel(id: id)
            case .openExternally(let url):
                UIApplication.shared.open(url)
            }
            if alreadyNavigated { undoNavigation(web) }
        }

        private func undoNavigation(_ web: WKWebView) {
            if case .reel(let id) = mode {
                // Guard against a redirect loop (e.g. Instagram bouncing to login).
                reelReloads += 1
                guard reelReloads <= 3 else { web.stopLoading(); return }
                web.load(URLRequest(url: NavigationGuard.canonicalReelURL(id: id)))
            } else if web.canGoBack {
                web.goBack()
            } else {
                web.load(URLRequest(url: lastAllowedURL ?? NavigationGuard.home))
            }
        }

        // MARK: Swipe back

        /// The current page as a picture slides right; underneath, the web view
        /// has already gone back, so what you reveal is the real previous page.
        private var swipeSnap: UIView?
        private var homeForces = 0
        private var lastHomeForce = Date.distantPast

        @objc func edgeSwipe(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let web = webView else { return }
            let width = web.bounds.width
            let x = max(0, g.translation(in: web).x)
            switch g.state {
            case .began:
                guard web.canGoBack, swipeSnap == nil,
                      let snap = web.snapshotView(afterScreenUpdates: false) else { return }
                snap.frame = web.bounds
                snap.layer.shadowColor = UIColor.black.cgColor
                snap.layer.shadowOpacity = 0.18
                snap.layer.shadowRadius = 12
                snap.layer.shadowOffset = CGSize(width: -3, height: 0)
                web.addSubview(snap)
                swipeSnap = snap
                web.goBack()
            case .changed:
                swipeSnap?.transform = CGAffineTransform(translationX: x, y: 0)
            case .ended, .cancelled, .failed:
                guard let snap = swipeSnap else { return }
                let velocity = g.velocity(in: web).x
                let commit = g.state == .ended && (x > width * 0.3 || velocity > 500)
                if !commit { web.goForward() }
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                               options: [.curveEaseOut, .allowUserInteraction]) {
                    snap.transform = commit ? CGAffineTransform(translationX: width, y: 0) : .identity
                } completion: { _ in
                    // When cancelled, give the page a moment to come forward again.
                    DispatchQueue.main.asyncAfter(deadline: .now() + (commit ? 0 : 0.25)) {
                        UIView.animate(withDuration: 0.1, animations: { snap.alpha = 0 }) { _ in snap.removeFromSuperview() }
                    }
                    self.swipeSnap = nil
                }
            default:
                break
            }
        }

        /// Pull to refresh: instead of Instagram's white page with its logo, the
        /// current screen stays put with a small native "refreshing" pill, and
        /// cross-fades to the fresh page once it has content.
        @objc func pullToRefresh(_ sender: UIRefreshControl) {
            guard let web = webView else { return }
            isPullRefresh = true
            if cover == nil, let snap = web.snapshotView(afterScreenUpdates: false) {
                snap.frame = web.bounds
                snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                let pill = RefreshPill()
                pill.translatesAutoresizingMaskIntoConstraints = false
                snap.addSubview(pill)
                NSLayoutConstraint.activate([
                    pill.centerXAnchor.constraint(equalTo: snap.centerXAnchor),
                    pill.topAnchor.constraint(equalTo: snap.topAnchor, constant: 64),
                ])
                pill.alpha = 0
                pill.transform = CGAffineTransform(translationX: 0, y: -20).scaledBy(x: 0.9, y: 0.9)
                web.addSubview(snap)
                cover = snap
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0) {
                    pill.alpha = 1; pill.transform = .identity
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.removeCover() }
            }
            sender.endRefreshing()
            web.reload()
        }

        // MARK: Cover full page loads with the previous screen

        /// Instagram sometimes does a full page load (white page + logo). Keep
        /// the last frame on screen until the new page has content.
        private func showCover(on web: WKWebView) {
            // Only the visible tab needs a cover (background tabs load unseen).
            guard cover == nil, swipeSnap == nil, !isPullRefresh, web.url != nil, web.window != nil,
                  mode.tab == nil || mode.tab == model.selectedTab,
                  let snap = web.snapshotView(afterScreenUpdates: false) else { return }
            snap.frame = web.bounds
            snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            web.addSubview(snap)
            cover = snap
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.removeCover() }
        }

        private func removeCover() {
            guard let c = cover else { return }
            cover = nil
            let slow = isPullRefresh
            isPullRefresh = false
            UIView.animate(withDuration: slow ? 0.3 : 0.12, delay: 0, options: [.curveEaseOut]) {
                c.alpha = 0
            } completion: { _ in c.removeFromSuperview() }
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  navigationAction.targetFrame?.isMainFrame ?? true else {
                decisionHandler(.allow)
                return
            }
            let decision = NavigationGuard.decide(url, from: webView.url, context: mode.context)
            if decision == .allow {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                apply(decision, alreadyNavigated: false)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            showCover(on: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            if let tab = mode.tab {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.model.readyTabs.insert(tab) }
            }
            // Fallback if the page never reports "ready".
            DispatchQueue.main.asyncAfter(deadline: .now() + (isPullRefresh ? 4 : 0.8)) { [weak self] in self?.removeCover() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            isPullRefresh = false
            removeCover()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            isPullRefresh = false
            removeCover()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            print("CALM[native] web process terminated, url=\(webView.url?.absoluteString ?? "nil")")
            webView.reload()
        }

        // MARK: WKUIDelegate

        /// target="_blank" links: keep Instagram inside, send the rest to Safari.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            let decision = NavigationGuard.decide(url, from: webView.url, context: mode.context)
            if decision == .allow {
                webView.load(navigationAction.request)
            } else {
                apply(decision, alreadyNavigated: false)
            }
            return nil
        }

        /// Microphone / camera for voice messages and video in chat.
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
            decisionHandler(NavigationGuard.isInstagramHost(origin.host) ? .grant : .deny)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            present(alert, from: webView) ?? completionHandler()
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Zrušit", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            present(alert, from: webView) ?? completionHandler(false)
        }

        private func present(_ alert: UIAlertController, from view: UIView) -> Void? {
            guard var top = view.window?.rootViewController else { return nil }
            while let next = top.presentedViewController { top = next }
            top.present(alert, animated: true)
            return ()
        }

        // MARK: WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "log":
                #if DEBUG
                print("CALM[\(mode.tab?.rawValue ?? "reel")]", body["m"] as? String ?? "")
                #endif
            case "chrome":
                if let tab = mode.tab, tab == model.selectedTab {
                    model.setImmersive(body["immersive"] as? Bool ?? false)
                    model.showsTabBar = body["bar"] as? Bool ?? true
                }
            case "ready":
                // After a pull-to-refresh, give the fresh page a beat to paint.
                if isPullRefresh {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.removeCover() }
                } else {
                    removeCover()
                }
                if let tab = mode.tab { model.readyTabs.insert(tab) }
            case "openReel":
                if mode.tab != nil, let id = body["id"] as? String { model.openReel(id: id) }
            case "blocked":
                model.showToast(body["reason"] as? String ?? NavigationGuard.reelsOff)
            case "switchTab":
                guard mode.tab != nil, let raw = body["tab"] as? String, let tab = AppTab(rawValue: raw) else { return }
                let url = (body["href"] as? String).flatMap { URL(string: $0, relativeTo: NavigationGuard.home)?.absoluteURL }
                model.open(url, in: tab)
            case "dismissKeyboard":
                webView?.endEditing(true)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            case "bg":
                if let color = body["color"] as? String, let dark = body["dark"] as? Bool {
                    model.learnBackground(color, dark: dark)
                }
            case "username":
                if let name = body["name"] as? String, !name.isEmpty { model.learnUsername(name) }
            default:
                break
            }
        }
    }
}

/// Breaks the retain cycle WKUserContentController would create with the coordinator.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// The small glass "refreshing" pill shown over the old screen while it reloads.
final class RefreshPill: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.layer.cornerRadius = 18
        blur.clipsToBounds = true
        addSubview(blur)
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let label = UILabel()
        label.text = "Načítám nové"
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .label
        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.15
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: leadingAnchor), blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor), blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - No form bar above the keyboard

extension WKWebView {
    /// WebKit puts a "˄ ˅ ✓" form bar above the keyboard; apps don't have one.
    /// The view that owns the keyboard gets a subclass whose accessory view is nil.
    func hideKeyboardAccessoryBar() {
        guard let content = scrollView.subviews.first(where: { String(describing: type(of: $0)).hasPrefix("WKContent") }),
              let base = object_getClass(content) else { return }
        let name = "CalmNoAccessory_" + NSStringFromClass(base)
        var subclass: AnyClass? = NSClassFromString(name)
        if subclass == nil, let made = objc_allocateClassPair(base, name, 0) {
            let block: @convention(block) (AnyObject) -> UIView? = { _ in nil }
            let imp = imp_implementationWithBlock(block)
            let sel = #selector(getter: UIResponder.inputAccessoryView)
            if let method = class_getInstanceMethod(UIView.self, sel) {
                class_addMethod(made, sel, imp, method_getTypeEncoding(method))
            }
            objc_registerClassPair(made)
            subclass = made
        }
        if let subclass { object_setClass(content, subclass) }
    }
}
