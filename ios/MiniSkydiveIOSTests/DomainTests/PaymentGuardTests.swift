import XCTest
@testable import MiniSkydiveIOS

final class PaymentGuardTests: XCTestCase {

    // MARK: - 敏感按钮文案

    func testSensitiveSubmitLabelsAreDetected() {
        let positives = [
            "极速支付", "立即支付", "确认支付", "去支付", "立即付款", "确认付款",
            "找人付", "付款", "支付", "立即购买", "提交订单", "确认下单",
            "开通免密支付", "立即下单", "确认购买", "Pay now", "Place Order", "Buy Now"
        ]
        for label in positives {
            XCTAssertTrue(PaymentGuard.isSensitiveLabel(label), "应判为敏感支付/下单按钮：\(label)")
        }
    }

    func testNonSubmitAndSettingsLabelsAreNotSensitive() {
        let negatives = [
            "支付设置", "支付方式", "支付密码", "支付管理", "支付详情", "支付记录",
            "支付宝", "微信支付", "免密支付", "已支付", "待支付", "支付成功", "支付中",
            "Apple Pay", "Payment Methods", "加入购物车", "提交", "结算明细", "返回", ""
        ]
        for label in negatives {
            XCTAssertFalse(PaymentGuard.isSensitiveLabel(label), "不应判为敏感按钮：\(label)")
        }
    }

    // MARK: - 目标显式确认判定

    func testExplicitPaymentGoalsAreConfirmed() {
        let confirmed = [
            "确认支付", "去支付", "立即支付", "点支付", "付款", "立即付款", "确认付款",
            "立即购买", "帮我提交订单", "确认下单", "去结算并支付", "confirm payment",
            "pay now", "confirm order", "place order", "buy now", "完成支付"
        ]
        for goal in confirmed {
            XCTAssertTrue(PaymentGuard.goalExplicitlyConfirmsPayment(goal), "应视为明确确认：\(goal)")
        }
    }

    func testOrdinaryShoppingAndAmbiguousRepliesAreNotConfirmed() {
        let notConfirmed = [
            "在美团买一个粑粑柑",
            "在美团买点宝宝柑",
            "好，去街上",
            "好",
            "嗯",
            "好的",
            "看一下地址",
            "打开支付设置",
            "支付方式有哪些",
            "帮我看看支付成功了吗",
            "查看订单状态",
            "刚才下单成功了吗",
            "how much is the checkout total",
            "open settings"
        ]
        for goal in notConfirmed {
            XCTAssertFalse(PaymentGuard.goalExplicitlyConfirmsPayment(goal), "不应视为支付确认：\(goal)")
        }
    }

    func testRiskContextIsBroaderThanExplicitConfirmation() {
        XCTAssertTrue(PaymentGuard.goalMentionsPaymentRisk("查看订单状态"))
        XCTAssertTrue(PaymentGuard.goalMentionsPaymentRisk("确认支付"))
        XCTAssertTrue(PaymentGuard.goalMentionsPaymentRisk("checkout page"))
        XCTAssertFalse(PaymentGuard.goalMentionsPaymentRisk("在美团买一个粑粑柑"))
        XCTAssertFalse(PaymentGuard.goalMentionsPaymentRisk("好，去街上"))
        XCTAssertFalse(PaymentGuard.goalMentionsPaymentRisk("打开备忘录"))
    }

    // MARK: - 页面节点命中

    func testMatchFindsSmallestSensitiveFrameUnderPoint() {
        let nodes = [
            PaymentPageNode(label: "结算页", frame: PaymentFrame(x: 0, y: 0, width: 390, height: 844)),
            PaymentPageNode(label: "极速支付", frame: PaymentFrame(x: 300, y: 800, width: 70, height: 44)),
            PaymentPageNode(label: "找人付", frame: PaymentFrame(x: 290, y: 795, width: 90, height: 55)),
            PaymentPageNode(label: "加入购物车", frame: PaymentFrame(x: 20, y: 800, width: 120, height: 44))
        ]
        let match = PaymentGuard.match(nodes: nodes, pointX: 338, pointY: 822)
        XCTAssertEqual(match?.label, "极速支付", "重叠时取面积最小（最内层）的敏感节点")
        XCTAssertNil(PaymentGuard.match(nodes: nodes, pointX: 80, pointY: 822), "加入购物车不是敏感按钮")
        XCTAssertNotNil(PaymentGuard.match(nodes: nodes, pointX: 294, pointY: 822),
                        "小容差内点到按钮边缘仍算命中")
        XCTAssertNil(PaymentGuard.match(nodes: nodes, pointX: 200, pointY: 400))
    }

