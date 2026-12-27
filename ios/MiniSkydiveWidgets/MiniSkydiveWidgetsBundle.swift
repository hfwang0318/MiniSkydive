import SwiftUI
import WidgetKit

/// Widget 扩展入口：当前只提供 MiniSkydive 实时状态 Live Activity（灵动岛 + 锁屏）。
@main
struct MiniSkydiveWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TaskLiveActivityWidget()
    }
}
