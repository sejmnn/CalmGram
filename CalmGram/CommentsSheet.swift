import SwiftUI

struct CommentsItem: Identifiable, Equatable {
    let id: String
    var url: URL { NavigationGuard.commentsURL(id: id) }
}

/// Comments slide up over the dimmed post, like in the real app, instead of
/// Instagram's separate web page. The list itself is still instagram.com.
struct CommentsSheet: View {
    let item: CommentsItem
    let model: BrowserModel

    /// Sheets are a touch lighter than the page (measured in the real app).
    static func background(dark: Bool) -> UIColor {
        dark ? UIColor(red: 23 / 255, green: 25 / 255, blue: 29 / 255, alpha: 1) : .white
    }

    private var background: Color { Color(uiColor: Self.background(dark: model.effectiveDark)) }

    var body: some View {
        VStack(spacing: 0) {
            Text("Komentáře")
                .font(.system(size: 16, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.top, 26)
                .padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
            CalmWebView(mode: .comments(id: item.id), model: model)
                .overlay {
                    if !model.commentsReady {
                        CommentsSkeleton()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(background)
                            .transition(.opacity)
                    }
                }
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .animation(.easeOut(duration: 0.2), value: model.commentsReady)
        .overlay(alignment: .top) { ToastView(text: model.toastText).padding(.top, 50) }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .presentationBackground(background)
        .preferredColorScheme(model.appearance.scheme)
    }
}

/// Grey rows in the shape of comments until the real ones are there.
private struct CommentsSkeleton: View {
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(0..<8, id: \.self) { i in
                HStack(alignment: .top, spacing: 12) {
                    Circle().frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().frame(width: 110, height: 10)
                        Capsule().frame(width: [230, 170, 250, 140][i % 4], height: 10)
                    }
                    .padding(.top, 3)
                }
            }
        }
        .foregroundStyle(Color.primary.opacity(0.09))
        .opacity(dim ? 0.5 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.top, 14)
        .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
        .accessibilityLabel("Načítám komentáře")
    }
}
