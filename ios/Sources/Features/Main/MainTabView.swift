import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case home
    case theater
    case mine

    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "首页"
        case .theater: return "剧场"
        case .mine: return "我的"
        }
    }
}

/// 使用系统原生 TabView：iOS 18+ 使用新 `Tab` API，在 iOS 26+ 自动获得系统 Liquid Glass 浮动 Tab Bar，
/// 不自定义尺寸/染色/背景；首页沉浸暗色时状态栏自动切浅色，其余页保持浅色。
struct MainTabView: View {
    let user: HGUser
    @State private var selection: MainTab = .home

    var body: some View {
        tabs
            .tint(.primary)
            .preferredColorScheme(selection == .home ? .dark : .light)
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selection) {
                Tab("首页", systemImage: "house", value: MainTab.home) {
                    HomeFeedView(isActive: selection == .home, userID: user.id)
                }
                Tab("剧场", systemImage: "square.grid.2x2", value: MainTab.theater) {
                    TheaterView()
                }
                Tab("我的", systemImage: "person", value: MainTab.mine) {
                    MineView(user: user)
                }
            }
        } else {
            TabView(selection: $selection) {
                HomeFeedView(isActive: selection == .home, userID: user.id)
                    .tabItem { Label("首页", systemImage: "house") }
                    .tag(MainTab.home)
                TheaterView()
                    .tabItem { Label("剧场", systemImage: "square.grid.2x2") }
                    .tag(MainTab.theater)
                MineView(user: user)
                    .tabItem { Label("我的", systemImage: "person") }
                    .tag(MainTab.mine)
            }
        }
    }
}
