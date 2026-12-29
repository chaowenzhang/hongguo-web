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

struct MainTabView: View {
    let user: HGUser
    @State private var selection: MainTab = .home

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch selection {
                case .home:
                    HomeFeedView()
                        .transition(.opacity)
                case .theater:
                    TheaterView()
                        .transition(.opacity)
                case .mine:
                    MineView(user: user)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            GlassTabBar(selection: $selection)
                .padding(.horizontal, 30)
                .padding(.bottom, 6)
        }
        .background(Color.hgBg.ignoresSafeArea())
    }
}

struct GlassTabBar: View {
    @Binding var selection: MainTab

    var body: some View {
        if #available(iOS 26.0, *) {
            ModernGlassTabBar(selection: $selection)
        } else {
            LegacyMaterialTabBar(selection: $selection)
        }
    }
}

@available(iOS 26.0, *)
private struct ModernGlassTabBar: View {
    @Binding var selection: MainTab
    @Namespace private var glassNS

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(MainTab.allCases) { tab in
                    let isSelected = selection == tab
                    Button {
                        guard selection != tab else { return }
                        Haptics.selection()
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
                            selection = tab
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isSelected ? tab.selectedIcon : tab.icon)
                                .font(.system(size: 17, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                            if isSelected {
                                Text(tab.title)
                                    .font(.system(size: 13, weight: .bold))
                                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.hgTextDim)
                        .padding(.horizontal, isSelected ? 17 : 15)
                        .frame(height: 46)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .glassEffect(
                        isSelected
                            ? Glass.regular.tint(Color.hgBrand.opacity(0.8)).interactive()
                            : Glass.regular.interactive(),
                        in: Capsule()
                    )
                    .glassEffectID(tab.rawValue, in: glassNS)
                }
            }
            .padding(5)
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: selection)
        .shadow(color: Color.black.opacity(0.1), radius: 16, x: 0, y: 8)
    }
}

private struct LegacyMaterialTabBar: View {
    @Binding var selection: MainTab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases) { tab in
                let isSelected = selection == tab
                Button {
                    guard selection != tab else { return }
                    Haptics.selection()
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
                        selection = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isSelected ? tab.selectedIcon : tab.icon)
                            .font(.system(size: 17, weight: .semibold))
                        if isSelected {
                            Text(tab.title).font(.system(size: 13, weight: .bold))
                        }
                    }
                    .foregroundStyle(isSelected ? Color.white : Color.hgTextDim)
                    .padding(.horizontal, isSelected ? 17 : 15)
                    .frame(height: 46)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Color.hgBrandGradient)
                                .matchedGeometryEffect(id: "tab-selection", in: ns)
                                .shadow(color: Color.hgBrand.opacity(0.32), radius: 10, x: 0, y: 5)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.5), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.12), radius: 18, x: 0, y: 8)
    }
}
