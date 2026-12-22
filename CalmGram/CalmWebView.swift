import SwiftUI
import WebKit
import Network

enum WebMode: Equatable {
    case tab(AppTab)
    case reel(id: String)
    case comments(id: String)

    var context: NavContext {
        switch self {
        case .tab: .main
        case .reel(let id): .isolatedReel(id: id)
        case .comments(let id): .comments(id: id)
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
        #if DEBUG
        // Test runs without a network: CALM_OFFLINE=1 sends everything to a dead proxy.
        config.websiteDataStore.proxyConfigurations = ProcessInfo.processInfo.environment["CALM_OFFLINE"] == nil ? []
            : [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))]
        #endif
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
        web.scrollView.showsHorizontalScrollIndicator = false
        web.hideKeyboardAccessoryBar()
        // Exactly what Safari on iPhone sends, so Instagram serves its real mobile layout.
        web.customUserAgent = Self.userAgent
        web.isOpaque = false
        var background = model.pageBackground
        if case .comments = mode { background = CommentsSheet.background(dark: model.effectiveDark) }
        web.backgroundColor = background
        web.scrollView.backgroundColor = background
        #if DEBUG
        if #available(iOS 16.4, *) { web.isInspectable = true }
        #endif

        if mode.tab != nil {
            let refresh = UIRefreshControl()
            refresh.addTarget(coordinator, action: #selector(Coordinator.pullToRefresh(_:)), for: .valueChanged)
            web.scrollView.refreshControl = refresh
            coordinator.refreshControl = refresh
        }

        coordinator.attach(web)
        let start: URL = switch mode {
        case .tab(let tab): model.takeStartURL(for: tab)
        case .reel(let id): NavigationGuard.canonicalReelURL(id: id)
        case .comments(let id): NavigationGuard.commentsURL(id: id)
        }
        web.load(URLRequest(url: start))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if let tab = coordinator.mode.tab, coordinator.model.webViews[tab] === uiView { coordinator.model.webViews[tab] = nil }
        // The blank page below must not report to the model as this tab.
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        coordinator.detach()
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

    /// Test runs can shorten the feed: CALM_FEED_DAYS=0.05
    private static var debugOverrides: String {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["CALM_FEED_DAYS"], let days = Double(raw) {
            return "window.__calmFeedDays = \(days);"
        }
        #endif
        return ""
    }

    static func bootstrapScript(mode: WebMode, dark: Bool) -> String {
        let modeName: String, tabName: String, reelID: String
        switch mode {
        case .tab(let tab): modeName = "main"; tabName = jsString(tab.rawValue); reelID = "null"
        case .reel(let id): modeName = "reel"; tabName = "null"; reelID = jsString(id)
        case .comments(let id): modeName = "comments"; tabName = "null"; reelID = jsString(id)
        }
        return """
        window.__calmMode = \(jsString(modeName));
        window.__calmTab = \(tabName);
        window.__calmReelId = \(reelID);
        window.__calmDebug = \(isDebug);
        \(debugOverrides)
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
        var refreshControl: UIRefreshControl?
        /// The account session this page belongs to; stale pages are ignored.
        private let session: Int
        private var isCurrent: Bool { model.session == session }

        init(mode: WebMode, model: BrowserModel) {
            self.mode = mode
            self.model = model
            session = model.session
        }

        func detach() { urlObservation = nil }

        func attach(_ web: WKWebView) {
            webView = web
            switch mode {
            case .tab(let tab): model.webViews[tab] = web
            case .reel: model.reelWebView = web
            case .comments: model.commentsWebView = web
            }
            // Instagram is a single-page app: in-app navigation uses pushState,
            // which never reaches decidePolicyFor. Watching `url` catches it.
            urlObservation = web.observe(\.url, options: [.old, .new]) { [weak self] _, change in
                let new = change.newValue ?? nil
                let old = change.oldValue ?? nil
                MainActor.assumeIsolated { self?.urlChanged(to: new, from: old) }
            }
        }

        private func urlChanged(to new: URL?, from old: URL?) {
            guard isCurrent, let new, new != old else { return }
            // Back from a page opened out of a chat.
            if model.endsDetour(in: mode.tab, from: old, to: new) {
                model.returnFromDetour()
                if NavigationGuard.pathComponents(new).isEmpty, let web = webView { web.load(URLRequest(url: NavigationGuard.search)) }
                lastAllowedURL = new
                return
            }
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
            // Comments belong in the sheet, never on a page of their own.
            if let tab = mode.tab, tab == model.selectedTab, NavigationGuard.isInstagramHost(new.host),
               let id = NavigationGuard.commentsID(NavigationGuard.pathComponents(new)) {
                if let web = webView { undoNavigation(web) }
                model.openComments(id: id)
                return
            }
            // Chats live in the Messages tab ("Message" on a profile opens one here).
            if let tab = mode.tab, tab != .messages, tab == model.selectedTab,
               NavigationGuard.isInstagramHost(new.host), new.path.hasPrefix("/direct/") {
                if let web = webView { undoNavigation(web) }
                model.open(new, in: .messages)
                return
            }
            // Outside the chat (the inbox's "<" leads to the feed): go home
            // instead, and put the messages tab back on the inbox.
            if mode == .tab(.messages), NavigationGuard.isInstagramHost(new.host),
               !new.path.hasPrefix("/direct"), NavigationGuard.reelID(new.pathComponents.filter { $0 != "/" }) == nil,
               !new.path.hasPrefix("/accounts"), !new.path.hasPrefix("/challenge") {
                let c = NavigationGuard.pathComponents(new)
                // Login and consent steps belong here; so does a shared reel link.
                if c.first.map({ ["consent", "auth_platform", "share", "privacy", "legal"].contains($0) }) != true {
                    // Undo it, so swiping back later doesn't run into this page again.
                    let now = Date()
                    if now.timeIntervalSince(lastHomeForce) > 5 { homeForces = 0 }
                    lastHomeForce = now
                    homeForces += 1
                    guard homeForces <= 3 else { return }
                    if let web = webView { undoNavigation(web) }
                    // A background load must never pull the user to another tab.
                    guard model.selectedTab == .messages else { return }
                    if c.isEmpty { model.select(.home) } else { model.openDetour(new) }
                    return
                }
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
            case .leaveSheet(let url):
                model.leaveComments(to: url)
                return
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
                web.load(URLRequest(url: lastAllowedURL ?? mode.tab.map(model.rootURL) ?? NavigationGuard.home))
            }
        }

        // MARK: Swipe back

        /// The current page as a picture slides right; underneath, the web view
        /// has already gone back, so what you reveal is the real previous page.
        private var swipeSnap: UIView?
        private var swiping = false
        /// Back from a detour: this whole page slides off the tab it came from.
        private var peeling = false
        private var homeForces = 0
        private var lastHomeForce = Date.distantPast

        @objc func edgeSwipe(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let web = webView else { return }
            let width = web.bounds.width
            let x = max(0, g.translation(in: web.window).x) // the page itself may be moving
            switch g.state {
            case .began:
                if mode.tab == .search, let detour = model.detour, BrowserModel.samePath(web.url, detour.url) {
                    peeling = true
                    model.peeking = true
                    return
                }
                // On a tab's first page there is nothing to go back to (older
                // history can be the login or somebody else's feed).
                guard web.canGoBack, swipeSnap == nil, !(mode.tab.map(model.isAtRoot) ?? false),
                      let snap = web.snapshotView(afterScreenUpdates: false) else { return }
                snap.frame = web.bounds
                snap.layer.shadowColor = UIColor.black.cgColor
                snap.layer.shadowOpacity = 0.18
                snap.layer.shadowRadius = 12
                snap.layer.shadowOffset = CGSize(width: -3, height: 0)
                web.addSubview(snap)
                swipeSnap = snap
                swiping = true
                web.goBack()
            case .changed:
                if peeling { model.peelOffset = x }
                if swiping { swipeSnap?.transform = CGAffineTransform(translationX: x, y: 0) }
            case .ended, .cancelled, .failed:
                if peeling {
                    peeling = false
                    let commit = g.state == .ended && (x > width * 0.3 || g.velocity(in: web.window).x > 500)
                    withAnimation(.spring(response: 0.3, dampingFraction: 1)) {
                        model.peelOffset = commit ? width : 0
                    } completion: {
                        if commit { self.model.leaveDetour() }
                        self.model.peeking = false
                        self.model.peelOffset = 0
                    }
                    return
                }
                // Not a second swipe started while the first still animates.
                guard swiping, let snap = swipeSnap else { return }
                swiping = false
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
                removeCover(after: 10)
            }
            if cover == nil { isPullRefresh = false }
            sender.endRefreshing()
            web.reload()
        }

        // MARK: Cover full page loads with the previous screen

        /// Instagram sometimes does a full page load (white page + logo). Keep
        /// the last frame on screen until the new page has content.
        private func showCover(on web: WKWebView) {
            // Only the visible tab needs a cover (background tabs load unseen).
            guard cover == nil, swipeSnap == nil, !isPullRefresh, !(mode.tab == .search && model.detourLoading), web.url != nil, web.window != nil,
                  mode.tab == nil || mode.tab == model.selectedTab,
                  let snap = web.snapshotView(afterScreenUpdates: false) else { return }
            snap.frame = web.bounds
            snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            web.addSubview(snap)
            cover = snap
            removeCover(after: 6)
        }

        /// Going back to a tab's first page sometimes loads it from scratch: show
        /// how it looked last time (under the sliding page) until it is there.
        private func showRootPicture(on web: WKWebView, going url: URL) {
            guard cover == nil, let tab = mode.tab, let image = model.snapshots[tab],
                  BrowserModel.samePath(url, model.rootURL(for: tab)) else { return }
            let picture = UIImageView(image: image)
            picture.frame = web.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if let swipeSnap { web.insertSubview(picture, belowSubview: swipeSnap) } else { web.addSubview(picture) }
            cover = picture
            removeCover(after: 6)
        }

        /// Removes the cover shown now, not a newer one that replaced it meanwhile.
        private func removeCover(after delay: TimeInterval) {
            guard let c = cover else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak c] in
                guard let self, let c, self.cover === c else { return }
                self.removeCover()
            }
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
                if navigationAction.navigationType == .backForward { showRootPicture(on: webView, going: url) }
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
            if let tab = mode.tab {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, self.isCurrent else { return }
                    self.model.tabReady(tab)
                }
            } else if case .comments = mode {
                // Never leave the grey rows up if the page doesn't report itself.
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.model.commentsReady = true }
            }
            // Fallback if the page never reports "ready".
            removeCover(after: isPullRefresh ? 4 : 2)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            loadFailed(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            loadFailed(error)
        }

        private func loadFailed(_ error: Error) {
            let e = error as NSError
            // Replaced by another load, or stopped by our own rules: not a failure.
            if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
            if e.domain == "WebKitErrorDomain" && e.code == 102 { removeCover(); return }
            removeCover()
            isPullRefresh = false
            guard isCurrent else { return }
            if let tab = mode.tab, !model.readyTabs.contains(tab) {
                model.tabLost(tab, failed: true)
            } else if mode.tab == nil || mode.tab == model.selectedTab {
                model.showToast("Nepodařilo se načíst. Zkontroluj připojení.")
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // iOS killed the page (memory): loading screen instead of a white one.
            guard isCurrent else { return }
            if let tab = mode.tab {
                model.tabLost(tab, failed: false)
                webView.load(URLRequest(url: webView.url ?? model.rootURL(for: tab)))
            } else {
                webView.reload()
            }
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
            guard isCurrent, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "log":
                #if DEBUG
                print("CALM[\(mode.tab?.rawValue ?? "sheet")]", body["m"] as? String ?? "")
                #endif
            case "chrome":
                // No pull-to-refresh in a chat or a story: dragging down there
                // means scrolling, closing the keyboard or closing the story.
                let bar = body["bar"] as? Bool ?? true
                if mode.tab != nil { webView?.scrollView.refreshControl = bar ? refreshControl : nil }
                if let tab = mode.tab, tab == model.selectedTab {
                    model.setImmersive(body["immersive"] as? Bool ?? false)
                    model.showsTabBar = bar
                    model.dimmed = body["dim"] as? Bool ?? false
                }
            case "ready":
                // After a pull-to-refresh, give the fresh page a beat to paint.
                if isPullRefresh {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.removeCover() }
                } else {
                    removeCover()
                }
                if let tab = mode.tab { model.tabReady(tab) }
                if mode.tab == .search { model.detourLoading = false }
                if case .comments = mode { model.commentsReady = true }
                if mode.tab == nil || mode.tab == model.selectedTab { model.applySound() }
            case "openComments":
                if mode.tab != nil, let id = body["id"] as? String { model.openComments(id: id) }
            case "leaveSheet":
                if case .comments = mode, let href = body["href"] as? String,
                   let url = URL(string: href, relativeTo: NavigationGuard.home)?.absoluteURL {
                    apply(NavigationGuard.decide(url, from: nil, context: mode.context), alreadyNavigated: false)
                }
            case "openReel":
                if mode.tab != nil, let id = body["id"] as? String { model.openReel(id: id) }
            case "blocked":
                model.showToast(body["reason"] as? String ?? NavigationGuard.reelsOff)
            case "switchTab":
                guard mode.tab != nil, let raw = body["tab"] as? String, let tab = AppTab(rawValue: raw) else { return }
                let url = (body["href"] as? String).flatMap { URL(string: $0, relativeTo: NavigationGuard.home)?.absoluteURL }
                model.open(url, in: tab)
            case "haptic":
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case "soundOff":
                model.userMuted()
            case "dismissKeyboard":
                webView?.endEditing(true)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            case "bg":
                if mode.tab != nil, let color = body["color"] as? String, let dark = body["dark"] as? Bool {
                    model.learnBackground(color, dark: dark)
                }
            case "username":
                if mode.tab != nil, let name = body["name"] as? String, !name.isEmpty {
                    model.learnUsername(name)
                    if let url = (body["avatar"] as? String).flatMap(URL.init(string:)) { model.learnAvatar(url) }
                }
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
