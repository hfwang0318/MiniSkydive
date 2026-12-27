# macOS 液态玻璃开发经验（悬浮胶囊与原生形变）

本文记录 MiniSkydive macOS 客户端适配 Liquid Glass（macOS 26+）时的实践经验，重点说明「默认收起的状态胶囊 hover 展开为完整悬浮栏」如何用系统原生 API 实现 Spotlight 风格的连续玻璃形变，以及遇到的 AppKit/SwiftUI 协作问题与解决办法。

## 代码位置

- `app/Sources/MiniSkydiveKit/Design/LiquidGlassDesign.swift`：统一设计令牌（tint、描边、高光、镜面/亮边、阴影、圆角、强调色）。
- `app/Sources/MiniSkydiveKit/Design/LiquidGlassSwiftUI.swift`：SwiftUI 修饰器 `liquidGlassSurface` / `liquidGlassCapsule` / `liquidGlassSpecularRim`，以及原生 `Glass` 构造函数 `nativeGlass(style:tint:interactive:)`。
- `app/Sources/MiniSkydiveKit/Design/FloatingCompanionSpec.swift`：状态映射 `FloatingCompanionStatus` 与布局/动画常量 `FloatingCompanionLayout`。
- `app/Sources/MiniSkydiveApp/FloatingCompanionView.swift`：胶囊/展开栏共用的持久玻璃视图与内容交叉淡入。
- `app/Sources/MiniSkydiveApp/FloatingBarPresentation.swift`：hover / 输入框聚焦 / 手动展开状态机，以及同步的展开/收起回调。
- `app/Sources/MiniSkydiveApp/MiniSkydiveMain.swift`：透明 `NSPanel` 宿主、hover 追踪、窗口尺寸与原生形变的配合。

## 使用的原生 API（macOS 26+）

SwiftUI：

- `GlassEffectContainer(spacing:)`：组织液态玻璃容器。
- `.glassEffect(_:in:)` + `Glass`：`.regular` / `.clear`，可链式 `.tint(...)`、`.interactive()`。
- `.glassEffectID(_:in:)` 与 `.glassEffectTransition(.matchedGeometry)`：为同一玻璃视图的形变提供身份与过渡语义。
- 动画仍由 SwiftUI `Animation.spring(response:dampingFraction:)` 驱动视图 frame 变化。

AppKit：

- `NSGlassEffectView`（样式、`cornerRadius`、`tintColor`，macOS 27+ 的 `effectIsInteractive`）用于窗口底板与回退。
- `NSGlassEffectContainerView` 只合并相邻玻璃形状，本身不提供 morph 形变动画。

## 核心经验

### 1. 用单一持久视图做形变，不要切换 `if/else` 分支

- 让**同一个**应用了 `.glassEffect(..., in: Capsule())` 的视图常驻，只对其 `.frame(width:height:)` 做动画，系统会连续形变玻璃形状。
- 探针实测：两个 `if/else` 分支各自带相同 `glassEffectID` + `.matchedGeometry`，本机没有产生中间帧，直接跳变；单视图 + 动画 frame 则会逐帧产生中间宽度。
- `.glassEffectTransition(.matchedGeometry)` 配合 `.glassEffectID` 保留，但关键仍是持久视图。

### 2. 修饰器顺序：先内容、再 `clipShape`、最后 `glassEffect`

```swift
surface
    .liquidGlassSpecularRim(in: Capsule())
    .clipShape(Capsule())
    .glassEffect(LiquidGlassDesign.nativeGlass(
        style: .regular,
        tint: LiquidGlassDesign.floatingTintColor,
        interactive: true
    ), in: Capsule())
    .glassEffectID("companionBar", in: companionNamespace)
    .glassEffectTransition(.matchedGeometry)
```

- `clipShape(Capsule())` 放在 `.glassEffect` 之前，形变过程中固定尺寸的展开控件才会被裁切在变宽的胶囊形状内，不会溢出成矩形。

### 3. SwiftUI 布局要围绕「固定展开宽度 + 居中」设计

- 根视图始终按展开宽度（`FloatingCompanionLayout.expandedWidth`，596pt）排版，胶囊/展开栏在内部水平居中；收起时透明窗口仅 148pt 宽，超出的透明区域由窗口裁掉，胶囊依然居中。
- 外层居中 `.frame(maxWidth: .infinity, alignment: .bottom)` 要放在动画修饰器**之后**，避免窗口瞬间变大时外层 frame 参与动画，导致内容从左侧滑到中间。
- 自定义 `NSHostingView` 子类（`HoverTrackingHostingView`）必须 `sizingOptions = []`，否则 SwiftUI 根视图的 596pt 理想宽度会让 `NSHostingView` 自动把 `NSWindow` 撑宽，出现窗口原点不变、胶囊偏移的问题。

