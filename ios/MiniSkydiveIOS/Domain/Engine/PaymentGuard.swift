import Foundation

// MARK: - 页面节点 / 检查结果

/// 支付安全检查用的矩形（iCTRL `page_source` 的 frame / OCR box 单位均为 point）。
struct PaymentFrame: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var area: Double { max(0, width) * max(0, height) }

    func contains(pointX: Double, pointY: Double, tolerance: Double) -> Bool {
        guard width > 0, height > 0 else { return false }
        return pointX >= x - tolerance && pointX <= x + width + tolerance
            && pointY >= y - tolerance && pointY <= y + height + tolerance
    }
}

struct PaymentPageNode: Equatable, Sendable {
    /// 主文案（label，缺省用 value/id 兜底）。
    var label: String
    var frame: PaymentFrame
    /// 原始 value/id 等附加文本，匹配时一并考虑。
    var extraText: String = ""
}

struct PaymentControlMatch: Equatable, Sendable {
    var label: String
    var frame: PaymentFrame
}

struct PaymentInspection: Equatable, Sendable {
    enum Status: String, Equatable, Sendable { case inspected, unknown }
    var status: Status
    var underPoint: PaymentControlMatch? = nil
    var visibleSensitiveLabels: [String] = []
    var reason: String? = nil

    static func unknown(_ reason: String) -> PaymentInspection {
        PaymentInspection(status: .unknown, reason: reason)
    }

    static func clear(visibleSensitiveLabels: [String]) -> PaymentInspection {
        PaymentInspection(status: .inspected, visibleSensitiveLabels: visibleSensitiveLabels)
    }

    static func sensitive(_ match: PaymentControlMatch, visibleSensitiveLabels: [String]) -> PaymentInspection {
        PaymentInspection(status: .inspected, underPoint: match, visibleSensitiveLabels: visibleSensitiveLabels)
    }
}

/// 执行器可选实现：在点击类动作前告诉闭环层「这个坐标下是否是敏感支付/下单控件」。
/// ICTRLExecutorBridge 通过 iCTRL `page_source` 实现（带画面缓存与预取）；其它执行器不实现时，
/// 闭环层仍会通过 `ActionCommand.paymentConfirmed` 传递确认状态。
protocol PaymentRiskInspecting: Sendable {
    func inspectPaymentRisk(atPixelX pixelX: Double, pixelY: Double, snapshot: ScreenSnapshot?) async -> PaymentInspection
    /// 在模型思考期间预取当前画面的节点，让后续点击检查命中缓存、不额外占用关键路径时延。
    func prefetchPaymentRisk(for snapshot: ScreenSnapshot?) async
}

extension PaymentRiskInspecting {
    func prefetchPaymentRisk(for snapshot: ScreenSnapshot?) async {}
}

// MARK: - 敏感词表与确认意图判定

enum PaymentGuard {
    /// 提交类敏感按钮关键词（包含子串匹配；顺序无关）。
    static let strongSensitiveKeywords: [String] = [
        "极速支付", "立即支付", "确认支付", "去支付", "立即付款", "确认付款",
        "找人付", "付款", "支付", "立即购买", "提交订单", "确认下单",
        "开通免密支付", "开启免密支付", "立即下单", "确认购买", "去付款",
        "马上支付", "马上付款", "提交付款"
    ]

    /// 非提交类/品牌/状态类排除词：避免把「支付设置」「支付方式」「支付宝」等误判成支付按钮。
    static let excludedKeywords: [String] = [
        "支付宝", "支付方式", "支付设置", "支付管理", "支付密码", "支付详情", "支付记录",
        "支付帮助", "支付安全", "支付保护", "支付中心", "支付选项", "支付服务", "支付绑定",
        "选择支付", "添加支付", "更改支付", "支付说明", "支付协议", "支付结果", "支付成功",
        "支付完成", "支付失败", "支付中", "已支付", "待支付", "微信支付", "云闪付",
        "apple pay", "applepay", "支付分", "免密支付设置", "免密支付管理", "免密支付",
        "payment method", "payment methods", "payment settings", "payment password",
        "alipay", "wechat pay"
    ]

