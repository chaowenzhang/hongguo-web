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
    var icon: String {
        switch self {
        case .home: return "house"
        case .theater: return "square.grid.2x2"
        case .mine: return "person"
        }
    }
    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .theater: return "square.grid.2x2.fill"
        case .mine: return "person.fill"
        }
    }
}

/// 使用系统原生 TabView：iOS 26+ 自动获得系统 Liquid Glass 底部 Tab Bar，
/// iOS 17–25 使用标准原生 Tab Bar；不自定义着色、不画品牌渐变，完全遵循 HIG。
struct MainTabView: View {
    let user: HGUser
    @State private var selection: MainTab = .home

    var body: some View {
        TabView(selection: $selection) {
            HomeFeedView(isActive: selection == .home)
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(MainTab.home)

            TheaterView()
                .tabItem { Label("剧场", systemImage: "square.grid.2x2.fill") }
                .tag(MainTab.theater)

            MineView(user: user)
                .tabItem { Label("我的", systemImage: "person.fill") }
                .tag(MainTab.mine)
        }
        .tint(.primary)
    }
}
