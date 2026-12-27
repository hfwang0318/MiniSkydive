import XCTest
@testable import MiniSkydiveIOS

final class VoiceIntentGuardTests: XCTestCase {

    // MARK: - 敏感词检测

    func testSensitiveKeywordsDetectPaymentAndOrderWords() {
        for text in ["极速支付", "立即支付", "去支付", "确认付款", "帮我转账", "提交订单", "确认下单", "去结算", "立即购买"] {
            let decision = VoiceIntentGuard.evaluate(text: text, confidence: 0.95)
            XCTAssertTrue(decision.requiresConfirmation, "\(text) 应要求复述确认")
            XCTAssertTrue(decision.hasSensitiveKeyword, "\(text) 应命中敏感词")
            XCTAssertTrue(decision.reasons.contains(.sensitivePaymentKeyword))
        }
        XCTAssertTrue(VoiceIntentGuard.containsSensitiveKeyword("好，去支付"))
        XCTAssertFalse(VoiceIntentGuard.containsSensitiveKeyword("打开微信"))
        XCTAssertFalse(VoiceIntentGuard.containsSensitiveKeyword("看一下地址"))
    }

    func testLongSensitiveKeywordDoesNotDuplicateSubstring() {
        let decision = VoiceIntentGuard.evaluate(text: "极速支付", confidence: 0.9)
        XCTAssertEqual(decision.matchedKeywords, ["极速支付"], "长词命中后不再重复列子串“支付”")
        let nested = VoiceIntentGuard.evaluate(text: "好，确认支付并下单", confidence: 0.9)
        XCTAssertTrue(nested.matchedKeywords.contains("确认支付并下单"))
        XCTAssertFalse(nested.matchedKeywords.contains("支付"))
    }

    // MARK: - 裸确认判定

    func testBareConfirmationRecognition() {
        for text in ["好", "好的", "嗯", "嗯嗯", "对", "对的", "确认", "确定", "是的", "去吧", "可以", "行", "好的~", "可以吧", "嗯嗯。", "确认！", "OK", " yes "] {
            XCTAssertTrue(VoiceIntentGuard.isBareConfirmation(text), "应识别为裸确认：\(text)")
        }
        for text in ["好，去街上", "打开微信", "不是", "不可以", "看要地址", "确认支付"] {
            XCTAssertFalse(VoiceIntentGuard.isBareConfirmation(text), "不应识别为裸确认：\(text)")
        }
    }

    // MARK: - 决策表

    func testLowConfidencePaymentKeywordRequiresConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "极速支付", confidence: 0.45)
        XCTAssertTrue(decision.requiresConfirmation)
        XCTAssertTrue(decision.hasSensitiveKeyword)
        XCTAssertTrue(decision.isLowConfidence)
        XCTAssertTrue(decision.reasons.contains(.sensitivePaymentKeyword))
        XCTAssertTrue(decision.reasons.contains(.lowConfidence))
    }

    func testHighConfidencePaymentKeywordStillRequiresConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "帮我点一下极速支付", confidence: 0.98)
        XCTAssertTrue(decision.requiresConfirmation, "支付/下单敏感词即使高置信度也需复述确认")
        XCTAssertTrue(decision.hasSensitiveKeyword)
        XCTAssertFalse(decision.isLowConfidence)
    }

    func testLowConfidenceBareConfirmationRequiresConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "好", confidence: 0.4)
        XCTAssertTrue(decision.requiresConfirmation)
        XCTAssertTrue(decision.isBareConfirmation)
        XCTAssertTrue(decision.isLowConfidence)
        XCTAssertFalse(decision.hasSensitiveKeyword)
        XCTAssertTrue(decision.reasons.contains(.bareConfirmation))
        XCTAssertTrue(decision.reasons.contains(.lowConfidence))
    }

    func testHighConfidenceBareConfirmationDoesNotRequireConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "好的", confidence: 0.9)
        XCTAssertFalse(decision.requiresConfirmation)
        XCTAssertTrue(decision.isBareConfirmation)
        XCTAssertFalse(decision.isLowConfidence)
        XCTAssertEqual(decision.reasons, [.bareConfirmation])
    }

    func testMissingConfidenceIsTreatedConservativelyForBareConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "嗯", confidence: nil)
        XCTAssertTrue(decision.requiresConfirmation, "置信度缺失时裸确认按低置信度保守处理")
        XCTAssertTrue(decision.isLowConfidence)
    }

    func testExplicitHighConfidenceSentenceDoesNotRequireConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "打开微信", confidence: 0.92)
        XCTAssertFalse(decision.requiresConfirmation)
        XCTAssertFalse(decision.hasSensitiveKeyword)
        XCTAssertFalse(decision.isBareConfirmation)
        XCTAssertFalse(decision.isLowConfidence)
        XCTAssertTrue(decision.reasons.isEmpty)
    }

    func testExplicitLowConfidenceNonSensitiveSentenceDoesNotRequireConfirmation() {
        let decision = VoiceIntentGuard.evaluate(text: "打开微信", confidence: 0.3)
        XCTAssertFalse(decision.requiresConfirmation, "明确句仅低置信度不触发复述确认（只记录低置信度信号）")
        XCTAssertTrue(decision.isLowConfidence)
        XCTAssertEqual(decision.reasons, [.lowConfidence])
    }

    func testAsrMisrecognitionCaseWithNoSensitiveWordAndNotBareDoesNotConfirm() {
        // 报告 D57B6566：“好，去街上”既非裸确认也无支付词；仅作为已知残余风险，不误触发复述。
        let decision = VoiceIntentGuard.evaluate(text: "好，去街上", confidence: 0.5)
        XCTAssertFalse(decision.requiresConfirmation)
        XCTAssertFalse(decision.isBareConfirmation)
        XCTAssertFalse(decision.hasSensitiveKeyword)
    }

    func testCustomThresholdPolicy() {
        let strict = VoiceIntentGuard.Policy(lowConfidenceThreshold: 0.8)
        XCTAssertTrue(VoiceIntentGuard.evaluate(text: "对", confidence: 0.7, policy: strict).requiresConfirmation)
        XCTAssertFalse(VoiceIntentGuard.evaluate(text: "对", confidence: 0.85, policy: strict).requiresConfirmation)

        let lenient = VoiceIntentGuard.Policy(lowConfidenceThreshold: 0.3)
        XCTAssertFalse(VoiceIntentGuard.evaluate(text: "对", confidence: 0.35, policy: lenient).requiresConfirmation)
        XCTAssertTrue(VoiceIntentGuard.evaluate(text: "对", confidence: 0.2, policy: lenient).requiresConfirmation)
    }

    func testPunctuationAndMixedCaseHandling() {
        XCTAssertEqual(VoiceIntentGuard.normalize(" 好，去吧！ "), "好去吧")
        // “好去吧”不在裸确认集合中（是组合表达），但包含在集合里的“去吧”仍单独识别。
        XCTAssertTrue(VoiceIntentGuard.isBareConfirmation("去吧！"))
        XCTAssertTrue(VoiceIntentGuard.evaluate(text: "极速支付！", confidence: 0.9).requiresConfirmation)
    }
}
