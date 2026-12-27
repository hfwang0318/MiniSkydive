import Foundation

struct ActionPoint: Equatable, Sendable {
    var x: Double
    var y: Double
}

struct ActionCommand: Equatable, Sendable {
    enum Verb: String, Equatable, Sendable {
        case noop, escalate, clear, wait, say, done, caption, label
        case click, double_click, right_click, drag, scroll, type, press, open_app, open_url
        case pen, marker, stroke, circle, ellipse, move
    }

    var verb: Verb
    var raw: String
    var x: Double = 0        // 截图像素坐标（FAST_ACTION 提示词里的 WxH px 空间）
    var y: Double = 0
    var x2: Double = 0
    var y2: Double = 0
    var dx: Int = 0
    var dy: Int = 0
    var rx: Double = 0
    var ry: Double = 0
    var angle: Double = 0
    var text: String = ""
    var button: String = "left"
    var keys: [String] = []
    var points: [ActionPoint] = []
    var ms: Int = 250
    var color: String = "coral"
    var width: Double = 4.5
    var ttlMs: Int = 8000
    var isOverlay: Bool = false
    /// 支付/下单动作二次确认闸门：只有闭环层（SkydiveBrain）基于用户明确确认的目标或
    /// `confirmPaymentOnce()` 才会把它置为 true；模型输出解析永远不会设置该字段。
    var paymentConfirmed: Bool = false
    /// 当前任务是否带有支付/下单风险线索（用于 page_source 不可用时的保守降级判断）。
    var paymentRiskContext: Bool = false

    init(verb: Verb, raw: String) {
        self.verb = verb
        self.raw = raw
    }
}
