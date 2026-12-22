# CalmGram

A personal iOS app that wraps the Instagram **mobile website** and strips out the addictive parts.
Your feed, stories, chats and profiles — without Reels, Explore or endless scrolling.

> Unofficial. Not affiliated with, endorsed by or connected to Instagram or Meta.
> It uses no private API: it simply shows instagram.com in a web view and hides parts of the page.

## What it does

- **Feed: only people you follow** (the *Following* feed), newest first, and it **ends**:
  after posts from the last 3 days (or Instagram's "You're all caught up") you get a
  "Nothing else here 👋" card and the page stops loading more.
- **No Reels.** The Reels tab, Explore grid, suggested posts and ads are hidden; reels in the
  feed are replaced by a small "Reel hidden" placeholder; `/reels`, `/explore` and profile
  Reels tabs are blocked.
- **One exception:** a reel a friend sends you in a chat opens and plays — but you can't swipe
  on to other reels.
- **Stories, Notes, chat** (photos, videos, voice messages, reactions), **search for accounts**,
  any **profile** with posts, highlights and tagged posts, **account switching**.
- **Dark mode:** follows the system, or long‑press the profile tab to pick Light or Dark.
- **Quick account switching:** long‑press the profile tab to switch between saved accounts
  without logging in again (each account's login is kept in the iPhone Keychain).
- **Volume up = sound on:** videos start muted; press the volume button and the playing
  video unmutes (and later ones too, until you leave the app).
- Native shell: a floating Liquid Glass tab bar (iOS 26+), four tabs that stay loaded so
  switching is instant, flash‑free swipe‑back, no web "open the app" banners.
- App‑like details: smooth pull‑to‑refresh, swipe between profile tabs with loading
  placeholders, the last screen shows instantly at launch, swipe down above the keyboard
  to close it in a chat, no text selection on long‑press.

### Limits
- View‑once photos/videos and calls are not available on the Instagram website, so not here either.
- No push notifications: Instagram only pushes to its own app. (A background checker exists in
  `NotificationChecker.swift`, but it's switched off.)
- Instagram changes its website often; the CSS/JS in `CalmGram/Resources` may need tweaks.

## How it works

| File | Role |
| --- | --- |
| `CalmGram/CalmWebView.swift` | `WKWebView` wrapper: injects the scripts, guards navigation, swipe‑back, media control |
| `CalmGram/NavigationGuard.swift` | Pure URL rules (what's allowed, blocked, or opened as an isolated reel) |
| `CalmGram/BrowserModel.swift` | Tabs, toasts, immersive viewer state |
| `CalmGram/ContentView.swift` | Layout, floating tab bar, isolated reel sheet |
| `CalmGram/Resources/calm.js` | Runs inside the page: masks reels, ends the feed, locks the reel pager, reports viewer state |
| `CalmGram/Resources/calm.css` | Hides Reels/Explore entry points, styles the end card |
| `CalmGramTests/` | Tests for `NavigationGuard` |

## Install with SideStore (no Mac needed after setup)

[SideStore](https://sidestore.io) installs and refreshes sideloaded apps right on the iPhone,
with your own free Apple ID. CalmGram is published as an unsigned `.ipa`; SideStore signs it.

1. **Set up SideStore once.** Follow the official guide at
   [docs.sidestore.io](https://docs.sidestore.io). The usual route today is
   [iLoader](https://github.com/nab138/iloader) on a Mac or Windows PC: connect the iPhone by
   USB, sign in with your Apple ID, and let it install SideStore and its pairing file.
   You also need the VPN app the guide names (LocalDevVPN at the time of writing). SideStore
   uses it to talk to the phone itself.
2. **Turn on Developer Mode** on the iPhone (*Settings → Privacy & Security → Developer Mode*)
   if iOS asks for it, and restart.
3. **Download `CalmGram.ipa`** from the
   [latest release](https://github.com/sejmnn/CalmGram/releases/latest) on the iPhone
   (Safari saves it to *Files → Downloads*).
4. **Install it:** turn the VPN on, open SideStore → *My Apps* → **+** → pick `CalmGram.ipa`.
5. Open CalmGram and log in to Instagram.

**Keep it alive:** apps signed with a free Apple ID expire after 7 days. Open SideStore
(VPN on) and tap *Refresh All* before then. SideStore can also refresh in the background.
A free Apple ID allows 3 sideloaded apps at once (SideStore counts as one).

**Updates:** download the new `.ipa` from Releases and install it over the old one in
SideStore. Your login stays.

### Build the .ipa yourself

```sh
scripts/build-ipa.sh      # -> build/CalmGram.ipa (unsigned)
```

## Build & install from Xcode

Requirements: Xcode 26+, an iPhone on iOS 17+ (built and tested on iOS 27).

1. Open `CalmGram.xcodeproj`.
2. *Signing & Capabilities* → pick your team (a free Apple ID works) and change the bundle
   identifier to something of your own.
3. Pick your iPhone and press **Run**. On the phone: *Settings → Privacy & Security → Developer
   Mode*, and trust the developer certificate under *General → VPN & Device Management*.
4. Log in to Instagram inside the app.

With a free Apple ID the app has to be re‑run from Xcode every 7 days.

## License

[PolyForm Noncommercial 1.0.0](LICENSE): the source is public and you may use, change and
share it for any **noncommercial** purpose (personal use, study, hobby projects, research,
charities and the like). Selling it, or using it to make money, is not allowed.
