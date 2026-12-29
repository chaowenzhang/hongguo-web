# 原生 iOS 播放器模块（ios/Sources/Player）

面向「果壳剧场」原生 iOS App 的独立播放器模块，部署目标 iOS 17.0，零第三方依赖，使用 `@Observable`、SwiftUI、AVFoundation、UIKit。体验对齐 Web 版长按倍速状态机与 HUD 文案，但不嵌入 WKWebView，也不使用系统 `VideoPlayer` 控件。

## 文件清单

| 文件 | 说明 |
| --- | --- |
| `ios/Sources/Player/SpeedGestureState.swift` | 纯 Swift 长按倍速状态机（不依赖 UIKit / AVFoundation），定义阶段、阈值、进度与倍速倍率。 |
| `ios/Sources/Player/PlaybackItem.swift` | 播放条目模型（id / title / subtitle / streamURL / headers）。 |
| `ios/Sources/Player/PlayerViewModel.swift` | `@MainActor @Observable` 播放器视图模型：AVPlayer / AVPlayerItem、HTTP headers、倍速、HUD、选集、自动连播、缓冲/进度/结束/中断观察。 |
| `ios/Sources/Player/PlayerLayerView.swift` | `UIViewRepresentable` 包装自定义 `UIView`（`layerClass = AVPlayerLayer`），处理单击/双击/长按/长按后拖动。 |
| `ios/Sources/Player/PlayerScreen.swift` | 原生播放器页面（固定公开初始化接口），含顶栏、中央播放/暂停/缓冲、进度条、选集 sheet、倍速菜单、毛玻璃 HUD、全屏横竖屏切换。 |
| `ios/Tests/PlayerGestureTests/SpeedGestureStateTests.swift` | `SpeedGestureState` 的 XCTest 单元测试。 |

## 公开接口

### `PlaybackItem`

```swift
public struct PlaybackItem: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let streamURL: URL
    public let headers: [String: String]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        streamURL: URL,
        headers: [String: String] = [:]
    )
}
```

### `SpeedGestureState`

```swift
public struct SpeedGestureState: Equatable {
    public enum Phase: Equatable {
        case idle, pressing, temporary2x, locked2x, lockedPressing
    }

    public static let holdDuration: TimeInterval = 0.35
    public static let movementTolerance: CGFloat = 12
    public static let lockDragDistance: CGFloat = 60
    public static let unlockDragDistance: CGFloat = 60
    public static let boostRateMultiplier: Double = 2.0

    public private(set) var phase: Phase
    public private(set) var translation: CGSize

    public var isLocked: Bool
    public var isBoosting: Bool
    public var isHolding: Bool
    public var shouldRestore: Bool
    public var dragProgress: Double

    public func currentRateMultiplier(baseRate: Double = 1.0) -> Double
    public mutating func began()
    public mutating func holdRecognized()
    public mutating func dragged(translation: CGSize)
    public mutating func ended()
    public mutating func cancelled()
    public mutating func reset()
}
```

`dragged(translation:)` 中向下为正（与 UIKit / SwiftUI 坐标一致）。`currentRateMultiplier(baseRate:)` 在 `temporary2x` / `locked2x` / `lockedPressing` 返回 `2.0`，其余返回 `baseRate`。

### `PlayerScreen`（主 App 调用入口）

```swift
@MainActor
public struct PlayerScreen: View {
    public init(
        items: [PlaybackItem],
        startIndex: Int,
        onClose: @escaping () -> Void,
        onEpisodeChange: ((Int) -> Void)? = nil
    )
}
```

集成示例：

```swift
PlayerScreen(
    items: episodes.map { ep in
        PlaybackItem(
            id: ep.id,
            title: seriesTitle,
            subtitle: ep.title,
            streamURL: ep.streamURL,
            headers: ["Authorization": token] // 可选，Cookie 也可放这里
        )
    },
    startIndex: selectedIndex,
    onClose: { dismissPlayer() },
    onEpisodeChange: { index in currentEpisodeIndex = index }
)
```

说明：
- 页面出现时通过 `.task` 调用 `PlayerViewModel.start()` 自动加载并播放起始集；页面消失时调用 `teardown()` 暂停并清理观察者/音频会话。
- `PlayerViewModel` 为模块内部类型（同 target 可直接访问），默认自行创建 `AVPlayer`，其 `init(items:startIndex:player:)` 支持注入 `AVPlayer` 以便测试。
- 顶部返回按钮会先 `pause()` 再调用 `onClose`；切集（选集/自动连播/下一集）触发 `onEpisodeChange`。
- 组件自带 `PlayerTheme`（红果红 + 金色高亮）与 `PlayerHaptics`，不依赖 App 其他目录的类型。

