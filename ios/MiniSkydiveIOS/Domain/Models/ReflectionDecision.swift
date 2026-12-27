import Foundation

struct ReflectionDecision: Equatable, Sendable {
    var taskCompleted: Bool
    var shouldContinue: Bool
    var nextActionPlan: String

    init(taskCompleted: Bool = false, shouldContinue: Bool = false, nextActionPlan: String = "") {
        self.taskCompleted = taskCompleted
        self.shouldContinue = shouldContinue
        self.nextActionPlan = nextActionPlan
    }

    static let fallback = ReflectionDecision(taskCompleted: false, shouldContinue: false, nextActionPlan: "")

    /// 宽松解析模型返回的 JSON（允许 ```json 围栏、前后说明文字、缺字段默认 false/空）。
    static func parse(_ raw: String) -> ReflectionDecision {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```json") {
            cleaned.removeFirst("```json".count)
        } else if cleaned.hasPrefix("```") {
            cleaned.removeFirst("```".count)
        }
        if cleaned.hasSuffix("```") {
            cleaned.removeLast("```".count)
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"),
              start < end else {
            return .fallback
        }
        let jsonText = String(cleaned[start...end])
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            return .fallback
        }

        let completed = boolValue(dict["task_completed"])
        let cont = boolValue(dict["should_continue"]) && !completed
        let plan: String
        if let value = dict["next_action_plan"], !(value is NSNull) {
            if let s = value as? String {
                plan = s.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let n = value as? NSNumber {
                plan = n.stringValue
            } else {
                plan = ""
            }
        } else {
            plan = ""
        }
        return ReflectionDecision(taskCompleted: completed, shouldContinue: cont, nextActionPlan: plan)
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower == "true" || lower == "1" || lower == "yes"
        }
        return false
    }
}
