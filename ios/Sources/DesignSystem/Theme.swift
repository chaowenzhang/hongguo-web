import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    static let hgBg = Color(hex: 0xFFF9F6)
    static let hgSurface = Color.white
    static let hgSurfaceSoft = Color(hex: 0xFFF3EE)
    static let hgLine = Color(hex: 0xF0E3DD)
    static let hgText = Color(hex: 0x1F1818)
    static let hgTextDim = Color(hex: 0x5F5452)
    static let hgMuted = Color(hex: 0x9B8D89)
    static let hgBrand = Color(hex: 0xFF4B3E)
    static let hgBrandDeep = Color(hex: 0xE5382A)
    static let hgBrand2 = Color(hex: 0xFF8A3D)
    static let hgGold = Color(hex: 0xFFD166)
    static let hgError = Color(hex: 0xE5484D)
    static let hgPlayerBg = Color(hex: 0x0C0A0B)

    static let hgBrandGradient = LinearGradient(
        colors: [Color(hex: 0xFF4B3E), Color(hex: 0xFF8A3D)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let hgWarmBg = LinearGradient(
        colors: [Color(hex: 0xFFF9F6), Color(hex: 0xFFF2EA)],
        startPoint: .top, endPoint: .bottom
    )
}

extension UIColor {
    static let hgBg = UIColor(red: 1.0, green: 0.976, blue: 0.965, alpha: 1)
    static let hgBrand = UIColor(red: 1.0, green: 0.294, blue: 0.243, alpha: 1)
}

enum Haptics {
    @MainActor static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium, intensity: CGFloat = 0.7) {
        let g = UIImpactFeedbackGenerator(style: style)
        g.prepare()
        g.impactOccurred(intensity: intensity)
    }

    @MainActor static func selection() {
        let g = UISelectionFeedbackGenerator()
        g.selectionChanged()
    }

    @MainActor static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}

/// 自定义按压反馈按钮样式
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// 卡片与基础控件样式
struct HgCardModifier: ViewModifier {
    var radius: CGFloat = 20
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.hgLine.opacity(0.75), lineWidth: 1)
            )
            .shadow(color: Color(hex: 0x9A4632).opacity(0.07), radius: 12, x: 0, y: 5)
    }
}

extension View {
    func hgCard(radius: CGFloat = 20, padding: CGFloat = 14) -> some View {
        modifier(HgCardModifier(radius: radius, padding: padding))
    }

    /// iOS 26+ 原生 Liquid Glass 胶囊；旧系统退回 ultraThinMaterial。
    @ViewBuilder
    func hgGlassCapsule(tint: Color? = nil, interactive: Bool = true, fallbackFill: Color = Color.white.opacity(0.82)) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(interactive), in: Capsule())
            } else {
                self.glassEffect(.regular.interactive(interactive), in: Capsule())
            }
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                .background(Capsule().fill(fallbackFill))
        }
    }

    @ViewBuilder
    func hgGlassCircle(diameter: CGFloat, tint: Color? = nil, interactive: Bool = true) -> some View {
        self
            .frame(width: diameter, height: diameter)
            .hgGlassCapsule(tint: tint, interactive: interactive, fallbackFill: Color.black.opacity(0.34))
    }
}

/// 红果风骨架屏闪烁块
struct ShimmerBlock: View {
    var cornerRadius: CGFloat = 12
    var height: CGFloat? = nil
    @State private var phase: CGFloat = -1

    init(cornerRadius: CGFloat = 12, height: CGFloat? = nil) {
        self.cornerRadius = cornerRadius
        self.height = height
    }
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(hex: 0xF4E6E0))
            .frame(height: height)
            .overlay(
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.65), .clear],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.7)
                    .offset(x: phase * geo.size.width * 1.4)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onAppear {
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    phase = 1.2
                }
            }
    }
}

/// 统一封面占位
struct CoverPlaceholder: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xFFE2D7), Color(hex: 0xFFD0C1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.hgBrand.opacity(0.55))
        }
    }
}