### 4. 透明 `NSWindow` 与原生形变的时序配合

- **展开前先扩大窗口**：在 `isExpanded` 翻转前通过同步回调（`onWillExpand`）把面板 frame 扩到展开尺寸（底部和水平中心锚定），SwiftUI 第一帧布局就在宽窗口内居中，避免第一帧胶囊画在左侧。
- **收起时延迟缩小窗口**：收起形变在大窗口内完成，等动画稳定后再把窗口收缩回 148×62（`collapseShrinkWork` 定时，`collapseWindowShrinkDelay = 0.78s`）；期间若重新 hover 则取消收缩。
- **过滤形变中间尺寸**：动画期间 `GeometryReader` 会报告介于 148 和 596 之间的宽度；`resizeFloatingPanel(toContentSize:)` 只在宽度等于当前状态目标宽度时应用 frame，防止窗口在动画中途被压回小尺寸。
- `FloatingBarPresentation` 的 `@Published isExpanded` 在 `willSet` 发布，异步订阅会晚于 SwiftUI 布局；改用 `onWillExpand` / `onExpandedChange` 同步回调，确保窗口尺寸调整先于下一轮布局。

### 5. 内容淡入淡出：错峰 + 用 transition 动画

- 形变时旧内容立即淡出（0.05s），新内容等玻璃基本成形后再淡入（延迟 0.4s、时长 0.12s），避免两套文字/图标重叠。
- 用 `if/else` + `.transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.4)), removal: .opacity.animation(.easeOut(duration: 0.05))))`。
- 不要把 `.animation(..., value: isExpanded)` 直接挂在内容子视图上：它会连带用该动画驱动子视图的位置/布局（延迟期间内容偏移、压缩被裁切），应让内容 transition 单独控制透明度，布局动画留在外层。

### 6. 非激活浮窗的 hover 追踪

- 宿主视图使用 `NSTrackingArea`（`[.mouseEnteredAndExited, .activeAlways, .inVisibleRect]`），让非激活 `NSPanel` 也能收到 hover。
- 窗口 frame 变化/动画期间会收到虚假的 `mouseExited` / `mouseEntered`；在 `mouseEntered`、`mouseExited`、`updateTrackingAreas`、`viewDidMoveToWindow` 中统一用真实指针位置重新判断：`window.mouseLocationOutsideOfEventStream` 经 `convert(_:from: nil)` 后判断 `bounds.contains(point)`。
- 拖拽胶囊时根据 `NSEvent.pressedMouseButtons != 0` 抑制 hover 展开。
- 窗口显示、缩放后调用 `syncHoverState()` 同步状态。

### 7. 玻璃观感：可读性对比度 + 液态玻璃质感

- 系统深色外观下 `.regular` 玻璃会采样背后内容：放在白色窗口上会变得很亮，白色文字对比度不足；实测 `Glass.tint` 传入深色（黑 / 深蓝黑 0.4–0.8）几乎无法压暗系统 `.regular` 玻璃。
- 解决办法是在玻璃层之上、内容之下叠加一层轻量自适应可读性 scrim（`LiquidGlassDesign.glassScrim`：深色外观黑色 22%，浅色外观白色 20%）。悬浮栏在 `surface` ZStack 最底层放 `Capsule().fill(glassScrimColor)`，`liquidGlassSurface` 在玻璃 background 内 overlay 同色 scrim；这样保留模糊与透射，但白底上文字对比度稳定，深色桌面也不会过曝。
- 文字/图标对比度：深色外观下 `.secondary`（约 55% 白）在玻璃上偏淡，悬浮栏内改为 `Color.primary.opacity(0.86–0.92)`，分隔线提高到 0.24，并给白色/强调色文字图标加一层低透明度黑色文字阴影（`glassTextShadow`，深色外观 38%）——这样 scrim 可以保持很轻（背景更通透、接近 Dock），文字仍清晰。输入框占位文字改为自绘 overlay（`vm.draftText.isEmpty` 时显示），避免系统 placeholder 在获焦时变暗，保证获焦/失焦颜色一致。同时提亮深色外观下的 Accent 色（emerald / amber / indigo / purple）。
- 在玻璃链路上用 `liquidGlassSpecularRim(in: Capsule())` 叠加：
  - 斜向 linear sheen（顶部高光 → 中段透明 → 底部柔和反射）；
  - 顶部亮、底部回光的细亮边渐变（`strokeBorder`，0.7pt，较低不透明度，避免厚重描边）；
  - 内侧 0.5pt 细折射线（低不透明度）。
- 所有令牌放在 `LiquidGlassDesign`，深浅外观自适应；悬浮栏、卡片、抽屉全部 `shadow: nil`，避免出现矩形阴影光晕。

