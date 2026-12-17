import SwiftUI

@main
struct KumApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "he_IL"))
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .top) {
            if model.settings.onboarded {
                HomeView()
            } else {
                OnboardingView()
            }

            if let toast = model.toast {
                ToastView(toast: toast)
                    .padding(.top, Theme.Space.s)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { withAnimation(Theme.ease) { model.toast = nil } }
                    .task(id: toast.id) {
                        try? await Task.sleep(nanoseconds: toast.tone == .error ? 6_000_000_000 : 3_500_000_000)
                        withAnimation(Theme.ease) { if model.toast?.id == toast.id { model.toast = nil } }
                    }
                    .zIndex(10)
            }
        }
        .animation(Theme.ease, value: model.toast)
        .fullScreenCover(item: $model.activeSession) { session in
            WakeView(session: session)
                .environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "he_IL"))
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}