    static let strongEnglishKeywords: [String] = [
        "pay now", "confirm payment", "confirm order", "place order", "submit order",
        "buy now", "proceed to pay", "go to pay", "checkout and pay", "pay"
    ]

    private static let normalizedSeparators = CharacterSet.whitespacesAndNewlines

    /// 归一化标签文本：去首尾空白，换行压成空格，英文转小写。
    static func normalizeLabel(_ text: String) -> String {
        let lowered = text.lowercased()
        let collapsed = lowered.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.trimmingCharacters(in: normalizedSeparators)
    }

    /// 按钮/节点文案是否属于提交类支付/下单敏感控件。
    static func isSensitiveLabel(_ raw: String) -> Bool {
        let text = normalizeLabel(raw)
        guard !text.isEmpty else { return false }
        // 明确的开通免密支付是提交动作，优先于通用排除词「免密支付」。
        if text.contains("开通免密支付") || text.contains("开启免密支付") {
            return true
        }
        for ex in excludedKeywords where text.contains(ex) {
            return false
        }
        for kw in strongSensitiveKeywords where text.contains(kw) {
            return true
        }
        for kw in strongEnglishKeywords where text.contains(kw) {
            return true
        }
        return false
    }

    /// 在可见节点中找出覆盖点击点（point 坐标，小容差）的敏感控件；多个重叠时取面积最小（最内层）的。
    static func match(nodes: [PaymentPageNode],
                      pointX: Double,
                      pointY: Double,
                      tolerance: Double = 4.0) -> PaymentControlMatch? {
        var best: PaymentControlMatch?
        for node in nodes where node.frame.contains(pointX: pointX, pointY: pointY, tolerance: tolerance) {
            let candidates = [node.label, node.extraText].filter { !$0.isEmpty }
            guard let hitText = candidates.first(where: { isSensitiveLabel($0) }) else { continue }
            let match = PaymentControlMatch(label: normalizeLabel(hitText), frame: node.frame)
            if let current = best {
                if node.frame.area < current.frame.area { best = match }
            } else {
                best = match
            }
        }
        return best
    }

    /// 画面上可见的敏感控件文案（去重、最多 4 条），用于给模型的上下文提示。
    static func visibleSensitiveLabels(in nodes: [PaymentPageNode]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for node in nodes {
            for text in [node.label, node.extraText] where !text.isEmpty && isSensitiveLabel(text) {
                let label = normalizeLabel(text)
                if seen.insert(label).inserted {
                    out.append(label)
                    if out.count >= 4 { return out }
                }
            }
        }
        return out
    }

    // MARK: 用户明确确认的判定

    /// 用户在任务目标里**明确确认**支付/下单的显式意图。
    /// 仅用于闭环层闸门：普通购物目标（如「在美团买一个粑粑柑」）、追问（「…成功了吗？」）、
    /// 设置/查看类目标（「支付设置」「支付方式」）和短确认词（「好」「嗯」）都不算确认。
    static func goalExplicitlyConfirmsPayment(_ goal: String) -> Bool {
        let text = normalizeLabel(goal)
        guard !text.isEmpty else { return false }
        let strongPhrases: [String] = [
            "确认支付", "确认付款", "确认下单", "去支付", "去付款", "立即支付", "立即付款",
            "立即购买", "马上支付", "马上付款", "提交订单", "点支付", "点付款", "点击支付",
            "点击付款", "付款吧", "支付吧", "直接支付", "直接付款", "帮我付", "帮我支付",
            "帮我付款", "完成支付", "完成付款", "下单吧", "确认购买", "立即下单",
            "confirm payment", "pay now", "confirm order", "place order", "submit order",
            "proceed to pay", "go to pay", "buy now", "confirm and pay", "checkout and pay"
        ]
        let queryMarkers: [String] = [
            "吗", "？", "?", "是否", "成功了吗", "成功没有", "查一下", "看看", "查看",
            "怎么", "如何", "教程", "设置", "管理"
        ]
        if queryMarkers.contains(where: { text.contains($0) }) {
            return false
        }
        if strongPhrases.contains(where: { text.contains($0) }) {
            return true
        }
        // 弱形式：单独出现「付款 / 支付 / 下单」，先剔除品牌/设置/状态类词组再判断。
        var residue = text
        let weakExclusions = [
            "支付方式", "支付设置", "支付管理", "支付密码", "支付记录", "支付详情", "支付页面",
            "支付帮助", "支付安全", "支付保护", "支付中心", "支付选项", "支付成功", "支付中",
            "已支付", "待支付", "支付宝", "微信支付", "云闪付", "免密支付", "支付说明",
            "payment method", "payment settings", "alipay", "wechat pay"
        ]
        for ex in weakExclusions {
            residue = residue.replacingOccurrences(of: ex, with: " ")
        }
        return residue.contains("支付") || residue.contains("付款") || residue.contains("下单")
    }

