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
    var comments: CommentsItem?
    var commentsReady = false
    var toastText: String?
    var selectedTab: AppTab = .home {
        didSet { if oldValue != selectedTab { tabChanged(from: oldValue) } }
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
        if dark != snapshotsDark { loadSnapshots() }
        for (tab, web) in webViews {
            CalmWebView.installScripts(web.configuration.userContentController, mode: .tab(tab), dark: dark)
            web.evaluateJavaScript("window.__calmSetDark && window.__calmSetDark(\(dark))")
        }
    }
    /// The page shows a sheet of its own (sharing): the status bar area dims too.
    var dimmed = false
    /// The tab bar hides inside a chat thread and in viewers, like the real app.
    var showsTabBar = true
    /// Tabs whose page has drawn real content at least once.
    private(set) var readyTabs: Set<AppTab> = []
    /// Tabs whose first page could not be loaded (offline): they show a retry screen.
    private(set) var failedTabs: Set<AppTab> = []

    func tabReady(_ tab: AppTab) {
        failedTabs.remove(tab)
        guard !readyTabs.contains(tab) else { return }
        readyTabs.insert(tab)
        let session = session
        // Keep the "last screen" pictures fresh even if the app gets killed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.session == session else { return }
            self.saveSnapshot(of: tab)
        }
        // Home is up: load the others one by one so they open instantly.
        if tab == .home {
            for (i, other) in [AppTab.messages, .profile, .search].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + Double(i) * 1.2) { [weak self] in
                    guard let self, self.session == session else { return }
                    self.loadedTabs.insert(other)
                }
            }
        }
    }

    /// The page of a tab died or never came: back to the loading (or retry) screen.
    func tabLost(_ tab: AppTab, failed: Bool) {
        readyTabs.remove(tab)
        if failed { failedTabs.insert(tab) }
        if tab == selectedTab { setImmersive(false); showsTabBar = true }
    }

    func retry(_ tab: AppTab) {
        failedTabs.remove(tab)
        guard let web = webViews[tab] else { return }
        web.load(URLRequest(url: rootURL(for: tab)))
    }

    func retryFailedTabs() { failedTabs.forEach(retry) }

    // MARK: Last-screen pictures
    // At launch (or after switching accounts) each tab shows what it looked like
    // last time while Instagram loads, instead of an empty loading screen.

    private(set) var snapshots: [AppTab: UIImage] = [:]
    @ObservationIgnored private var snapshotsDark = false

    init() {
        cleanSnapshots()
        loadSnapshots()
        finishInterruptedSwitch()
    }

    private static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]

    private func snapshotURL(_ tab: AppTab, account: String, dark: Bool) -> URL {
        Self.caches.appendingPathComponent("snap-\(account)-\(tab.rawValue)-\(dark ? "dark" : "light").jpg")
    }

    /// Pictures of removed accounts (or older versions) don't stay on the phone.
    private func cleanSnapshots() {
        let valid = Set(accounts.flatMap { a in AppTab.allCases.flatMap { t in
            [true, false].map { snapshotURL(t, account: a.id, dark: $0).lastPathComponent }
        } + [avatarFile(a.id).lastPathComponent] })
        for file in (try? FileManager.default.contentsOfDirectory(at: Self.caches, includingPropertiesForKeys: nil)) ?? []
        where ["snap-", "avatar-"].contains(where: file.lastPathComponent.hasPrefix) && !valid.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func loadSnapshots() {
        var out: [AppTab: UIImage] = [:]
        snapshotsDark = effectiveDark
        for tab in AppTab.allCases {
            let url = snapshotURL(tab, account: currentAccountID, dark: effectiveDark)
            if let img = UIImage(contentsOfFile: url.path) { out[tab] = img }
        }
        snapshots = out
        avatar = UIImage(contentsOfFile: avatarFile(currentAccountID).path)
    }

    /// A picture of the tab's main page (never of an open chat, story or login).
    func saveSnapshot(of tab: AppTab, completion: (() -> Void)? = nil) {
        guard let web = webViews[tab], readyTabs.contains(tab), !immersive, reel == nil, isAtRoot(tab) else {
            completion?(); return
        }
        let url = snapshotURL(tab, account: currentAccountID, dark: effectiveDark)
        let session = session, dark = effectiveDark
        web.takeSnapshot(with: nil) { [weak self] image, _ in
            if let image {
                if let self, self.session == session, self.effectiveDark == dark { self.snapshots[tab] = image }
                // Encoding takes tens of ms: not on the main thread.
                DispatchQueue.global(qos: .utility).async {
                    try? image.jpegData(compressionQuality: 0.75)?.write(to: url, options: [.atomic, .completeFileProtection])
                }
            }
            completion?()
        }
    }

    /// Whether a tab shows its own first page (feed, inbox, your profile...).
    func isAtRoot(_ tab: AppTab) -> Bool {
        Self.samePath(webViews[tab]?.url, rootURL(for: tab))
    }

    static func samePath(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return NavigationGuard.pathComponents(a) == NavigationGuard.pathComponents(b)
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
    /// Between two accounts: no web view may exist while the cookies are swapped.
    private(set) var switching = false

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
            saveSnapshot(of: selectedTab)
            try? await Task.sleep(for: .milliseconds(150))
            // The old pages go first: a request still running could otherwise
            // write the old account's cookies over the new one's.
            tearDownWebViews()
            try? await Task.sleep(for: .milliseconds(350))
            guard await CookieVault.store(as: from) else {
                finishSwitch()
                showToast("Účet se nepodařilo přepnout")
                return
            }
            // From here on a killed app can finish the switch at the next launch.
            UserDefaults.standard.set(id, forKey: Self.switchingKey)
            await CookieVault.restore(id)
            currentAccountID = id
            saveAccounts()
            UserDefaults.standard.removeObject(forKey: Self.switchingKey)
            finishSwitch()
            showToast(username.map { "Účet \($0)" } ?? "Přihlas se k novému účtu")
        }
    }

    private static let switchingKey = "calm.switchingTo"

    /// The app was killed in the middle of a switch: complete it before loading anything.
    private func finishInterruptedSwitch() {
        guard let id = UserDefaults.standard.string(forKey: Self.switchingKey) else { return }
        guard accounts.contains(where: { $0.id == id }) else {
            UserDefaults.standard.removeObject(forKey: Self.switchingKey); return
        }
        switching = true
        loadedTabs = []
        Task { @MainActor in
            await CookieVault.restore(id)
            currentAccountID = id
            saveAccounts()
            UserDefaults.standard.removeObject(forKey: Self.switchingKey)
            finishSwitch()
        }
    }

    /// No cookies: Instagram shows its login page.
    func addAccount() {
        guard !switching else { return }
        // An entry nobody logged in to yet is reused instead of piling up.
        if let empty = accounts.first(where: { $0.username == nil }) {
            switchAccount(to: empty.id)
            return
        }
        let account = Account(id: UUID().uuidString, username: nil)
        accounts.append(account)
        switchAccount(to: account.id)
    }

    /// Forgets another account (logs it out on this phone).
    func removeAccount(_ id: String) {
        guard id != currentAccountID, !switching, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts.remove(at: index)
        saveAccounts()
        CookieVault.delete(id)
        cleanSnapshots()
    }

    private func tearDownWebViews() {
        session += 1 // callbacks of the old pages are ignored from now on
        webViews.values.forEach { $0.pauseAllMediaPlayback(); $0.stopLoading() }
        webViews.removeAll()
        pendingURL.removeAll()
        reel = nil
        comments = nil
        readyTabs = []
        failedTabs = []
        loadedTabs = []
        selectedTab = .home
        setImmersive(false)
        showsTabBar = true
    }

    private func finishSwitch() {
        loadSnapshots()
        loadedTabs = [.home]
        switching = false
    }

    @ObservationIgnored var webViews: [AppTab: WKWebView] = [:]
    @ObservationIgnored weak var reelWebView: WKWebView?
    @ObservationIgnored weak var commentsWebView: WKWebView?

    // MARK: Volume buttons turn the sound on
    // Videos start muted (good). Pressing volume up unmutes what's playing,
    // like in the Instagram app: no need to find the speaker icon.

    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastVolume: Float = AVAudioSession.sharedInstance().outputVolume

    /// Sound was turned on with the volume button; lasts until the app is left.
    @ObservationIgnored private var soundIsOn = false
    @ObservationIgnored private var lastRouteChange = Date.distantPast

    func watchVolumeButtons() {
        guard volumeObservation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        lastVolume = session.outputVolume
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let new = change.newValue else { return }
            // A moment later, so a route change that caused this is known by then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard let self else { return }
                let up = new > self.lastVolume
                self.lastVolume = new
                // Plugging in headphones changes the volume too: that's not a button press.
                if up, UIApplication.shared.applicationState == .active, Date().timeIntervalSince(self.lastRouteChange) > 1.5 { self.soundOn() }
            }
        }
    }

    func audioRouteChanged() { lastRouteChange = Date() }

    /// The page the user is looking at: the open reel, or the current tab.
    private var visibleWeb: WKWebView? { reel != nil ? reelWebView : webViews[selectedTab] }

    private func soundOn() {
        soundIsOn = true
        applySound()
    }

    /// Pages forget it when they reload; called again when one is ready or shown.
    func applySound() {
        guard soundIsOn else { return }
        visibleWeb?.evaluateJavaScript("window.__calmSoundOn && window.__calmSoundOn()")
    }

    /// Leaving the app: next time videos start muted again.
    func soundOff() {
        soundIsOn = false
        let js = "window.__calmSoundOff && window.__calmSoundOff()"
        webViews.values.forEach { $0.evaluateJavaScript(js) }
        reelWebView?.evaluateJavaScript(js)
    }

    /// Muted again on the page: stop unmuting the next videos.
    func userMuted() { soundIsOn = false }

    /// Pauses a page the user can no longer see, remembering what was on.
    private func pause(_ web: WKWebView) {
        web.evaluateJavaScript("window.__calmMarkPlaying && window.__calmMarkPlaying()")
        web.pauseAllMediaPlayback()
    }

    /// Remembers what plays right now, to go on with it later.
    func markPlaying() {
        visibleWeb?.evaluateJavaScript("window.__calmMarkPlaying && window.__calmMarkPlaying()")
    }

    func pauseEverything() {
        webViews.values.forEach(pause)
        if let reelWebView { pause(reelWebView) }
    }

    func pauseTabs() { webViews.values.forEach(pause) }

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
        if tab == selectedTab, detour == nil || tab != .search {
            returnToTop(of: tab)
        } else {
            loadedTabs.insert(tab)
            selectedTab = tab
        }
    }

    /// Re-tapping the active tab: scroll up, or go back to the tab's first page.
    private func returnToTop(of tab: AppTab) {
        detour = nil
        guard let web = webViews[tab] else { return }
        let root = rootURL(for: tab)
        if isAtRoot(tab) {
            web.evaluateJavaScript("window.scrollTo({top: 0, behavior: 'smooth'})")
        } else if let item = web.backForwardList.backList.last(where: { Self.samePath($0.url, root) }) {
            web.go(to: item)
        } else {
            web.load(URLRequest(url: root))
        }
    }

    /// A profile or post opened from a chat or from comments. It loads in the
    /// Search tab's page, so the chat or feed behind keeps its exact place;
    /// the tab bar still shows the tab you came from, and back returns there.
    struct Detour: Equatable {
        let url: URL
        let origin: AppTab
        /// What the borrowed tab showed before (nil = it had no page yet).
        let previous: URL?
    }

    private(set) var detour: Detour? { didSet { if detour == nil { detourLoading = false } } }
    var detourLoading = false
    /// While swiping back from a detour, the tab it came from shows underneath.
    var peeking = false
    var peelOffset: CGFloat = 0

    /// Back by swipe: `tabChanged` puts the borrowed tab back as it was.
    func leaveDetour() {
        guard let origin = detour?.origin else { return }
        selectedTab = origin
    }

    /// The tab the bar highlights.
    var shownTab: AppTab { detour?.origin ?? selectedTab }

    func openDetour(_ url: URL) {
        let origin = shownTab
        guard selectedTab != .search else { return open(url, in: .search) }
        detourLoading = true
        let previous = webViews[.search]?.url
        open(url, in: .search)
        detour = Detour(url: url, origin: origin, previous: previous)
        // The borrowed page still shows Search until the new one is there.
        detourLoading = true
        let mine = detour
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.detour == mine { self?.detourLoading = false }
        }
    }

    /// True when going from `old` to `new` leaves the detour the way it came.
    func endsDetour(in tab: AppTab?, from old: URL?, to new: URL) -> Bool {
        guard let detour, tab == .search, Self.samePath(old, detour.url) else { return false }
        return Self.samePath(new, detour.previous) || NavigationGuard.pathComponents(new).isEmpty
    }

    func returnFromDetour() {
        guard let origin = detour?.origin else { return }
        detour = nil
        selectedTab = origin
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

    /// Your picture in the tab bar: shows at a glance which account is on.
    private(set) var avatar: UIImage?

    private func avatarFile(_ account: String) -> URL { Self.caches.appendingPathComponent("avatar-\(account).img") }

    func learnAvatar(_ url: URL) {
        guard url.scheme == "https", NavigationGuard.isInAppHost(url.host) else { return }
        let account = currentAccountID
        Task { @MainActor in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
            try? data.write(to: avatarFile(account), options: [.atomic, .completeFileProtection])
            if account == currentAccountID { avatar = image }
        }
    }

    func learnUsername(_ name: String) {
        // Logged in again (same or new account): tabs still on the login page move on.
        for (tab, web) in webViews where (web.url?.path ?? "").hasPrefix("/accounts/login") {
            web.load(URLRequest(url: rootURL(for: tab)))
        }
        guard name != username, let i = accounts.firstIndex(where: { $0.id == currentAccountID }) else { return }
        let justLoggedIn = accounts[i].username == nil
        accounts[i].username = name
        // Logged in to an account that is already in the list: keep one entry.
        for old in accounts where old.username == name && old.id != currentAccountID { CookieVault.delete(old.id) }
        accounts.removeAll { $0.username == name && $0.id != currentAccountID }
        cleanSnapshots()
        saveAccounts()
        // Just logged in: the other tabs are still on the login page.
        if justLoggedIn {
            for (tab, web) in webViews where tab != selectedTab || tab == .profile || (web.url?.path ?? "").hasPrefix("/accounts") {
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
        // The volume may have changed while we were away: not a button press here.
        lastVolume = session.outputVolume
        lastRouteChange = Date()
        resumeVisible()
    }

    /// What was playing on the visible page before it was hidden goes on.
    func resumeVisible() {
        visibleWeb?.evaluateJavaScript("window.__calmResumeMedia && window.__calmResumeMedia()")
    }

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
                // The system may have switched light/dark behind the black viewer.
                self.applyAppearance()
            }
        }
    }

    private func tabChanged(from old: AppTab) {
        if let left = detour {
            // The borrowed Search tab goes back to what it showed.
            detour = nil
            if let web = webViews[.search], Self.samePath(web.url, left.url) {
                if web.canGoBack { web.goBack() } else { web.load(URLRequest(url: rootURL(for: .search))) }
            }
        }
        saveSnapshot(of: old)
        setImmersive(false)
        dimmed = false
        showsTabBar = true
        // Only the visible tab may play. A plain pause: Instagram's player notices
        // it and stays usable (suspending media left it stuck: black video, silent
        // voice messages).
        for (tab, web) in webViews where tab != selectedTab { pause(web) }
        webViews[selectedTab]?.evaluateJavaScript("window.__calmReportChrome && window.__calmReportChrome(true)")
        resumeVisible()
        applySound()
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

    func openComments(id: String) {
        guard comments == nil, reel == nil, !id.isEmpty,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return }
        commentsReady = false
        comments = CommentsItem(id: id)
    }

    /// Something else was tapped in the comments: it opens in the tab behind.
    func leaveComments(to url: URL) {
        comments = nil
        let current = webViews[selectedTab]?.url
        switch NavigationGuard.decide(url, from: current) {
        case .allow: openDetour(url)
        case .openIsolatedReel, .redirect, .leaveSheet: showToast(NavigationGuard.reelsOff)
        case .block(let reason): showToast(reason)
        case .openExternally(let out): UIApplication.shared.open(out)
        }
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

    /// Saves the current login. False if the Keychain refused: then nothing may be deleted.
    @MainActor
    static func store(as id: String) async -> Bool {
        save(await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter(isLogin), for: id)
    }

    /// Replaces the current login with a saved one (or none, for a new account).
    @MainActor
    static func restore(_ id: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in await store.allCookies().filter(isLogin) { await store.deleteCookie(c) }
        for c in load(id) { await store.setCookie(c) }
    }

    static func save(_ cookies: [HTTPCookie], for id: String) -> Bool {
        let props = cookies.compactMap { c -> [String: Any]? in
            guard let p = c.properties else { return nil }
            // Dates and URLs as plain values for the plist.
            var out: [String: Any] = [:]
            for (k, v) in p {
                if let d = v as? Date { out[k.rawValue] = d.timeIntervalSince1970 }
                else if let u = v as? URL { out[k.rawValue] = u.absoluteString }
                else { out[k.rawValue] = v }
            }
            return out
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: props, format: .binary, options: 0) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
        // Update in place: the old copy is never gone before the new one is there.
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ id: String) -> [HTTPCookie] {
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