### `PlayerViewModel` 主要成员（模块内使用）

- 状态：`items`、`player`、`currentIndex`、`currentItem`、`currentTime`、`durationSeconds`、`progress`、`bufferedProgress`、`isBuffering`、`isLikelyToKeepUp`、`isPlaying`、`errorMessage`、`baseRate`、`effectiveRate`、`isLocked`、`hud`、`autoNextEnabled`、`hasNextEpisode`。
- 控制：`start()`、`teardown()`、`togglePlayPause()`、`play()`、`pause()`、`seek(to:)`、`seek(toProgress:)`、`retry()`、`selectEpisode(at:)`、`playNext()`、`setBaseRate(_:)`。
- 手势：`gestureBegan()`、`gestureHoldRecognized()`、`gestureDragged(translation:)`、`gestureEnded()`、`gestureCancelled()`、`resetGesture()`。
- 观察：KVO 监听 `AVPlayer.timeControlStatus`、`AVPlayerItem.status`、`isPlaybackLikelyToKeepUp`、`duration`；`addPeriodicTimeObserver`（0.25s）更新进度与缓冲；`AVPlayerItemDidPlayToEndTime` 触发自动连播；监听音频中断与路由变化（拔耳机自动暂停）。

## 手势时序与状态迁移

阈值：长按 0.35s、长按识别前移动容差 12pt、下拉锁定 60pt、锁定后上滑解除 60pt、临时/锁定倍速 2.0×。

| 当前阶段 | 事件 | 条件 | 新阶段 | 播放速率 / HUD |
| --- | --- | --- | --- | --- |
| `idle` | `began()` | — | `pressing` | `baseRate`；无 HUD |
| `pressing` | `holdRecognized()` | — | `temporary2x` | 播放中直接 `player.rate = 2.0`；HUD “2.0× 倍速播放中 / 松手取消 · 下拉锁定” |
| `pressing` | `dragged()` | 位移 > 12pt | `idle` | 取消按压，不算轻点 |
| `pressing` | `ended()` / `cancelled()` | — | `idle` | `baseRate`；`ended` 走轻点判定 |
| `temporary2x` | `dragged()` 向下 | < 60pt | `temporary2x` | 保持 2.0×；HUD 显示“下拉锁定倍速”进度条 |
| `temporary2x` | `dragged()` 向下 | ≥ 60pt | `locked2x` | 保持 2.0×；HUD “2.0× 已锁定 / 长按上滑解除” |
| `temporary2x` | `ended()` | 未锁定 | `idle` | 恢复 `baseRate`；HUD “已恢复原速” |
| `temporary2x` | `cancelled()` | — | `idle` | 恢复 `baseRate`，立即隐藏 HUD |
| `locked2x` | `began()` | — | `lockedPressing` | 保持 2.0× |
| `lockedPressing` | `holdRecognized()` | — | `lockedPressing` | HUD “2.0× 已锁定 / 上滑解除锁定” |
| `lockedPressing` | `dragged()` 向上 | ≥ 60pt（且长按已识别） | `idle` | 恢复 `baseRate`；HUD “已恢复原速 / 已解除 2.0× 锁定” |
| `lockedPressing` | `dragged()` 向上 | < 60pt | `lockedPressing` | 保持 2.0×；HUD 显示上滑解除进度条 |
| `lockedPressing` | `dragged()` | 长按未识别且位移 > 12pt | `locked2x` | 保持锁定，取消本次按压 |
| `lockedPressing` | `ended()` / `cancelled()` | 未解除 | `locked2x` | 保持 2.0×；松手后 HUD 立即隐藏 |
| `locked2x` | `ended()` | — | `locked2x` | 保持锁定 |
| 任意 | `reset()` | — | `idle` | 恢复 `baseRate`（切集/手动选速时调用） |

补充：
- 临时 2.0× 状态向上拖动不做取消（松手即恢复），与需求“下拉锁定 / 上滑解除锁定”一致。
- 手动选择倍速菜单会设置 `baseRate` 并解除当前临时/锁定状态（对齐 Web 版“手动选速解除长按锁定”）。
- 切集时重置手势与锁定状态，`baseRate` 保持不变；同一集再次进入时可恢复上次播放进度（距片尾 2s 内不保存）。

## HUD 时序

