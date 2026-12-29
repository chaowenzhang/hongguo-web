import AVFoundation
import Foundation
import SwiftUI
import UIKit

/// 原生播放器页面：黑底沉浸、自定义控制栏、选集抽屉、倍速菜单与长按倍速 HUD。
@MainActor
public struct PlayerScreen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var model: PlayerViewModel
    @State private var controlsVisible = true
    @State private var controlsHideTask: Task<Void, Never>?
    @State private var showEpisodes = false
    @State private var showSpeedMenu = false
    @State private var scrubbingFraction: Double?

    private let onClose: () -> Void

    /// 创建原生播放器页面。
    ///
    /// - Parameters:
    ///   - items: 剧集列表。
    ///   - startIndex: 起始集索引。
    ///   - onClose: 点击返回时调用。
    ///   - onEpisodeChange: 切集后回调新的集索引。
    public init(
        items: [PlaybackItem],
        startIndex: Int,
        onClose: @escaping () -> Void,
        onEpisodeChange: ((Int) -> Void)? = nil
    ) {
        self.onClose = onClose
        let viewModel = PlayerViewModel(items: items, startIndex: startIndex)
        viewModel.onEpisodeChange = onEpisodeChange
        _model = State(initialValue: viewModel)
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerLayerView(
                player: model.player,
                onTouchBegan: {
                    model.gestureBegan()
                },
                onHoldRecognized: {
                    model.gestureHoldRecognized()
                    hideControls()
                },
                onTouchDragged: { translation in
                    model.gestureDragged(translation: translation)
                },
                onTouchEnded: {
                    model.gestureEnded()
                },
                onTouchCancelled: {
                    model.gestureCancelled()
                },
                onSingleTap: {
                    toggleControls()
                },
                onDoubleTap: {
                    PlayerHaptics.medium()
                    model.togglePlayPause()
                    showControls(autoHide: model.isPlaying)
                }
            )
            .ignoresSafeArea()

            scrims
            centerOverlay
            hudOverlay
            chromeOverlay

            if let error = model.errorMessage {
                errorOverlay(error)
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
        .sheet(isPresented: $showEpisodes) {
            EpisodeSheet(
                items: model.items,
                currentIndex: model.currentIndex,
                onSelect: { index in
                    model.selectEpisode(at: index)
                }
            )
        }
        .task { @MainActor in
            self.model.start()
            self.showControls(autoHide: true)
        }
        .onDisappear {
            controlsHideTask?.cancel()
            controlsHideTask = nil
            model.teardown()
        }
        .onChange(of: model.isPlaying) { _, playing in
            if playing {
                if controlsVisible {
                    showControls(autoHide: true)
                }
            } else {
                showControls(autoHide: false)
            }
        }
        .onChange(of: model.currentIndex) { _, _ in
            showSpeedMenu = false
            scrubbingFraction = nil
            showControls(autoHide: model.isPlaying)
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var scrims: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.72), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)
            Spacer(minLength: 0)
            LinearGradient(
                colors: [.clear, .black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 270)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .opacity(controlsVisible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controlsVisible)
    }

    @ViewBuilder
    private var centerOverlay: some View {
        if model.isBuffering {
            VStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.25)
                Text("加载中…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.8)
            )
            .allowsHitTesting(false)
            .transition(.opacity)
        } else if controlsVisible || !model.isPlaying {
            Button {
                PlayerHaptics.medium()
                model.togglePlayPause()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 68, height: 68)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }

    @ViewBuilder
    private var hudOverlay: some View {
        ZStack {
            if let hud = model.hud {
                PlayerHUDView(hud: hud)
                    .padding(.horizontal, 20)
                    .offset(y: verticalSizeClass == .compact ? -36 : -78)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18), value: model.hud)
    }

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            bottomBar
        }
        .opacity(controlsVisible ? 1 : 0)
        .allowsHitTesting(controlsVisible)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            PlayerCircleButton(icon: "chevron.left", size: 42, iconSize: 16) {
                PlayerHaptics.light()
                model.pause()
                onClose()
            }
            .accessibilityLabel("返回")

            VStack(alignment: .leading, spacing: 3) {
                Text(model.currentItem?.title ?? "正在播放")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(episodeSubtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            .allowsHitTesting(false)

            Spacer(minLength: 8)

            PlayerCircleButton(
                icon: verticalSizeClass == .compact
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                size: 42,
                iconSize: 15
            ) {
                PlayerHaptics.light()
                toggleOrientation()
            }
            .accessibilityLabel(verticalSizeClass == .compact ? "竖屏播放" : "横屏播放")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                PlayerProgressSlider(
                    progress: model.progress,
                    buffered: model.bufferedProgress,
                    scrubbingFraction: $scrubbingFraction,
                    onSeek: { fraction in
                        model.seek(toProgress: fraction)
                    }
                )
                .frame(height: 28)

                HStack {
                    Text(formatTime(displayedTime))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    Text(formatTime(model.durationSeconds))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
                .allowsHitTesting(false)
            }

            HStack(spacing: 8) {
                PlayerChipButton(icon: "list.bullet", title: "选集") {
                    PlayerHaptics.light()
                    showSpeedMenu = false
                    showEpisodes = true
                }
                .accessibilityLabel("选择集数")

                Spacer(minLength: 4)

                PlayerChipButton(
                    icon: "forward.end.fill",
                    title: "下集",
                    isDisabled: !model.hasNextEpisode
                ) {
                    PlayerHaptics.light()
                    model.playNext()
                }
                .accessibilityLabel("下一集")

                PlayerChipButton(
                    icon: "repeat",
                    title: model.autoNextEnabled ? "连播 开" : "连播 关",
                    isActive: model.autoNextEnabled,
                    activeColor: PlayerTheme.gold
                ) {
                    PlayerHaptics.light()
                    model.autoNextEnabled.toggle()
                    showControls(autoHide: model.isPlaying)
                }
                .accessibilityLabel(model.autoNextEnabled ? "关闭自动连播" : "开启自动连播")

                PlayerChipButton(
                    icon: model.isLocked ? "lock.fill" : nil,
                    title: speedButtonTitle,
                    isActive: model.isLocked || abs(model.baseRate - 1.0) > 0.001,
                    activeColor: PlayerTheme.gold
                ) {
                    PlayerHaptics.light()
                    toggleSpeedMenu()
                }
                .accessibilityLabel("倍速 \(PlayerViewModel.formatRate(model.effectiveRate))")
            }
            .overlay(alignment: .bottomTrailing) {
                if showSpeedMenu {
                    SpeedMenuView(
                        selectedRate: model.baseRate,
                        onSelect: { rate in
                            PlayerHaptics.light()
                            model.setBaseRate(rate)
                            showSpeedMenu = false
                            showControls(autoHide: model.isPlaying)
                        }
                    )
                    .offset(y: -54)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing))
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(PlayerTheme.gold)
            Text("播放失败")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Button {
                PlayerHaptics.light()
                model.retry()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                    Text("重试")
                        .font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: 40)
                .background(PlayerTheme.accent, in: Capsule())
            }
            .buttonStyle(PlayerPressStyle())
        }
        .padding(22)
        .frame(maxWidth: 300)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    // MARK: - Helpers

    private var episodeSubtitle: String {
        var parts = ["第 \(model.currentIndex + 1) 集"]
        if model.items.count > 1 {
            parts.append("共 \(model.items.count) 集")
        }
        if let subtitle = model.currentItem?.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty {
            parts.append(subtitle)
        }
        return parts.joined(separator: " · ")
    }

    private var speedButtonTitle: String {
        if model.isLocked {
            return PlayerViewModel.formatRate(SpeedGestureState.boostRateMultiplier)
        }
        if abs(model.baseRate - 1.0) < 0.001 {
            return "倍速"
        }
        return PlayerViewModel.formatRate(model.baseRate)
    }

    private var displayedTime: Double {
        if let fraction = scrubbingFraction, model.durationSeconds > 0 {
            return fraction * model.durationSeconds
        }
        return model.currentTime
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func toggleControls() {
        if controlsVisible {
            hideControls()
        } else {
            PlayerHaptics.light()
            showControls(autoHide: model.isPlaying)
        }
    }

    private func showControls(autoHide: Bool) {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            controlsVisible = true
        }
        if autoHide && model.isPlaying && !showEpisodes && !showSpeedMenu {
            controlsHideTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_200_000_000)
                guard !Task.isCancelled else { return }
                self.hideControls()
            }
        }
    }

    private func hideControls() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        showSpeedMenu = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            controlsVisible = false
        }
    }

    private func toggleSpeedMenu() {
        showSpeedMenu.toggle()
        showControls(autoHide: false)
        if showSpeedMenu {
            controlsHideTask?.cancel()
            controlsHideTask = nil
        } else {
            showControls(autoHide: model.isPlaying)
        }
    }

    private func toggleOrientation() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        let isLandscape = scene.interfaceOrientation.isLandscape
        let mask: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene.windows.first?.rootViewController {
            root.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

// MARK: - HUD

private struct PlayerHUDView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hud: PlayerHUDContent

    private var isLockedStyle: Bool {
        hud.kind == .locked || hud.kind == .unlocking
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(isLockedStyle ? PlayerTheme.gold.opacity(0.2) : PlayerTheme.accent.opacity(0.28))
                    Image(systemName: hud.icon)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(isLockedStyle ? PlayerTheme.gold : Color.white)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(hud.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(hud.hint)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if hud.showsProgress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.16))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [PlayerTheme.gold, PlayerTheme.accent],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(0, geometry.size.width * min(max(hud.progress, 0), 1)))
                    }
                }
                .frame(width: 176, height: 5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hud.progress)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minWidth: 212, maxWidth: 290)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.38), radius: 22, y: 10)
    }
}

