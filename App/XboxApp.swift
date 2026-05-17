import SwiftUI

@main
struct XboxApp: App {
    @State private var session = AuthSessionModel()

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
        }
    }
}

private struct RootView: View {
    let session: AuthSessionModel

    var body: some View {
        Group {
            switch session.state {
            case .checking:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppBackground())
            case .signedOut, .signingIn:
                DeviceLoginView(session: session)
            case .signedIn:
                RootTabView()
            }
        }
        .task {
            await session.restore()
        }
    }
}

private struct RootTabView: View {
    var body: some View {
        ZStack {
            AppBackground()

            TabView {
                HomeView()
                    .tabItem {
                        Text("Home")
                    }

                LibraryView()
                    .tabItem {
                        Text("Library")
                    }

                SearchView()
                    .tabItem {
                        Image(systemName: "magnifyingglass")
                    }
            }
        }
    }
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(white: 0.18),
                    Color(white: 0.115)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.30, blue: 0.24).opacity(0.22),
                    Color(red: 0.18, green: 0.22, blue: 0.42).opacity(0.16),
                    Color(red: 0.34, green: 0.12, blue: 0.24).opacity(0.12),
                    .clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Rectangle()
                .fill(.regularMaterial)
                .opacity(0.38)
        }
        .ignoresSafeArea()
    }
}