    /// 任务是否带有支付/下单风险线索（比「明确确认」宽，用于 page_source 不可用时的降级判断）。
    static func goalMentionsPaymentRisk(_ goal: String) -> Bool {
        let text = normalizeLabel(goal)
        let markers = [
            "支付", "付款", "下单", "结算", "订单", "购买", "买单", "收银台",
            "pay", "payment", "checkout", "order", "purchase"
        ]
        return markers.contains(where: { text.contains($0) })
    }

    /// 被拦截时写给模型的纠正指导（英文与系统提示词一致，内嵌中文关键词便于对照）。
    static func blockedModelInstruction(label: String) -> String {
        "[PAYMENT BLOCKED] The tap on payment/order control \"\(label)\" was INTERCEPTED and NOT executed, " +
        "because the user has not explicitly confirmed paying or ordering. Never tap payment/order controls " +
        "(极速支付/立即支付/确认支付/去支付/付款/立即购买/提交订单/确认下单/开通免密支付/找人付) without the user's " +
        "explicit confirmation in the current task. A short reply like \"好/嗯\" is NOT confirmation. " +
        "If the screen shows a checkout/payment/order page (including one left over from an earlier task), " +
        "first compare the items, quantity and amount with the user's goal; if they do not match, use `say` " +
        "to tell the user and ask how to proceed instead of paying."
    }

    static func blockedMessage(label: String) -> String {
        "检测到敏感支付/下单按钮「\(label)」，未经用户明确确认不能点击；已拦截，等待用户确认"
    }

    static func blockedUserCaption(label: String) -> String {
        "检测到「\(label)」按钮，需要你明确确认是否支付后再执行"
    }

    static func blockedFailureMessage(label: String) -> String {
        "需要用户确认支付：检测到「\(label)」按钮，已拦截点击（未执行）"
    }

    static func riskContextModelInstruction(visibleLabels: [String]) -> String {
        let labels = visibleLabels.joined(separator: " / ")
        return "[PAYMENT SAFETY] The current screen shows payment/order controls (\(labels)). " +
        "The user's goal does not explicitly authorize paying or ordering. Do NOT tap them. " +
        "If this looks like a checkout/order page (especially one left over from a previous task), " +
        "compare the items, quantity and total amount with the user's goal; if anything does not match, " +
        "use `say` to tell the user what you see and ask, instead of paying."
    }
}

// MARK: - iCTRL page_source 解析

/// 解析 iCTRL `page_source` 返回：
/// - `source`：AX 树文本，每行形如 `Button, label: '极速支付', value: '…', id: '…', {{x, y}, {w, h}}`（points）
/// - `ocr_items`：树过薄/为空时 runner 自动附带的 OCR 回退节点（x/y/width/height/center_x/center_y，points）
enum PaymentPageSourceParser {
    private static let frameRegex = try! NSRegularExpression(
        pattern: "\\{\\{\\s*(-?[0-9]+(?:\\.[0-9]+)?)\\s*,\\s*(-?[0-9]+(?:\\.[0-9]+)?)\\s*\\}\\s*,\\s*\\{\\s*(-?[0-9]+(?:\\.[0-9]+)?)\\s*,\\s*(-?[0-9]+(?:\\.[0-9]+)?)\\s*\\}\\}"
    )
    private static let labelRegex = try! NSRegularExpression(pattern: ", label: '([^']*)'")
    private static let valueRegex = try! NSRegularExpression(pattern: ", value: '([^']*)'")
    private static let idRegex = try! NSRegularExpression(pattern: ", id: '([^']*)'")