    func testVisibleSensitiveLabelsAreDedupedAndBounded() {
        let nodes = [
            PaymentPageNode(label: "极速支付", frame: PaymentFrame(x: 0, y: 0, width: 10, height: 10)),
            PaymentPageNode(label: "极速支付", frame: PaymentFrame(x: 20, y: 0, width: 10, height: 10)),
            PaymentPageNode(label: "加入购物车", frame: PaymentFrame(x: 40, y: 0, width: 10, height: 10)),
            PaymentPageNode(label: "提交订单", frame: PaymentFrame(x: 60, y: 0, width: 10, height: 10))
        ]
        XCTAssertEqual(PaymentGuard.visibleSensitiveLabels(in: nodes), ["极速支付", "提交订单"])
    }

    // MARK: - page_source 响应解析

    func testParseAXTextTreeNodesWithFrames() {
        let response: [String: Any] = [
            "format": "text",
            "source": """
            Application, label: '美团', {{0, 0}, {390, 844}}
              Other, {{0, 0}, {390, 844}}
                Button, label: '加入购物车', id: 'add_cart', {{20, 800}, {120, 44}}
                Button, label: '极速支付', {{300, 800}, {70, 44}}
            """,
            "coordinate_space": "points"
        ]
        let parsed = PaymentPageSourceParser.parse(response: response)
        XCTAssertTrue(parsed.hadReadablePayload)
        XCTAssertTrue(parsed.hasLabelledNode)
        XCTAssertEqual(parsed.nodes.count, 3, "只保留带文本节点（无 label/value/id 的容器行跳过）")
        let pay = parsed.nodes.first { $0.label == "极速支付" }
        XCTAssertEqual(pay?.frame, PaymentFrame(x: 300, y: 800, width: 70, height: 44))
        let cart = parsed.nodes.first { $0.label == "加入购物车" }
        XCTAssertEqual(cart?.extraText, "add_cart")
        XCTAssertNotNil(PaymentGuard.match(nodes: parsed.nodes, pointX: 338, pointY: 822))
    }

    func testParseOCRItemsFallbackWhenTreeIsThin() {
        let response: [String: Any] = [
            "source": "",
            "ocr_items": [
                ["label": "极速支付", "x": 300.0, "y": 800.0, "width": 70.0, "height": 44.0,
                 "center_x": 335.0, "center_y": 822.0, "source": "ocr"]
            ]
        ]
        let parsed = PaymentPageSourceParser.parse(response: response)
        XCTAssertTrue(parsed.hadReadablePayload)
        XCTAssertTrue(parsed.hasLabelledNode)
        XCTAssertEqual(parsed.nodes.count, 1)
        XCTAssertNotNil(PaymentGuard.match(nodes: parsed.nodes, pointX: 335, pointY: 822))
    }

    func testParseResponseWithoutPayloadIsNotReadable() {
        let parsed = PaymentPageSourceParser.parse(response: ["message": "oops"])
        XCTAssertFalse(parsed.hadReadablePayload)
        XCTAssertFalse(parsed.hasLabelledNode)
        XCTAssertTrue(parsed.nodes.isEmpty)
    }

    func testBlockedGuidanceContainsPaymentKeywords() {
        let instruction = PaymentGuard.blockedModelInstruction(label: "极速支付")
        XCTAssertTrue(instruction.contains("[PAYMENT BLOCKED]"))
        XCTAssertTrue(instruction.contains("极速支付"))
        XCTAssertTrue(instruction.contains("NOT executed"))
        XCTAssertTrue(PaymentGuard.blockedUserCaption(label: "极速支付").contains("需要你明确确认"))
        XCTAssertTrue(PaymentGuard.blockedFailureMessage(label: "极速支付").contains("需要用户确认支付"))
    }
}