- 进入临时 2.0×：显示毛玻璃胶囊（`.ultraThinMaterial`），居中偏上；按住期间保持显示，拖动时实时更新进度条（0...1，0.12s easeOut 平滑）。
- 下拉达到 60pt 锁定：切换为“2.0× 已锁定 / 长按上滑解除”，1.25s 后自动淡出；若 1.25s 内松手，会重新计时 1.25s。
- 锁定后按住：显示“2.0× 已锁定 / 上滑解除锁定”与进度条；未解除直接松手立即隐藏 HUD。
- 松手恢复 / 上滑解除：显示“已恢复原速”提示，1.25s 后自动淡出。
- 取消手势 / 切集 / 手动改速 / 页面销毁：立即取消 `Task` 并隐藏 HUD，不常驻。
- 所有自动隐藏均由 `Task.sleep` + `Task.isCancelled` 实现，新 HUD 会取消旧任务。

## 播放与倍速实现要点

- `AVURLAsset(url:options: [AVURLAssetHTTPHeaderFieldsKey: headers])` 注入请求头；若调用方未在 `headers` 中提供 `Cookie`，会自动合并 `HTTPCookieStorage.shared.cookies(for:)` 中的 Cookie。
- 播放中进入/退出长按倍速只修改 `player.rate`（并同步 `defaultRate` 保证缓冲恢复后仍按目标倍率播放），**不调用 `pause()` / 重新 `play()`**，避免顿挫。
- 原本处于暂停状态时：长按只更新 `defaultRate` 与逻辑倍率，不启动播放（保持暂停）；锁定后保持锁定，用户之后点播放时直接以 2.0× 开始。此策略与 Web 版“暂停时保持暂停”一致。
- 音频会话：`AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)` 并在加载/播放时 `setActive(true)`；`teardown()` 时 `setActive(false, options: .notifyOthersOnDeactivation)`。
- 缓冲：`isBuffering` 综合 `timeControlStatus == .waitingToPlayAtSpecifiedRate` 与 `AVPlayerItem.status == .unknown`；`isLikelyToKeepUp` 单独暴露。
- 自动连播：`AVPlayerItemDidPlayToEndTime` 时若 `autoNextEnabled` 且有下一集则切到下一集并自动播放，否则停在片尾（`isPlaying = false`）。

## 测试

`ios/Tests/PlayerGestureTests/SpeedGestureStateTests.swift` 覆盖：

- 初始 `idle` 与 `baseRate`（1.0 / 1.25 / 1.5）计算；
- 长按识别 → 临时 2.0× → 松手恢复；
- 未达长按时长不触发、移动超过 12pt 取消按压、容差内移动仍可识别；
- 下拉不足 60pt 仅更新进度、松手不锁定；达到/超过 60pt 锁定且松手保持；
- 临时状态上滑不锁定；
- 锁定后再次按住进入 `lockedPressing`；上滑 ≥ 60pt 解除并恢复；上滑不足/不滑动松手保持锁定；长按未识别时上滑不解除；
- 临时/按压/锁定按住三种阶段的 `cancelled()` 行为；
- `reset()` 清除临时与锁定状态。

测试文件使用 `@testable import GuokeTheater`（带 `#if canImport(GuokeTheater)` 条件）。需要在 `ios/project.yml` 中由主工程配置测试 target（本分支按约定未修改 `project.yml`）。

## 已知限制 / 待验证项

1. **本地 Linux 无 Xcode**：代码按 iOS 17 / Swift 5.0 / Xcode 26.6 编写，尚未本地编译；需在集成到 `feat/hongguo-ui` / 主分支后由 macOS CI 验证编译与真机手势。
2. **横竖屏切换**：右上角全屏按钮使用 `UIWindowScene.requestGeometryUpdate` + `setNeedsUpdateOfSupportedInterfaceOrientations()`，依赖宿主 App 的 `Info.plist` 支持横竖屏与根 ViewController 的默认方向策略；若宿主锁定方向，按钮可能无效（不影响其他功能）。
3. **画中画 / 后台音频**：当前使用自定义 `AVPlayerLayer`，未接入 `AVPictureInPictureController`；后台播放需宿主在 Info.plist 开启 `UIBackgroundModes: audio` 并按需配置。
4. **字幕/对白轨**：未实现 `AVMediaSelectionGroup` 字幕选择；如后续需要可基于 `AVPlayerItem.asset.loadMediaSelectionGroup(for: .legible)` 扩展。
5. **AVURLAssetHTTPHeaderFieldsKey 私有键**：为 Web 服务端鉴权/直链兼容而使用，需在真机确认服务端实际校验的 Header 与 Cookie 行为。
6. **音频中断/路由**：已实现基础中断恢复与拔耳机暂停，锁屏/电话/蓝牙切换等场景需真机回归。
7. **测试 target 接线**：`project.yml` 尚未添加 `PlayerGestureTests` target；主 App 集成时需新增测试 target（依赖 `GuokeTheater`，宿主 App 或 `@testable import`）并运行 `xcodebuild test`。