### 9. 收起态的回复卡片与展开触发区域

- 助手/实时回复卡片（`vm.bubble`，非屏幕字幕）在胶囊收起时也显示在胶囊上方：根布局仍用 596pt 固定宽盒子，按内容高度量出窗口尺寸（`GeometryReader` 传入 `onSizeChange`），窗口以底部边缘和水平中心锚定向上生长；气泡消失后窗口自动缩回 148×62。
- 窗口因回复卡片变宽变大后，hover 判定不能直接用整个窗口 bounds（否则鼠标经过卡片也会展开悬浮栏）。`HoverTrackingHostingView.hoverHitTest` 在收起态只用胶囊自身矩形（水平居中 148pt、距窗口底 22pt 上方 40pt 高）作为展开热区，展开态仍用整个窗口。
- 输入框聚焦后指针移出窗口会自动收起（并清除焦点）；窗口失焦（`NSWindow.didResignKeyNotification`）也清除 `@FocusState`，避免焦点残留导致无法收起。
- ⌥Space / 菜单栏隐藏后再次显示默认回到收起胶囊态，不再调用 `expandManually()`；只有指针停在胶囊上或聚焦输入框时才展开。

### 8. 无障碍与减少动态效果

- SwiftUI 侧读取 `@Environment(\.accessibilityReduceMotion)`，关闭形变和内容过渡动画。
- AppKit 侧用 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`，收起时直接收缩窗口，不等待延迟。

## 验证方法（可复用）

- `cd app && swift build`、`cd app && swift test`（覆盖状态映射与面板 frame 锚定测试）。
- 实机抓帧：用辅助工具移动指针到胶囊（`CGWarpMouseCursorPosition`），用 `CGWindowListCopyWindowInfo` 采样面板 frame 变化，用 `screencapture -x -l <windowid>` 连续抓帧，再合成到白底检查中间帧。
- 注意：`screencapture -l` 只抓窗口自身，玻璃背景采样不完整，窗口单独看会偏暗；判断真实亮度应以全屏截图（包含背后真实窗口内容）为准。
- 检查点：第一帧胶囊居中、无矩形阴影、形变无跳变、内容不重叠且不被裁切、收起完成前窗口不提前收缩、hover 展开后保持稳定不被误收起。

## 踩过的坑速查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 胶囊周围矩形阴影 | 卡片/悬浮栏保留 `Shadow`/窗口阴影 | 悬浮表面 `shadow: nil`，`hasShadow = false` |
| 展开内容瞬间跳变 | `if/else` 两个玻璃视图切换 | 单一持久 `.glassEffect` 视图，动画 frame |
| 展开过程内容溢出成矩形 | `clipShape` 在 `glassEffect` 之后 | `.clipShape(Capsule())` 放到 `.glassEffect` 前 |
| 展开第一帧胶囊在左侧 | 窗口先变大、SwiftUI 仍按旧宽度排版；或 `NSHostingView` 自动撑宽窗口 | `sizingOptions = []`；固定 596pt 居中布局；`onWillExpand` 先扩窗口 |
| 内容淡入时偏移/被裁 | 动画挂在内容子视图上，连带驱动布局 | 用 `.transition(.asymmetric(...))` 单独动画透明度 |
| 收起中途内容被切/窗口过早变小 | 形变期间 `GeometryReader` 报告中间宽度触发缩窗 | 按当前状态目标宽度过滤 resize；延迟到动画后收缩窗口 |
| 展开后自动收回 | 窗口缩放产生虚假 `mouseExited` | 所有 hover 事件统一按真实指针位置重新校验 |
| 白底文字看不清 / 对比度低 | 系统玻璃采样白底变亮，`Glass.tint` 无法压暗 | 轻度 `glassScrim` + 提高文字/图标不透明度 + 文字阴影 + 提亮强调色 + 细 specular 亮边 |
| 玻璃过于厚重、背景不通透 | scrim 过重 + 亮边过粗 | scrim 降到 22%，亮边 0.7pt 且降低不透明度，靠文字阴影保证可读性 |
| 获焦/失焦文字颜色不一致 | 系统 TextField placeholder 获焦后会变暗 | 自绘空态占位 Text overlay，固定颜色与阴影 |
| 合盖再打开后胶囊偏左、无法拖动 | 显示器重配时系统移动/改尺寸了窗口且没有重新锚定；内容视图为 `NSHostingView` 时 `isMovableByWindowBackground` 失效 | 监听屏幕参数变化与唤醒通知后按用户拖动偏移重新锚定到主屏底部居中（并夹到可见区内）；在胶囊表面挂 `WindowDragGesture`（macOS 15+，带编译守卫）或手动 `DragGesture` 兜底 |
