import SwiftUI
import WebKit
import AVFoundation
import Combine

struct ContentView: View {
    @State private var model = BrowserModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                // Every visited tab stays alive underneath: switching is instant.
                ForEach(AppTab.allCases) { tab in
                    if model.loadedTabs.contains(tab) {
                        CalmWebView(mode: .tab(tab), model: model)
                            .overlay {
                                // Native loading screen instead of a white page.
                                if model.failedTabs.contains(tab) {
                                    OfflineView(background: model.pageBackground) { model.retry(tab) }
                                } else if !model.readyTabs.contains(tab) {
                                    LoadingView(background: model.pageBackground, snapshot: model.snapshots[tab])
                                }
                                if tab == .search {
                                    // Covers the borrowed page at once, fades away when the new one is there.
                                    ZStack {
                                        Color(uiColor: model.pageBackground)
                                        ProgressView()
                                    }
                                    .opacity(model.detourLoading ? 1 : 0)
                                    .animation(model.detourLoading ? nil : .easeOut(duration: 0.2), value: model.detourLoading)
                                    .allowsHitTesting(false)
                                }
                            }
                            .opacity(model.selectedTab == tab || (model.peeking && model.shownTab == tab) ? 1 : 0)
                            .zIndex(model.selectedTab == tab ? 1 : 0)
                            .animation(nil, value: model.selectedTab)
                            .offset(x: model.selectedTab == tab ? model.peelOffset : 0)
                            .allowsHitTesting(model.selectedTab == tab)
                            .accessibilityHidden(model.selectedTab != tab)
                    }
                }
            }
            // Between two accounts there is no page at all.
            .overlay { if model.switching { LoadingView(background: model.pageBackground) } }
            // A new account = new web views with that account's cookies.
            .id(model.session)
            // Content runs under the floating bar (calm.css pads the page for it).
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay(alignment: .top) { ToastView(text: model.toastText) }
            .animation(.spring(duration: 0.3), value: model.toastText)
            .overlay(alignment: .top) {
                Color.clear.frame(height: 0)
                    .background(Color.black.opacity(model.dimmed ? 0.6 : 0), ignoresSafeAreaEdges: .top)
                    .animation(.easeOut(duration: 0.25), value: model.dimmed)
                    .allowsHitTesting(false)
            }

            if model.showsTabBar && !model.immersive {
                TabBar(model: model)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
        }
        .background(model.immersive ? Color.black : Color(uiColor: model.pageBackground))
        .animation(.easeInOut(duration: 0.25), value: model.immersive)
        // Status bar stays, just light on the black of a viewer.
        .preferredColorScheme(model.immersive ? .dark : model.appearance.scheme)
        .animation(.easeOut(duration: 0.2), value: model.showsTabBar)
        // The keyboard covers the tab bar instead of pushing it up.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(item: $model.reel, onDismiss: {
            model.resumeVisible()
        }) { item in
            ReelSheet(item: item, model: model)
        }
        .sheet(item: $model.comments) { item in
            CommentsSheet(item: item, model: model)
        }
        .onChange(of: model.reel) { _, reel in
            // The reel sheet is the only thing playing while it is open.
            if reel != nil { model.pauseTabs() }
        }
        // The system switched light/dark (only matters with "Podle systému").
        .onChange(of: colorScheme) { _, _ in model.applyAppearance() }
        .onAppear {
            model.watchVolumeButtons()
        }
        // Back in the app: sound and video must work again (iOS may have
        // paused the audio session while we were away).
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.resumeMedia()
                model.retryFailedTabs()
            case .inactive:
                model.markPlaying() // by .background iOS has often paused it already
                model.saveSnapshot(of: model.selectedTab)
            case .background:
                model.pauseEverything()
                model.soundOff()
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { model.resumeMedia() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            model.audioRouteChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: .calmOpenNotification)) { note in
            if let thread = note.userInfo?["thread"] as? String, !thread.isEmpty,
               let url = URL(string: "https://www.instagram.com/direct/t/\(thread)/") {
                model.open(url, in: .messages)
            } else if note.userInfo?["dm"] != nil {
                model.open(URL(string: "https://www.instagram.com/direct/inbox/"), in: .messages)
            } else if note.userInfo?["activity"] != nil,
                      let url = URL(string: "https://www.instagram.com/accounts/activity/") {
                model.open(url, in: .home)
            }
        }
        .task(id: model.session) {
            #if DEBUG
            // Lets a test run start on a given tab: CALM_START_TAB=profile
            if let raw = ProcessInfo.processInfo.environment["CALM_START_TAB"], let tab = AppTab(rawValue: raw) {
                model.select(tab)
            }
            #endif
        }
    }
}

