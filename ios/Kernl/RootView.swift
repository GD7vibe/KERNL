import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model = WebModel()

    private var paper: Color {
        colorScheme == .dark
            ? Color(red: 0.082, green: 0.067, blue: 0.165)
            : Color(red: 0.953, green: 0.925, blue: 0.984)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // The page colour fills the status band. The web view itself stays in the safe area,
            // so the header cannot slide under the notch even when the site reports no CSS inset.
            paper.ignoresSafeArea()
            WebShellView(model: model)
            if model.loading && !model.showSplash {
                ProgressView(value: min(max(model.progress, 0.05), 1))
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.137, green: 0.541, blue: 0.514))
                    .frame(height: 3)
                    .padding(.top, 1)
            }
            if model.showSplash {
                SplashView(error: model.loadError, retry: model.retry)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if model.isStaging {
                Text("Staging")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.106, green: 0.082, blue: 0.200))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.92), in: Capsule())
                    .padding(.bottom, 8)
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(model.pageIsDark.map { $0 ? .dark : .light })
        .animation(.easeOut(duration: 0.25), value: model.showSplash)
        .onOpenURL { url in
            if let page = AuthSessionCoordinator.shared.pageURL(from: url) {
                model.deliver(page)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                StoreCoordinator.shared.drainUnfinished()
            }
        }
    }
}
