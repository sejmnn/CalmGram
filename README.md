<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="CalmGram/Assets.xcassets/AppIcon.appiconset/icon-dark.png">
  <img src="CalmGram/Assets.xcassets/AppIcon.appiconset/icon-light.png" width="128" alt="CalmGram app icon">
</picture>

# CalmGram

**Instagram without the addictive parts.**

Your feed, stories, chats and profiles, without Reels, Explore or endless scrolling.

[![License](https://img.shields.io/badge/license-PolyForm%20Noncommercial-blue?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-lightgrey?style=flat-square)](#development)
[![Swift](https://img.shields.io/badge/Swift-orange?style=flat-square&logo=swift&logoColor=white)](#how-it-works)
[![Release](https://img.shields.io/github/v/release/sejmnn/CalmGram?style=flat-square)](https://github.com/sejmnn/CalmGram/releases/latest)

[Install](#install-with-sidestore-no-mac-needed-after-setup) · [Features](#what-it-does) · [Privacy](#privacy) · [FAQ](#troubleshooting--faq) · [Development](#development)

</div>

---

> [!NOTE]
> Unofficial. Not affiliated with, endorsed by or connected to Instagram or Meta.
> It uses no private API: it simply shows instagram.com in a web view and hides parts of the page.

**Why?** Instagram is useful for keeping up with people and talking to them. It is built, though,
to keep you scrolling. CalmGram keeps the first part and removes the second: the feed shows
people you follow and it ends, there are no Reels, and nothing is recommended to you.

| Kept | Removed |
| --- | --- |
| ✅ Following feed (people you follow, newest first) | 🚫 Reels tab and Reels page |
| ✅ Stories | 🚫 Explore grid |
| ✅ Notes | 🚫 Suggested posts |
| ✅ Chat | 🚫 Sponsored posts |
| ✅ Profiles | 🚫 Endless feed |
| ✅ Search for accounts | 🚫 Swiping from one reel to the next |
| ✅ Account switching | |

## What it does

- **Feed: only people you follow** (the *Following* feed), newest first, and it **ends**:
  after posts from the last 3 days (or Instagram's "You're all caught up") you get an
  end-of-feed card and the page stops loading more. Suggested posts, "Suggested for you"
  blocks and sponsored posts are hidden.
- **No Reels.** The Reels tab and Explore grid are hidden; reels in the feed are replaced by a
  small "Reel hidden" placeholder; `/reels`, `/explore` (except account search) and profile
  Reels tabs are blocked.
- **One exception:** a reel a friend sends you in a chat (or one opened from a profile) plays
  on its own, but you can't swipe on to other reels.
- **Stories, Notes, chat** (photos, videos, voice messages, reactions), **search for accounts**,
  any **profile** with posts, highlights and tagged posts, **account switching**.
- **Profiles:** swipe left/right to move between Posts / Reposts / Tagged.
- **Chat:** a quick vertical swipe on the messages closes the keyboard.
- **Appearance:** follows the system, or long-press the profile tab to pick Light or Dark. The
  pages are recolored live, no reload.
- **Pull to refresh** keeps the current screen in place with a small "refreshing" pill, instead
  of Instagram's blank page with its logo.
- **Sound:** voice messages and videos play even with the silent switch on, and playback
  resumes when you come back to the app or after a call or Siri.
- **Native shell:** a floating tab bar (Liquid Glass on iOS 26+, frosted material before),
  four tabs (home, search, messages, profile) that stay loaded so switching is instant,
  flash-free swipe-back from the left edge, no "open the app" banners.
- Links to other sites open in Safari. Facebook pages load in the app so that "Log in with
  Facebook" works.

The app's own labels (tab names, short notices such as "Reels jsou vypnuté 🙂", the end-of-feed
card) are in Czech.

### Limits

> [!IMPORTANT]
> Instagram changes its website often; the CSS/JS in `CalmGram/Resources` may need tweaks
> (see [When Instagram changes its site](#when-instagram-changes-its-site)).

- View-once photos/videos and calls are not available on the Instagram website, so not here either.
- No push notifications: Instagram only pushes to its own app. (A background checker exists in
  `NotificationChecker.swift`, but it's switched off; see [Privacy](#privacy).)

## Privacy

CalmGram has no server of its own and no accounts. What the code does, checked against the
source:

| | |
| --- | --- |
| **Talks to** | Instagram, plus Facebook/Meta domains for login and media. Nothing else |
| **Analytics** | None, and no third-party code |
| **Your login** | Instagram's cookies in the web view, on your device |
| **Notifications** | Off. The background checker is never started |
| **Logging** | Debug builds only. A Release `.ipa` logs nothing |

<details>
<summary>Details</summary>

- **Who it talks to.** The web view loads `instagram.com` and its subdomains. Facebook, Meta and
  Instagram's CDNs (`facebook.com`, `fb.com`, `meta.com`, `fbcdn.net`, `cdninstagram.com`) are
  also allowed in the app, for Facebook login and media (`NavigationGuard.isInAppHost`). Any
  other link opens in Safari. There is no other networking code in the app's active paths.
- **No analytics or tracking.** No analytics, crash-reporting or advertising SDK, and no
  third-party dependencies at all. The app only imports Apple frameworks.
- **Your login** lives in the web view's default website data store (`WKWebsiteDataStore.default()`),
  i.e. Instagram's cookies on your device, like in a browser. You log in on Instagram's own page inside the
  web view; the app has no login form of its own. The app's own settings (chosen
  appearance, your username, a few layout values) are stored in the app's `UserDefaults`.
- **Notifications are off.** `NotificationChecker` (a background check that would call
  Instagram's own endpoints with your cookies and raise local notifications) is never started:
  its `register()` call in `CalmGramApp.swift` is commented out, and nothing else calls it.
  Info.plist still declares the `fetch` background mode and its task identifier, which do
  nothing while the checker is off. The app also never asks for notification permission.
- **Logging.** The debug logging added in 7ba3693 (`calm.js`) prints the *names* of the
  requests Instagram's page makes (path plus the GraphQL operation name, no request content) to
  the Xcode console. It runs only when `window.__calmDebug` is true, which the app sets only in
  Debug builds (`#if DEBUG` in `CalmWebView.swift`), and the Swift side prints it only in
  Debug builds too. In a Release build, such as the published `.ipa`, nothing is logged and
  nothing is stored.
- **Permissions.** Camera, microphone and photo library are requested only when you use them in
  chat or stories (sending photos and videos, voice messages, saving media).

</details>

## Install with SideStore (no Mac needed after setup)

[SideStore](https://sidestore.io) installs and refreshes sideloaded apps right on the iPhone,
with your own free Apple ID. CalmGram is published as an unsigned `.ipa`; SideStore signs it.

1. **Set up SideStore once.** Follow the official guide at
   [docs.sidestore.io](https://docs.sidestore.io). The usual route today is
   [iLoader](https://github.com/nab138/iloader) on a Mac or Windows PC: connect the iPhone by
   USB, sign in with your Apple ID, and let it install SideStore and its pairing file.
   - **On Windows, iLoader needs iTunes** (iLoader's README links the Microsoft Store version).
   - You also need the VPN app the guide names (LocalDevVPN at the time of writing). SideStore
     uses it to talk to the phone itself.
2. **Turn on Developer Mode** on the iPhone (*Settings → Privacy & Security → Developer Mode*)
   if iOS asks for it, and restart.
3. **Download `CalmGram.ipa`** from the
   [latest release](https://github.com/sejmnn/CalmGram/releases/latest) on the iPhone
   (Safari saves it to *Files → Downloads*).
4. **Install it:** turn the **VPN on**, open SideStore → *My Apps* → **+** → pick `CalmGram.ipa`.
5. Open CalmGram and log in to Instagram.

> [!WARNING]
> Apps signed with a free Apple ID expire after 7 days. Open SideStore (**VPN on**) and tap
> *Refresh All* before then, or the app stops opening.

> [!TIP]
> SideStore can also refresh in the background. The VPN has to be on for that, too.

A free Apple ID allows 3 sideloaded apps at once (SideStore counts as one).

### Build the .ipa yourself

```sh
scripts/build-ipa.sh      # -> build/CalmGram.ipa (unsigned)
```

Needs a Mac with Xcode. See [Development](#development).

## Build and install from Xcode

Requirements: Xcode 26+, an iPhone on iOS 17+ (built and tested on iOS 27).

1. Open `CalmGram.xcodeproj`.
2. *Signing & Capabilities* → pick your team (a free Apple ID works) and change the bundle
   identifier to something of your own.
3. Pick your iPhone and press **Run**. On the phone: *Settings → Privacy & Security → Developer
   Mode*, and trust the developer certificate under *General → VPN & Device Management*.
4. Log in to Instagram inside the app.

With a free Apple ID the app has to be re-run from Xcode every 7 days.

## Updating

- **SideStore:** download the new `.ipa` from [Releases](https://github.com/sejmnn/CalmGram/releases)
  and install it over the old one (*My Apps* → **+**, VPN on). Your login stays.
- **Xcode:** pull the new code and press **Run** again.

## Troubleshooting / FAQ

<details>
<summary>The app stopped opening after about a week.</summary>

Apps signed with a free Apple ID expire after 7 days. Open SideStore with the VPN on and tap
*Refresh* (or *Refresh All*). Your login is kept.

</details>

<details>
<summary>SideStore can't install or refresh.</summary>

Check that the VPN app is on. SideStore uses it to reach the phone itself.

</details>

<details>
<summary>I can't install another sideloaded app.</summary>

A free Apple ID allows 3 sideloaded apps at once, and SideStore counts as one.

</details>

<details>
<summary>Something on Instagram looks broken, or reels show up again.</summary>

Instagram probably changed its website. CalmGram hides things with CSS and JavaScript in
`CalmGram/Resources`, which then needs updating. Please
[open an issue](https://github.com/sejmnn/CalmGram/issues) saying what you see. Developers:
see [When Instagram changes its site](#when-instagram-changes-its-site).

</details>

<details>
<summary>I get no notifications.</summary>

That is expected, see [Limits](#limits) and [Privacy](#privacy).

</details>

## How it works

CalmGram is a SwiftUI shell around four `WKWebView`s (home, search, messages, profile). Two
scripts are injected into every page: the CSS goes in before Instagram renders anything, and
the JS runs once the page is loaded. Every URL change also goes through a small set of Swift
rules (`NavigationGuard`) that allow, block, redirect or open a link outside the app.

```mermaid
flowchart TD
    A[SwiftUI shell] --> B[4 WKWebViews: home, search, messages, profile]
    B --> C[calm.css injected at document start]
    B --> D[calm.js runs after the page loads]
    B --> E{NavigationGuard}
    E -->|allowed| F[Page loads]
    E -->|blocked| G[Stays put, short notice]
    E -->|Explore| H[Redirect to account search]
    E -->|reel from a chat or profile| I[Opens on its own, no swiping on]
    E -->|other site| J[Opens in Safari]
```

| File | Role |
| --- | --- |
| `CalmGram/CalmWebView.swift` | `WKWebView` wrapper: injects the scripts, guards navigation, swipe-back, pull to refresh, media control |
| `CalmGram/NavigationGuard.swift` | Pure URL rules (what's allowed, blocked, or opened as an isolated reel) |
| `CalmGram/BrowserModel.swift` | Tabs, appearance, toasts, immersive viewer state, resuming media |
| `CalmGram/ContentView.swift` | Layout, floating tab bar, isolated reel sheet |
| `CalmGram/CalmGramApp.swift` | App entry point, audio session setup |
| `CalmGram/NotificationChecker.swift` | Background notification checker (switched off) |
| `CalmGram/Resources/calm.js` | Runs inside the page: masks reels, ends the feed, locks the reel pager, swipes between profile tabs, closes the chat keyboard, reports viewer state |
| `CalmGram/Resources/calm.css` | Hides Reels/Explore entry points, styles the end card |
| `CalmGramTests/` | Tests for `NavigationGuard` |
| `scripts/build-ipa.sh` | Builds an unsigned `build/CalmGram.ipa` for SideStore |
| `scripts/make-icon.swift` | Draws the app icon PNGs (macOS script) |

## Development

**Requirements:** a Mac with Xcode 26+. The deployment target is iOS 17.0 (iPhone only). There
are no third-party dependencies.

**Run:** open `CalmGram.xcodeproj`, pick a device or simulator, press **Run**. Debug builds
print `CALM…` log lines to the Xcode console and allow Safari's Web Inspector on the web views.

**Tests:** the tests in `CalmGramTests/CalmGramTests.swift` cover `NavigationGuard` and use
Swift Testing. At the time of writing `CalmGram.xcodeproj` does not list a test target, so add
one (a unit test bundle named `CalmGramTests` with `CalmGramTests/` as its folder) before
running them with **Product → Test**.

**Unsigned .ipa:** `scripts/build-ipa.sh` runs a Release `xcodebuild` for the `CalmGram` scheme
with code signing off, then zips the app into `build/CalmGram.ipa`. SideStore signs it on the
phone.

**App icon:** `scripts/make-icon.swift` draws the icon (a sun setting on a calm horizon) in
light, dark and tinted variants. Usage, from its header:
`swiftc scripts/make-icon.swift -o /tmp/mi && /tmp/mi CalmGram/Assets.xcassets/AppIcon.appiconset`

### When Instagram changes its site

Instagram's markup changes often, so most fixes are small and live in three places:

1. **`CalmGram/Resources/calm.css`**: selectors that hide Reels/Explore entry points and style
   the end card. Start here if a button or tab appears that should be gone.
2. **`CalmGram/Resources/calm.js`**: finds and masks reels, suggested and sponsored blocks, ends
   the feed, and handles the chat and viewer behavior. The file header lists the "rules of
   thumb" (mask items instead of removing them from the virtual feed; don't insert nodes into
   React-managed lists). Debug builds log what it sees, which helps to tune selectors.
3. **`CalmGram/NavigationGuard.swift`**: the URL rules. Update `reservedRoots` when Instagram adds
   a new top-level route, and keep the reel/explore part in sync with `calm.js`, which mirrors it.

Then run the app in a Debug build, check the feed, chat, a profile and a reel sent in chat, and
add a case to `CalmGramTests` if you changed a URL rule.

## Contributing

Issues and pull requests are welcome, especially fixes for when Instagram changes its site.
Please keep in mind the project's spirit: fewer ways to get stuck scrolling, not more. Note
that the license is noncommercial.

---

## License

[PolyForm Noncommercial 1.0.0](LICENSE): the source is public and you may use, change and
share it for any **noncommercial** purpose (personal use, study, hobby projects, research,
charities and the like). Selling it, or using it to make money, is not allowed.