/// The first page of a tab didn't load (offline).
struct OfflineView: View {
    let background: UIColor
    let retry: () -> Void

    var body: some View {
        ZStack {
            Color(uiColor: background)
            VStack(spacing: 14) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Nepodařilo se načíst")
                    .font(.headline)
                Text("Zkontroluj připojení k internetu.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Zkusit znovu", action: retry)
                    .buttonStyle(.bordered)
            }
        }
    }
}

struct LoadingView: View {
    var background: UIColor = .systemBackground
    /// The tab as it looked last time: shown while the page loads.
    var snapshot: UIImage? = nil

    var body: some View {
        ZStack {
            Color(uiColor: background)
            if let snapshot {
                Image(uiImage: snapshot)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
                VStack {
                    ProgressView()
                        .padding(10)
                        .glassBackgroundIfAvailable()
                        .padding(.top, 70)
                    Spacer()
                }
            } else {
                ProgressView()
            }
        }
        .transition(.opacity.animation(.easeOut(duration: 0.25)))
    }
}

private extension View {
    @ViewBuilder func glassBackgroundIfAvailable() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: .circle)
        } else {
            self.background(.ultraThinMaterial, in: Circle())
        }
    }
}

/// Floating tab bar: Liquid Glass on iOS 26+, frosted material before.
struct TabBar: View {
    let model: BrowserModel
    @Namespace private var selection
    @State private var removing: BrowserModel.Account?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                let selected = model.shownTab == tab
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) { model.select(tab) }
                } label: {
                    Group {
                        if tab == .profile, let avatar = model.avatar {
                            Image(uiImage: avatar)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 26, height: 26)
                                .clipShape(Circle())
                                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.15),
                                                               lineWidth: selected ? 1.5 : 0.5))
                        } else {
                            Image(systemName: tab.icon(selected: selected))
                                .font(.system(size: 21, weight: selected ? .semibold : .regular))
                                .symbolEffect(.bounce.down, value: selected)
                        }
                    }
                        .frame(width: 64, height: 46)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color.primary.opacity(0.09))
                                    .matchedGeometryEffect(id: "selected", in: selection)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    // Long-press the profile tab: accounts and appearance.
                    if tab == .profile {
                        Section("Účty") {
                            ForEach(model.accounts) { account in
                                Button {
                                    model.switchAccount(to: account.id)
                                } label: {
                                    if account.id == model.currentAccountID {
                                        Label(account.title, systemImage: "checkmark")
                                    } else {
                                        Text(account.title)
                                    }
                                }
                            }
                            Button {
                                model.addAccount()
                            } label: {
                                Label("Přidat účet", systemImage: "person.badge.plus")
                            }
                            let others = model.accounts.filter { $0.id != model.currentAccountID }
                            if !others.isEmpty {
                                Menu {
                                    ForEach(others) { account in
                                        Button(role: .destructive) {
                                            // Nothing to lose on an entry nobody logged in to.
                                            if account.username == nil { model.removeAccount(account.id) } else { removing = account }
                                        } label: {
                                            Text(account.title)
                                        }
                                    }
                                } label: {
                                    Label("Odebrat účet", systemImage: "person.badge.minus")
                                }
                            }
                        }
                        Section {
                            Picker("Vzhled", selection: Binding(get: { model.appearance }, set: { model.appearance = $0 })) {
                                ForEach(Appearance.allCases) { a in
                                    Label(a.title, systemImage: a.icon).tag(a)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                }
                .sensoryFeedback(.selection, trigger: selected)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(5)
        .modifier(GlassCapsule())
        .alert("Odebrat účet \(removing?.title ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { account in
            Button("Odebrat", role: .destructive) { model.removeAccount(account.id) }
            Button("Zrušit", role: .cancel) {}
        } message: { _ in
            Text("Na tomhle telefonu se budeš muset znovu přihlásit. Účet na Instagramu zůstane.")
        }
        .padding(.bottom, 4)
    }
}

private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.15), radius: 14, y: 5)
        }
    }
}

/// One reel, nothing around it: no swiping to the next one, no links out.
struct ReelSheet: View {
    let item: ReelItem
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CalmWebView(mode: .reel(id: item.id), model: model)
            .background(Color(uiColor: model.pageBackground))
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 36, height: 36)
                            .background(.thinMaterial, in: Circle())
                    }
                    .tint(.primary)
                    .accessibilityLabel("Zavřít reel")
                    Spacer()
                    Text("Reel").font(.headline)
                    Spacer()
                    Color.clear.frame(width: 36, height: 36)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(uiColor: model.pageBackground))
            }
            .overlay(alignment: .top) { ToastView(text: model.toastText).padding(.top, 50) }
            .animation(.spring(duration: 0.3), value: model.toastText)
    }
}

#Preview {
    ContentView()
}
