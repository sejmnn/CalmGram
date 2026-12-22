import SwiftUI
import WebKit
import AVFoundation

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
                                if !model.readyTabs.contains(tab) {
                                    LoadingView(background: model.pageBackground, snapshot: model.snapshots[tab])
                                }
                            }
                            .opacity(model.selectedTab == tab ? 1 : 0)
                            .allowsHitTesting(model.selectedTab == tab)
                    }
                }
            }
            // A new account = new web views with that account's cookies.
            .id(model.session)
            // Content runs under the floating bar (calm.css pads the page for it).
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay(alignment: .top) { ToastView(text: model.toastText) }
            .animation(.spring(duration: 0.3), value: model.toastText)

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
            // Back from the reel: let the current tab play again.
            model.webViews[model.selectedTab]?.setAllMediaPlaybackSuspended(false)
        }) { item in
            ReelSheet(item: item, model: model)
        }
        .onChange(of: model.reel) { _, reel in
            // The reel sheet is the only thing playing while it is open.
            if reel != nil { model.webViews.values.forEach { $0.pauseAllMediaPlayback() } }
        }
        // The system switched light/dark (only matters with "Podle systému").
        .onChange(of: colorScheme) { _, _ in model.applyAppearance() }
        .onAppear { model.watchVolumeButtons() }
        // Back in the app: sound and video must work again (iOS may have
        // paused the audio session while we were away).
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.resumeMedia()
            case .inactive: model.saveSnapshots()
            case .background:
                model.webViews.values.forEach { $0.pauseAllMediaPlayback() }
                model.soundOff()
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { model.resumeMedia() }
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
            // Warm up chat in the background once the feed has had a head start.
            try? await Task.sleep(for: .seconds(3))
            model.loadedTabs.insert(.messages)
            // Then the other tabs, so their first open is instant too.
            try? await Task.sleep(for: .seconds(4))
            model.loadedTabs.insert(.profile)
            try? await Task.sleep(for: .seconds(3))
            model.loadedTabs.insert(.search)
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
                VStack(spacing: 14) {
                    Image(systemName: "leaf")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.secondary)
                    ProgressView()
                }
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

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                let selected = model.selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) { model.select(tab) }
                } label: {
                    Image(systemName: tab.icon(selected: selected))
                        .font(.system(size: 21, weight: selected ? .semibold : .regular))
                        .symbolEffect(.bounce.down, value: selected)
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
                    // Long-press the profile tab: appearance.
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
                                            model.removeAccount(account.id)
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
