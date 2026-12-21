import Foundation

/// Where a navigation happens: the main Instagram window, or the isolated
/// single-reel sheet that may show only one reel.
enum NavContext: Equatable {
    case main
    case isolatedReel(id: String)
}

enum NavDecision: Equatable {
    case allow
    case block(reason: String)
    case redirect(URL)
    case openIsolatedReel(id: String)
    case openExternally(URL)
}

/// The URL rules that remove Reels, Explore and endless browsing.
/// `Resources/calm.js` mirrors the reel/explore part of these rules so a tap
/// can be stopped before Instagram's router reacts; this type is the authority
/// and the backstop for every URL change the web view reports.
enum NavigationGuard {
    static let home = URL(string: "https://www.instagram.com/")!
    static let search = URL(string: "https://www.instagram.com/explore/search/")!
    /// Home shows only accounts you follow, newest first (not the "For you" mix).
    static let followingFeed = URL(string: "https://www.instagram.com/?variant=following")!

    static let reelsOff = "Reels jsou vypnuté 🙂"
    static let exploreOff = "Explore je vypnuté 🙂"
    static let isolatedOnly = "Tady je jen tenhle jeden reel"

    /// First path segments that are Instagram routes, not usernames.
    static let reservedRoots: Set<String> = [
        "direct", "explore", "accounts", "stories", "p", "reel", "reels", "tv",
        "about", "legal", "challenge", "emails", "notifications", "web", "api",
        "graphql", "ajax", "static", "oauth", "session", "privacy", "help",
        "press", "developer", "directory", "create", "your_activity", "lite",
        "locations", "topics", "nametag", "qr", "threads", "ar", "auth_platform",
        "account_verification", "archive", "bloks", "data", "download", "i",
        "invites", "m", "meta-verified", "signup", "terms", "logout", "saved",
    ]

    /// Profile sub-pages that stay available.
    static let profileTabs: Set<String> = ["tagged", "reposts", "followers", "following", "saved", "guides", "feed"]

    static func pathComponents(_ url: URL?) -> [String] {
        guard let url else { return [] }
        return url.path.split(separator: "/").map(String.init)
    }

    static func isInstagramHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "instagram.com" || host.hasSuffix(".instagram.com")
    }

    /// Hosts that may load inside the app (login through Facebook included).
    static func isInAppHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if host == "l.instagram.com" { return false } // outbound link redirector
        if isInstagramHost(host) { return true }
        let suffixes = ["facebook.com", "fbcdn.net", "cdninstagram.com", "fb.com", "meta.com"]
        return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func isProfile(_ c: [String]) -> Bool {
        guard let first = c.first, !reservedRoots.contains(first.lowercased()) else { return false }
        return c.count == 1 || profileTabs.contains(c[1].lowercased())
    }

    /// The reel id for `/reel/<id>`, `/reels/<id>` and `/<user>/reel/<id>`.
    static func reelID(_ c: [String]) -> String? {
        if c.count >= 2, c[0] == "reel" || (c[0] == "reels" && c[1] != "audio") { return c[1] }
        if c.count >= 3, !reservedRoots.contains(c[0].lowercased()), c[1] == "reel" { return c[2] }
        return nil
    }

    static func canonicalReelURL(id: String) -> URL {
        URL(string: "https://www.instagram.com/reel/\(id)/")!
    }

    static func decide(_ url: URL, from current: URL?, context: NavContext = .main) -> NavDecision {
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https": break
        case "about", "blob", "data": return .allow
        case "mailto", "tel", "sms": return .openExternally(url)
        default: return .block(reason: "Odkaz do jiné aplikace je vypnutý")
        }

        let host = url.host?.lowercased()
        if host == "l.instagram.com" {
            let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "u" }?.value.flatMap(URL.init(string:))
            return .openExternally(target ?? url)
        }
        guard isInAppHost(host) else { return .openExternally(url) }
        guard isInstagramHost(host) else {
            // Facebook login and CDN pages: fine in the main window only.
            return context == .main ? .allow : .block(reason: isolatedOnly)
        }

        let c = pathComponents(url)

        if case .isolatedReel(let id) = context {
            return reelID(c) == id ? .allow : .block(reason: isolatedOnly)
        }

        if let id = reelID(c) {
            if reelID(pathComponents(current)) == id { return .allow }
            let from = pathComponents(current)
            if from.first == "direct" || isProfile(from) {
                return .openIsolatedReel(id: id)
            }
            return .block(reason: reelsOff)
        }

        if c.first == "reels" { return .block(reason: reelsOff) }

        if c.first == "explore" {
            if c.count >= 2, c[1] == "search" { return .allow }
            if c.count == 1 { return .redirect(search) }
            return .block(reason: exploreOff) // tags, locations, grids
        }

        if c.count >= 2, !reservedRoots.contains(c[0].lowercased()),
           c[1] == "reels" || c[1] == "clips" {
            return .block(reason: reelsOff)
        }

        return .allow
    }
}