// MARK: - Controls

private struct PlayerProgressSlider: View {
    let progress: Double
    let buffered: Double
    @Binding var scrubbingFraction: Double?
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let isDragging = scrubbingFraction != nil
            let value = min(max(scrubbingFraction ?? progress, 0), 1)
            let bufferValue = min(max(buffered, 0), 1)
            let thumbSize: CGFloat = isDragging ? 16 : 12

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(height: 4)
                Capsule()
                    .fill(.white.opacity(0.32))
                    .frame(width: width * bufferValue, height: 4)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [PlayerTheme.accent, PlayerTheme.gold],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: width * value, height: 4)
                Circle()
                    .fill(.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .offset(x: min(max(width * value - thumbSize / 2, 0), max(width - thumbSize, 0)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if scrubbingFraction == nil {
                            PlayerHaptics.light()
                        }
                        scrubbingFraction = min(max(drag.location.x / width, 0), 1)
                    }
                    .onEnded { drag in
                        let fraction = min(max(drag.location.x / width, 0), 1)
                        scrubbingFraction = nil
                        onSeek(fraction)
                        PlayerHaptics.light()
                    }
            )
            .animation(.spring(duration: 0.2, bounce: 0.2), value: isDragging)
            .accessibilityElement()
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(Int(value * 100))%")
        }
    }
}

