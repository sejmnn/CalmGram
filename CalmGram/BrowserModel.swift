import SwiftUI
import Observation
import WebKit
import AVFoundation

struct ReelItem: Identifiable, Equatable {
    let id: String
    var url: URL { NavigationGuard.canonicalReelURL(id: id) }
}

/// The native bottom bar. Each tab keeps its own web view alive, so switching
/// tabs is instant instead of reloading instagram.com.
enum AppTab: String, CaseIterable, Identifiable {
    case home, search, messages, profile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Domů"
        case .search: "Hledat"
        case .messages: "Zprávy"
        case .profile: "Profil"
        }
    }

    func icon(selected: Bool) -> String {
        switch self {
        case .home: selected ? "house.fill" : "house"
        case .search: "magnifyingglass"
        case .messages: selected ? "paperplane.fill" : "paperplane"
        case .profile: selected ? "person.crop.circle.fill" : "person.crop.circle"
        }
    }
}

@Observable
final class BrowserModel {
    /// The reel shown in the isolated sheet (sent in a chat, or on someone's profile).
    var reel: ReelItem?
    var toastText: String?
    var selectedTab: AppTab = .home {
        didSet { if oldValue != selectedTab { tabChanged() } }
    }
    /// A story or reel viewer is open: black, no tab bar, no status bar.
    var immersive = false
    /// Light, dark or follow the system. Instagram's page follows it too.
    var appearance: Appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "calm.appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "calm.appearance")
            applyAppearance()
        }
    }

    // Instagram's own background colors, as the page reports them.
    private(set) var bgLight = BrowserModel.storedColor("calm.bg.light") ?? .white
    private(set) var bgDark = BrowserModel.storedColor("calm.bg.dark") ?? UIColor(red: 12/255, green: 16/255, blue: 20/255, alpha: 1)

    /// Instagram's background, for light or dark as the view's traits say.
    var pageBackground: UIColor {
        let light = bgLight, dark = bgDark
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    func learnBackground(_ css: String, dark: Bool) {
        let nums = css.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard nums.count >= 3 else { return }
        let color = UIColor(red: nums[0]/255, green: nums[1]/255, blue: nums[2]/255, alpha: 1)
        let key = dark ? "calm.bg.dark" : "calm.bg.light"
        guard color != (dark ? bgDark : bgLight) else { return }
        if dark { bgDark = color } else { bgLight = color }
        UserDefaults.standard.set([nums[0], nums[1], nums[2]], forKey: key)
        let bg = pageBackground
        webViews.values.forEach { $0.backgroundColor = bg; $0.scrollView.backgroundColor = bg }
    }

    private static func storedColor(_ key: String) -> UIColor? {
        guard let n = UserDefaults.standard.array(forKey: key) as? [Double], n.count == 3 else { return nil }
        return UIColor(red: n[0]/255, green: n[1]/255, blue: n[2]/255, alpha: 1)
    }

    /// Whether pages should be dark right now (setting, or the system's).
    var effectiveDark: Bool {
        appearance == .dark || (appearance == .system && UIScreen.main.traitCollection.userInterfaceStyle == .dark)
    }

    /// Recolors every page in place: no reload, no white flash.
    func applyAppearance() {
        let dark = effectiveDark
        for (tab, web) in webViews {
            CalmWebView.installScripts(web.configuration.userContentController, mode: .tab(tab), dark: dark)
            web.evaluateJavaScript("window.__calmSetDark && window.__calmSetDark(\(dark))")
        }
    }
    /// The tab bar hides inside a chat thread and in viewers, like the real app.
    var showsTabBar = true
    /// Tabs whose page has drawn real content at least once.
    var readyTabs: Set<AppTab> = []
    /// Tabs whose web view exists. Others are created on first visit.
    var loadedTabs: Set<AppTab> = [.home]
    private(set) var username: String? = UserDefaults.standard.string(forKey: "calm.username")

    @ObservationIgnored var webViews: [AppTab: WKWebView] = [:]
    @ObservationIgnored private var pendingURL: [AppTab: URL] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func rootURL(for tab: AppTab) -> URL {
        let base = "https://www.instagram.com"
        switch tab {
        case .home: return NavigationGuard.followingFeed
        case .search: return NavigationGuard.search
        case .messages: return URL(string: base + "/direct/inbox/")!
        case .profile:
            guard let username else { return NavigationGuard.home } // until we learn it
            return URL(string: base + "/\(username)/")!
        }
    }

    /// First URL for a tab's web view: a pending deep link, or the tab root.
    func takeStartURL(for tab: AppTab) -> URL {
        pendingURL.removeValue(forKey: tab) ?? rootURL(for: tab)
    }

    func select(_ tab: AppTab) {
        if tab == selectedTab {
            returnToTop(of: tab)
        } else {
            loadedTabs.insert(tab)
            selectedTab = tab
        }
    }

    /// Re-tapping the active tab: scroll up, or go back to the tab's first page.
    private func returnToTop(of tab: AppTab) {
        guard let web = webViews[tab] else { return }
        if web.url?.path == rootURL(for: tab).path || web.backForwardList.backList.isEmpty {
            web.evaluateJavaScript("window.scrollTo({top: 0, behavior: 'smooth'})")
        } else if let first = web.backForwardList.backList.first {
            web.go(to: first)
        }
    }

    /// Opens a URL in another tab (e.g. a chat link tapped on the home feed).
    func open(_ url: URL?, in tab: AppTab) {
        if let url {
            if let web = webViews[tab] {
                if web.url?.path != url.path { web.load(URLRequest(url: url)) }
            } else {
                pendingURL[tab] = url
            }
        }
        loadedTabs.insert(tab)
        selectedTab = tab
    }

    func learnUsername(_ name: String) {
        guard name != username else { return }
        username = name
        UserDefaults.standard.set(name, forKey: "calm.username")
        // The profile tab was opened before we knew who you are: show your profile now.
        if let web = webViews[.profile], (web.url?.path ?? "/") == "/" {
            web.load(URLRequest(url: rootURL(for: .profile)))
        }
    }

    /// After coming back to the app or an audio interruption (call, Siri,
    /// another app): reactivate audio and let the visible tab play again.
    func resumeMedia() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        webViews[selectedTab]?.setAllMediaPlaybackSuspended(false)
        webViews[selectedTab]?.evaluateJavaScript("window.__calmResumeMedia && window.__calmResumeMedia()")
    }

    /// Only the visible tab may play sound; ask the new tab whether it shows a viewer.
    /// Dark viewer (stories, a reel in a chat): black around it and light
    /// status bar text, while the pages themselves keep their own appearance.
    func setImmersive(_ on: Bool) {
        guard on != immersive else { return }
        if on {
            let style = appearance.style ?? UIScreen.main.traitCollection.userInterfaceStyle
            webViews.values.forEach { $0.overrideUserInterfaceStyle = style }
            immersive = true
        } else {
            immersive = false
            // Unpin once the app has gone back to its normal appearance.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, !self.immersive else { return }
                self.webViews.values.forEach { $0.overrideUserInterfaceStyle = .unspecified }
            }
        }
    }

    private func tabChanged() {
        setImmersive(false)
        showsTabBar = true
        for (tab, web) in webViews {
            if tab == selectedTab {
                web.setAllMediaPlaybackSuspended(false)
                web.evaluateJavaScript("window.__calmReportChrome && window.__calmReportChrome(true)")
            } else {
                web.pauseAllMediaPlayback()
                web.setAllMediaPlaybackSuspended(true)
            }
        }
    }

    func showToast(_ text: String) {
        toastText = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.toastText = nil
        }
    }

    func openReel(id: String) {
        guard reel == nil else { return }
        reel = ReelItem(id: id)
    }
}

struct ToastView: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.thinMaterial, in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Podle systému"
        case .light: "Světlý"
        case .dark: "Tmavý"
        }
    }

    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var style: UIUserInterfaceStyle? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
