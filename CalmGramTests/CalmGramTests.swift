import Foundation
import Testing
@testable import CalmGram

@MainActor
struct NavigationGuardTests {
    private func u(_ s: String) -> URL { URL(string: s)! }
    private let ig = "https://www.instagram.com"

    private func decide(_ path: String, from: String? = nil, context: NavContext = .main) -> NavDecision {
        NavigationGuard.decide(u(ig + path), from: from.map { u(ig + $0) }, context: context)
    }

    @Test func feedChatProfilesAndStoriesAreAllowed() {
        for path in ["/", "/direct/inbox/", "/direct/t/123/", "/natgeo/", "/natgeo/tagged/",
                     "/natgeo/followers/", "/natgeo/following/", "/p/ABC123/", "/natgeo/p/ABC123/",
                     "/stories/natgeo/", "/stories/highlights/1789/", "/explore/search/",
                     "/accounts/login/", "/accounts/edit/"] {
            #expect(decide(path) == .allow, "\(path)")
        }
    }

    @Test func reelsFeedAndProfileReelsTabAreBlocked() {
        #expect(decide("/reels/") == .block(reason: NavigationGuard.reelsOff))
        #expect(decide("/reels/audio/123/") == .block(reason: NavigationGuard.reelsOff))
        #expect(decide("/natgeo/reels/") == .block(reason: NavigationGuard.reelsOff))
    }

    @Test func exploreGridRedirectsToSearchOnly() {
        #expect(decide("/explore/") == .redirect(NavigationGuard.search))
        #expect(decide("/explore/tags/cats/") == .block(reason: NavigationGuard.exploreOff))
        #expect(decide("/explore/locations/1/") == .block(reason: NavigationGuard.exploreOff))
    }

    @Test func keywordGridsAreBlocked() {
        #expect(decide("/explore/search/keyword/?q=cats") == .block(reason: NavigationGuard.exploreOff))
        #expect(decide("/popular/cats/") == .block(reason: NavigationGuard.exploreOff))
    }

    @Test func sharedReelLinksAndOddCase() {
        #expect(decide("/share/reel/TOKEN/", from: "/direct/t/1/") == .allow)
        #expect(decide("/reel/XYZ/", from: "/share/reel/TOKEN/") == .openIsolatedReel(id: "XYZ"))
        #expect(decide("/Reels/") == .block(reason: NavigationGuard.reelsOff))
        #expect(decide("/Explore/tags/cats/") == .block(reason: NavigationGuard.exploreOff))
    }

    @Test func outboundLinksCannotLaunchOtherApps() {
        let link = u("https://l.instagram.com/?u=someapp%3A%2F%2Fpay&e=abc")
        #expect(NavigationGuard.decide(link, from: nil) == .block(reason: "Tenhle odkaz nejde otevřít"))
    }

    @Test func reelFromChatOrProfileOpensIsolated() {
        #expect(decide("/reel/XYZ/", from: "/direct/t/123/") == .openIsolatedReel(id: "XYZ"))
        #expect(decide("/reels/XYZ/", from: "/direct/t/123/") == .openIsolatedReel(id: "XYZ"))
        #expect(decide("/reel/XYZ/", from: "/natgeo/") == .openIsolatedReel(id: "XYZ"))
        #expect(decide("/natgeo/reel/XYZ/", from: "/natgeo/") == .openIsolatedReel(id: "XYZ"))
    }

    @Test func reelFromFeedOrElsewhereIsBlocked() {
        #expect(decide("/reel/XYZ/", from: "/") == .block(reason: NavigationGuard.reelsOff))
        #expect(decide("/reel/XYZ/", from: "/p/ABC/") == .block(reason: NavigationGuard.reelsOff))
        #expect(decide("/reel/XYZ/", from: nil) == .block(reason: NavigationGuard.reelsOff))
    }

    @Test func isolatedSheetAllowsOnlyItsReel() {
        let ctx = NavContext.isolatedReel(id: "XYZ")
        #expect(decide("/reel/XYZ/", context: ctx) == .allow)
        #expect(decide("/reels/XYZ/", context: ctx) == .allow)
        #expect(decide("/reels/OTHER/", context: ctx) == .block(reason: NavigationGuard.isolatedOnly))
        #expect(decide("/natgeo/", context: ctx) == .block(reason: NavigationGuard.isolatedOnly))
        #expect(decide("/", context: ctx) == .block(reason: NavigationGuard.isolatedOnly))
    }

    @Test func outboundLinksOpenInSafari() {
        let bio = u("https://l.instagram.com/?u=https%3A%2F%2Fexample.com%2F&e=abc")
        #expect(NavigationGuard.decide(bio, from: nil) == .openExternally(u("https://example.com/")))
        #expect(NavigationGuard.decide(u("https://example.com/x"), from: nil) == .openExternally(u("https://example.com/x")))
        #expect(NavigationGuard.decide(u("https://www.facebook.com/login"), from: nil) == .allow)
        #expect(NavigationGuard.decide(u("instagram://user?username=x"), from: nil)
                == .block(reason: "Odkaz do jiné aplikace je vypnutý"))
    }

    @Test func commentsStayInTheirSheet() {
        let ctx = NavContext.comments(id: "ABC")
        let u = { (p: String) in URL(string: "https://www.instagram.com" + p)! }
        #expect(NavigationGuard.decide(u("/p/ABC/comments/"), from: nil, context: ctx) == .allow)
        #expect(NavigationGuard.decide(u("/p/ABC/"), from: nil, context: ctx) == .allow)
        #expect(NavigationGuard.decide(u("/p/XYZ/"), from: nil, context: ctx) == .leaveSheet(u("/p/XYZ/")))
        #expect(NavigationGuard.decide(u("/somebody/"), from: nil, context: ctx) == .leaveSheet(u("/somebody/")))
        #expect(NavigationGuard.commentsID(["p", "ABC", "comments"]) == "ABC")
        #expect(NavigationGuard.commentsID(["somebody", "p", "ABC", "comments"]) == "ABC")
        #expect(NavigationGuard.commentsID(["p", "ABC"]) == nil)
    }
}

@MainActor
struct CookieVaultTests {
    /// A saved login must come back exactly, or switching accounts logs you out.
    @Test func loginSurvivesTheKeychain() throws {
        let id = "test-" + UUID().uuidString
        defer { CookieVault.delete(id) }
        let expires = Date(timeIntervalSinceNow: 86_400 * 300)
        let cookie = try #require(HTTPCookie(properties: [
            .name: "sessionid", .value: "123%3Aabc%3A7", .domain: ".instagram.com", .path: "/",
            .secure: "TRUE", .expires: expires, HTTPCookiePropertyKey("HttpOnly"): "TRUE",
        ]))
        #expect(CookieVault.save([cookie], for: id))
        let back = try #require(CookieVault.load(id).first)
        #expect(back.name == "sessionid")
        #expect(back.value == "123%3Aabc%3A7")
        #expect(back.domain == ".instagram.com")
        #expect(back.isSecure)
        #expect(back.isHTTPOnly)
        #expect(abs((back.expiresDate ?? .distantPast).timeIntervalSince(expires)) < 2)

        // Saving again replaces, and nothing is left after deleting.
        #expect(CookieVault.save([], for: id))
        #expect(CookieVault.load(id).isEmpty)
    }
}