private struct SpeedMenuView: View {
    let selectedRate: Double
    let onSelect: (Double) -> Void

    private let rates: [Double] = [1.0, 1.25, 1.5, 2.0]

    var body: some View {
        VStack(spacing: 2) {
            ForEach(rates, id: \.self) { rate in
                let isSelected = abs(rate - selectedRate) < 0.001
                Button {
                    onSelect(rate)
                } label: {
                    HStack(spacing: 8) {
                        Text(PlayerViewModel.formatRate(rate))
                            .font(.system(size: 13.5, weight: isSelected ? .bold : .semibold).monospacedDigit())
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                        }
                    }
                    .foregroundStyle(isSelected ? PlayerTheme.gold : Color.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(width: 124, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.12) : Color.clear)
                    )
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityLabel("\(PlayerViewModel.formatRate(rate)) 倍速")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
    }
}

private struct PlayerChipButton: View {
    let icon: String?
    let title: String
    let isActive: Bool
    let activeColor: Color
    let isDisabled: Bool
    let action: () -> Void

    init(
        icon: String? = nil,
        title: String,
        isActive: Bool = false,
        activeColor: Color = PlayerTheme.gold,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.title = title
        self.isActive = isActive
        self.activeColor = activeColor
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? activeColor : Color.white.opacity(isDisabled ? 0.35 : 0.92))
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isActive ? activeColor.opacity(0.35) : Color.white.opacity(0.12),
                        lineWidth: 0.8
                    )
            )
        }
        .buttonStyle(PlayerPressStyle())
        .disabled(isDisabled)
    }
}