    struct Parsed {
        var nodes: [PaymentPageNode]
        /// 响应里是否包含可判读的数据结构（`source` 字符串或 `ocr_items` 数组）。
        var hadReadablePayload: Bool
        /// 是否存在至少一个带文本的节点；只有图标/空树时为 false（按 unknown 降级）。
        var hasLabelledNode: Bool
        var channelRecommendedOCR: Bool
    }

    static func parse(response: [String: Any]) -> Parsed {
        var nodes: [PaymentPageNode] = []
        let sourceString = response["source"] as? String
        let ocrItems = response["ocr_items"] as? [Any]
        let hadPayload = sourceString != nil || ocrItems != nil

        if let source = sourceString, !source.isEmpty {
            for line in source.split(separator: "\n", omittingEmptySubsequences: true) {
                let lineStr = String(line)
                guard let frame = parseFrame(lineStr) else { continue }
                let label = firstMatch(labelRegex, in: lineStr) ?? ""
                let value = firstMatch(valueRegex, in: lineStr) ?? ""
                let ident = firstMatch(idRegex, in: lineStr) ?? ""
                let primary = !label.isEmpty ? label : (!value.isEmpty ? value : ident)
                let extras = [label, value, ident].filter { !$0.isEmpty && $0 != primary }.joined(separator: " ")
                if !primary.isEmpty || !extras.isEmpty {
                    nodes.append(PaymentPageNode(label: primary, frame: frame, extraText: extras))
                }
            }
        }

        if let ocrItems {
            for item in ocrItems {
                guard let dict = item as? [String: Any],
                      let label = dict["label"] as? String, !label.isEmpty else { continue }
                let frame = parseOCRFrames(dict)
                guard let frame else { continue }
                nodes.append(PaymentPageNode(label: label, frame: frame))
            }
        }

        var recommendsOCR = false
        if let channel = response["channel"] as? [String: Any],
           let rec = channel["recommended"] as? String,
           rec.lowercased() == "ocr" {
            recommendsOCR = true
        }

        return Parsed(nodes: nodes,
                      hadReadablePayload: hadPayload,
                      hasLabelledNode: nodes.contains(where: { !$0.label.isEmpty }),
                      channelRecommendedOCR: recommendsOCR)
    }

    private static func parseFrame(_ line: String) -> PaymentFrame? {
        let ns = line as NSString
        guard let m = frameRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 5 else { return nil }
        func val(_ idx: Int) -> Double? {
            Double(ns.substring(with: m.range(at: idx)))
        }
        guard let x = val(1), let y = val(2), let w = val(3), let h = val(4) else { return nil }
        return PaymentFrame(x: x, y: y, width: w, height: h)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in line: String) -> String? {
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func parseOCRFrames(_ dict: [String: Any]) -> PaymentFrame? {
        func num(_ key: String) -> Double? {
            if let d = dict[key] as? Double { return d }
            if let i = dict[key] as? Int { return Double(i) }
            if let n = dict[key] as? NSNumber { return n.doubleValue }
            if let s = dict[key] as? String { return Double(s) }
            return nil
        }
        if let x = num("x"), let y = num("y"), let w = num("width"), let h = num("height") {
            return PaymentFrame(x: x, y: y, width: w, height: h)
        }
        if let cx = num("center_x"), let cy = num("center_y") {
            // 只有中心点时给一个保守的小矩形，保证容差内能命中。
            let half = 8.0
            return PaymentFrame(x: cx - half, y: cy - half, width: half * 2, height: half * 2)
        }
        return nil
    }
}
