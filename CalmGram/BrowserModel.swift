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
    var readyTabs: Set<AppTab> = [] {
        didSet {
            // Keep the "last screen" pictures fresh even if the app gets killed.
            if readyTabs.count > oldValue.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.saveSnapshots() }
            }
            // Home is up: quietly load the other tabs so they open instantly.
            if readyTabs.contains(.home), loadedTabs.count < AppTab.allCases.count, !prewarmQueued {
                prewarmQueued = true
                let session = session
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self, self.session == session else { return }
                    self.loadedTabs = Set(AppTab.allCases)
                }
            }
        }
    }
    @ObservationIgnored private var prewarmQueued = false

    // MARK: Last-screen pictures
    // At launch (or after switching accounts) each tab shows what it looked like
    // last time while Instagram loads, instead of an empty loading screen.

    private(set) var snapshots: [AppTab: UIImage] = [:]

    init() { loadSnapshots() }

    private func snapshotURL(_ tab: AppTab, account: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("snap-\(account)-\(tab.rawValue).jpg")
    }

    func loadSnapshots() {
        var out: [AppTab: UIImage] = [:]
        for tab in AppTab.allCases {
            if let img = UIImage(contentsOfFile: snapshotURL(tab, account: currentAccountID).path) { out[tab] = img }
        }
        snapshots = out
    }

    /// Pictures of every tab that shows real content (not while a viewer is open).
    func saveSnapshots(completion: (() -> Void)? = nil) {
        let account = currentAccountID
        let group = DispatchGroup()
        for (tab, web) in webViews where readyTabs.contains(tab) && !immersive && reel == nil {
            guard !(web.url?.path ?? "").hasPrefix("/accounts") else { continue }
            group.enter()
            web.takeSnapshot(with: nil) { [weak self] image, _ in
                if let self, let data = image?.jpegData(compressionQuality: 0.75) {
                    try? data.write(to: self.snapshotURL(tab, account: account), options: .atomic)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion?() }
    }

    /// Tabs whose web view exists. Others are created on first visit.
    var loadedTabs: Set<AppTab> = [.home]

    // MARK: Accounts
    // Every account keeps its own Instagram login cookies (in the Keychain).
    // Switching swaps them in the shared cookie store, so each account stays
    // logged in and changing accounts needs no password.

    struct Account: Codable, Identifiable, Equatable {
        var id: String
        var username: String?
        var title: String { username ?? "Nový účet" }
    }

    private(set) var accounts: [Account] = BrowserModel.loadAccounts()
    private(set) var currentAccountID: String = UserDefaults.standard.string(forKey: "calm.account") ?? "default"
    /// Changes on every account switch: the web views are rebuilt.
    private(set) var session = 0
    var username: String? { accounts.first { $0.id == currentAccountID }?.username }
    @ObservationIgnored private var switching = false

    private static func loadAccounts() -> [Account] {
        if let data = UserDefaults.standard.data(forKey: "calm.accounts"),
           let list = try? JSONDecoder().decode([Account].self, from: data), !list.isEmpty {
            return list
        }
        return [Account(id: "default", username: UserDefaults.standard.string(forKey: "calm.username"))]
    }

    private func saveAccounts() {
        UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: "calm.accounts")
        UserDefaults.standard.set(currentAccountID, forKey: "calm.account")
    }

    func switchAccount(to id: String) {
        guard id != currentAccountID, !switching, accounts.contains(where: { $0.id == id }) else { return }
        switching = true
        let from = currentAccountID
        Task { @MainActor in
            await withCheckedContinuation { done in saveSnapshots { done.resume() } }
            await CookieVault.swap(saveAs: from, restore: id)
            currentAccountID = id
            saveAccounts()
            rebuildWebViews()
            switching = false
            showToast(username.map { "Účet \($0)" } ?? "Přihlas se k novému účtu")
        }
    }

    /// No cookies: Instagram shows its login page.
    func addAccount() {
        guard !switching else { return }
        let account = Account(id: UUID().uuidString, username: nil)
        accounts.append(account)
        switchAccount(to: account.id)
    }

    /// Forgets another account (logs it out on this phone).
    func removeAccount(_ id: String) {
        guard id != currentAccountID, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts.remove(at: index)
        saveAccounts()
        CookieVault.delete(id)
    }

    private func rebuildWebViews() {
        webViews.values.forEach { $0.pauseAllMediaPlayback(); $0.stopLoading() }
        webViews.removeAll()
        pendingURL.removeAll()
        reel = nil
        readyTabs = []
        prewarmQueued = false
        loadSnapshots()
        loadedTabs = [.home]
        selectedTab = .home
        setImmersive(false)
        showsTabBar = true
        session += 1
    }

    @ObservationIgnored var webViews: [AppTab: WKWebView] = [:]
    @ObservationIgnored weak var reelWebView: WKWebView?

    // MARK: Volume buttons turn the sound on
    // Videos start muted (good). Pressing volume up unmutes what's playing,
    // like in the Instagram app: no need to find the speaker icon.

    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastVolume: Float = AVAudioSession.sharedInstance().outputVolume

    func watchVolumeButtons() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        lastVolume = session.outputVolume
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let new = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let up = new > self.lastVolume || new >= 0.999
                self.lastVolume = new
                if up { self.soundOn() }
            }
        }
    }

    private func soundOn() {
        let js = "window.__calmSoundOn && window.__calmSoundOn()"
        if reel != nil, let web = reelWebView { web.evaluateJavaScript(js); return }
        webViews[selectedTab]?.evaluateJavaScript(js)
    }

    /// Leaving the app: next time videos start muted again.
    func soundOff() {
        let js = "window.__calmSoundOff && window.__calmSoundOff()"
        webViews.values.forEach { $0.evaluateJavaScript(js) }
        reelWebView?.evaluateJavaScript(js)
    }
    @ObservationIgnored private var pendingURL: [AppTab: URL] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func rootURL(for tab: AppTab) -> URL {
        let base = "https://www.instagram.com"
        switch tab {
        case .home:
            // A freshly added account starts at the login page.
            if username == nil, currentAccountID != "default" {
                return URL(string: base + "/accounts/login/")!
            }
            return NavigationGuard.followingFeed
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
        guard name != username, let i = accounts.firstIndex(where: { $0.id == currentAccountID }) else { return }
        let justLoggedIn = accounts[i].username == nil
        accounts[i].username = name
        saveAccounts()
        // Just logged in: the other tabs are still on the login page.
        if justLoggedIn {
            for (tab, web) in webViews where tab != selectedTab || (web.url?.path ?? "").hasPrefix("/accounts") {
                web.load(URLRequest(url: rootURL(for: tab)))
            }
            return
        }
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
        saveSnapshots()
        setImmersive(false)
        showsTabBar = true
        for (tab, web) in webViews {
            if tab == selectedTab {
                web.setAllMediaPlaybackSuspended(false)
                web.evaluateJavaScript("window.__calmReportChrome && window.__calmReportChrome(true)")
            } else {
                // A plain pause: Instagram's player notices it and stays usable.
                // (Suspending media left its player stuck: black video, silent voice messages.)
                web.pauseAllMediaPlayback()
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

// MARK: - Saved logins

/// Instagram/Facebook cookies of each account, kept in the Keychain.
enum CookieVault {
    private static let service = "com.simon.calmgram.cookies"

    private static func isLogin(_ c: HTTPCookie) -> Bool {
        let d = c.domain.lowercased()
        return d.hasSuffix("instagram.com") || d.hasSuffix("facebook.com")
    }

    @MainActor
    static func swap(saveAs from: String, restore to: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let current = await store.allCookies().filter(isLogin)
        save(current, for: from)
        for c in current { await store.deleteCookie(c) }
        for c in load(to) { await store.setCookie(c) }
    }

    private static func save(_ cookies: [HTTPCookie], for id: String) {
        let props = cookies.compactMap { c -> [String: Any]? in
            guard var p = c.properties else { return nil }
            // Dates and URLs as plain values for the plist.
            for (k, v) in p {
                if let d = v as? Date { p[k] = d.timeIntervalSince1970 } else if let u = v as? URL { p[k] = u.absoluteString }
            }
            var out: [String: Any] = [:]
            for (k, v) in p { out[k.rawValue] = v }
            return out
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: props, format: .binary, options: 0) else { return }
        delete(id)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func load(_ id: String) -> [HTTPCookie] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return [] }
        return list.compactMap { raw in
            var p: [HTTPCookiePropertyKey: Any] = [:]
            for (k, v) in raw {
                let key = HTTPCookiePropertyKey(k)
                if key == .expires, let t = v as? Double { p[key] = Date(timeIntervalSince1970: t) } else { p[key] = v }
            }
            return HTTPCookie(properties: p)
        }
    }

    static func delete(_ id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