private struct PlayerCircleButton: View {
    let icon: String
    let size: CGFloat
    let iconSize: CGFloat
    let action: () -> Void

    init(icon: String, size: CGFloat = 42, iconSize: CGFloat = 16, action: @escaping () -> Void) {
        self.icon = icon
        self.size = size
        self.iconSize = iconSize
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(PlayerPressStyle())
    }
}

private struct PlayerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PlayerPressBody(configuration: configuration)
    }
}

private struct PlayerPressBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(
                reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.25),
                value: configuration.isPressed
            )
    }
}

// MARK: - Episode sheet

private struct EpisodeSheet: View {
    let items: [PlaybackItem]
    let currentIndex: Int
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    var body: some View {
        ZStack {
            PlayerTheme.sheetBackground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("选集")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                        Text("第 \(currentIndex + 1) 集 / 共 \(items.count) 集")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    Spacer()
                    Button {
                        PlayerHaptics.light()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(PlayerPressStyle())
                    .accessibilityLabel("关闭选集")
                }

                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(Array(items.indices), id: \.self) { index in
                            let item = items[index]
                            let isCurrent = index == currentIndex
                            Button {
                                PlayerHaptics.light()
                                onSelect(index)
                                dismiss()
                            } label: {
                                Text("\(index + 1)")
                                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.82))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(
                                                isCurrent
                                                    ? AnyShapeStyle(
                                                        LinearGradient(
                                                            colors: [PlayerTheme.accent, PlayerTheme.gold],
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        )
                                                    )
                                                    : AnyShapeStyle(Color.white.opacity(0.07))
                                            )
                                    }
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(
                                                isCurrent ? Color.white.opacity(0.25) : Color.white.opacity(0.06),
                                                lineWidth: 0.8
                                            )
                                    )
                            }
                            .buttonStyle(PlayerPressStyle())
                            .accessibilityLabel(episodeAccessibilityLabel(index: index, item: item, isCurrent: isCurrent))
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.clear)
        .presentationCornerRadius(28)
        .preferredColorScheme(.dark)
    }

    private func episodeAccessibilityLabel(index: Int, item: PlaybackItem, isCurrent: Bool) -> String {
        var text = "第 \(index + 1) 集"
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            text += "，\(subtitle)"
        }
        if isCurrent {
            text += "，当前播放"
        }
        return text
    }
}

// MARK: - Theme & haptics

private enum PlayerTheme {
    static let accent = Color(red: 1.0, green: 0.18, blue: 0.30)
    static let gold = Color(red: 1.0, green: 0.82, blue: 0.40)
    static let sheetBackground = Color(red: 0.10, green: 0.085, blue: 0.095)
}

private enum PlayerHaptics {
    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }

    static func medium() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
    }
}
