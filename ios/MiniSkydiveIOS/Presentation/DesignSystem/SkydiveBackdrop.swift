import SwiftUI

/// App 全局背景：极简纯色（浅色冷灰白 / 深色纯黑）。
///
/// 不再使用渐变或漂浮光斑；层次完全交给液态玻璃控件、细描边与留白。
struct SkydiveBackdrop: View {
    var body: some View {
        SkydiveTheme.Backdrop.solid
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#Preview {
    SkydiveBackdrop()
}
