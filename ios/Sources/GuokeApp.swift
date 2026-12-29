import SwiftUI
import UIKit

@main
struct GuokeApp: App {
    @State private var session: SessionStore
    @State private var library: UserLibraryStore
    @State private var downloads: DownloadTasksStore

    @MainActor
    init() {
        _session = State(initialValue: SessionStore.shared)
        _library = State(initialValue: UserLibraryStore())
        _downloads = State(initialValue: DownloadTasksStore())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(library)
                .environment(downloads)
                .preferredColorScheme(.light)
                .tint(Color.hgBrand)
        }
    }
}

struct RootView: View {
    @Environment(SessionStore.self) private var session
    @State private var didBootstrap = false

    var body: some View {
        ZStack {
            Color.hgBg.ignoresSafeArea()
            switch session.state {
            case .checking:
                splash
            case .loggedOut:
                LoginView()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            case .loggedIn:
                if session.requiresCredentialSetup, let user = session.user {
                    SetupView(user: user)
                        .transition(.opacity)
                } else if let user = session.user {
                    MainTabView(user: user)
                        .transition(.opacity)
                } else {
                    splash
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: session.state)
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await session.bootstrap()
        }
    }

    private var splash: some View {
        VStack(spacing: 16) {
            BrandMark(size: 64)
            BrandTitle(size: 25)
            ProgressView().tint(Color.hgBrand).padding(.top, 6)
        }
    }
}

struct BrandMark: View {
    var size: CGFloat = 34
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
            .fill(Color.hgBrandGradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.03)
            )
            .shadow(color: Color.hgBrand.opacity(0.3), radius: size * 0.22, x: 0, y: size * 0.14)
    }
}

struct BrandTitle: View {
    var size: CGFloat = 20
    var body: some View {
        Text("果壳剧场")
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .foregroundStyle(
                LinearGradient(colors: [Color(hex: 0xFF3B2F), Color(hex: 0xFF7A3D)], startPoint: .leading, endPoint: .trailing)
            )
    }
}
