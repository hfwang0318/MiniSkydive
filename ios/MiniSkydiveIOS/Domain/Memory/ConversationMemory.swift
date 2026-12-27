import Foundation

final class ConversationMemory {
    /// 单帧图片的 base64 惰性缓存：同一 `ScreenSnapshot` 只编码一次，多次 `buildOpenAIMessages` 复用；
    /// 旧帧被降级为文本或跨任务淘汰后调用 `release()` 释放字符串内存。
    final class ImageBase64Cache: @unchecked Sendable {
        private let data: Data
        private let lock = NSLock()
        private var cached: String?
        private var encodeCount = 0

        init(data: Data) {
            self.data = data
        }

        /// 返回 base64 字符串与「本次是否真正执行了编码」。
        func base64() -> (value: String, didEncode: Bool) {
            lock.lock()
            if let cached {
                lock.unlock()
                return (cached, false)
            }
            lock.unlock()

            let encoded = data.base64EncodedString()

            lock.lock()
            if let cached {
                lock.unlock()
                return (cached, false)
            }
            cached = encoded
            encodeCount += 1
            lock.unlock()
            return (encoded, true)
        }

        func release() {
            lock.lock()
            cached = nil
            lock.unlock()
        }

        var encodingCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return encodeCount
        }
    }

    struct Turn: Equatable, Sendable {
        let role: String
        let text: String
        let frame: ScreenSnapshot?
        let ts: Date
        /// 所属任务代次：`beginNewTask` 递增；0 表示未启用任务边界的旧调用路径。
        let taskGeneration: Int
        private let imageCache: ImageBase64Cache?

        init(role: String,
             text: String,
             frame: ScreenSnapshot? = nil,
             ts: Date = Date(),
             taskGeneration: Int = 0) {
            self.role = role
            self.text = text
            self.frame = frame
            self.ts = ts
            self.taskGeneration = taskGeneration
            self.imageCache = frame.map { ImageBase64Cache(data: $0.jpegData) }
        }

        static func == (lhs: Turn, rhs: Turn) -> Bool {
            lhs.role == rhs.role
                && lhs.text == rhs.text
                && lhs.frame == rhs.frame
                && lhs.ts == rhs.ts
                && lhs.taskGeneration == rhs.taskGeneration
        }

        fileprivate func cachedBase64() -> (value: String, didEncode: Bool)? {
            imageCache?.base64()
        }

        fileprivate func releaseImageCache() {
            imageCache?.release()
        }
    }

    /// 默认保留的带图轮数（≤6 张，见报告 §6）。
    static let defaultKeepRecentImages = 6

    /// 新任务边界提示：只保留跨任务文本上下文的参考价值，明确禁止沿用上一任务的购物车/结算流程。
    static let newTaskBoundaryPromptPrefix = "[NEW TASK]"

    private let maxTurnsBeforeCompaction: Int
    private let keepRecentImages: Int
    private let lock = NSLock()
    private var turns: [Turn] = []
    private var archivedSummaryLines: [String] = []
    private var taskGeneration = 0
    private var currentTaskGoal: String?
    private var base64EncodeCount = 0

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    init(maxTurnsBeforeCompaction: Int = 28, keepRecentImages: Int = ConversationMemory.defaultKeepRecentImages) {
        self.maxTurnsBeforeCompaction = maxTurnsBeforeCompaction
        self.keepRecentImages = max(0, keepRecentImages)
    }

    func clear() {
        lock.lock()
        turns.removeAll()
        archivedSummaryLines.removeAll()
        taskGeneration = 0
        currentTaskGoal = nil
        base64EncodeCount = 0
        lock.unlock()
    }

    /// 标记新任务开始（跨任务记忆边界）：
    /// - 之前任务的截图不再作为模型输入图片（降级为文本占位，并提示上一任务截图为旧上下文）；
    /// - 保留跨任务文本对话与归档摘要（供“看地址”类延续语境），但插入 `[NEW TASK]` 边界提示，
    ///   明确要求以当前截图与用户新目标核对商品/金额，不沿用上一任务的购物车/结算页面；
    /// - 旧任务帧的 base64 缓存立即释放。
    ///
    /// 旧调用方不调用此方法时行为与原先完全一致（不自动插入边界）。
    func beginNewTask(goal: String) {
        lock.lock()
        taskGeneration += 1
        let newGeneration = taskGeneration
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        currentTaskGoal = trimmed.isEmpty ? nil : trimmed
        for turn in turns where turn.taskGeneration < newGeneration {
            turn.releaseImageCache()
        }
        lock.unlock()
    }

    func appendUser(_ text: String, frame: ScreenSnapshot? = nil) {
        lock.lock()
        turns.append(Turn(role: "user", text: text, frame: frame, taskGeneration: taskGeneration))
        compactIfNeededLocked()
        lock.unlock()
    }

    func appendAssistant(_ text: String) {
        lock.lock()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        turns.append(Turn(
            role: "assistant",
            text: trimmed.isEmpty ? "noop" : text,
            taskGeneration: taskGeneration
        ))
        compactIfNeededLocked()
        lock.unlock()
    }

    func recordUserCancellation(reason: String) {
        lock.lock()
        turns.append(Turn(
            role: "user",
            text: "[USER STOPPED TASK (\(reason))] The user explicitly interrupted the previous task. Do NOT resume or repeat it.",
            taskGeneration: taskGeneration
        ))
        turns.append(Turn(
            role: "assistant",
            text: "Understood — stopped immediately and will wait for new instructions.",
            taskGeneration: taskGeneration
        ))
        lock.unlock()
    }

    private func compactIfNeededLocked() {
        if turns.count <= maxTurnsBeforeCompaction { return }
        let targetKeep = max(maxTurnsBeforeCompaction / 2, 8)
        while turns.count >= targetKeep + 2 {
            let u = turns.removeFirst()
            let a: Turn? = (!turns.isEmpty && turns[0].role == "assistant") ? turns.removeFirst() : nil
            u.releaseImageCache()
            a?.releaseImageCache()
            let ts = Self.timeFormatter.string(from: u.ts)
            let firstModeFree = u.text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
                .first(where: { !$0.hasPrefix("[MODE:") })
            let uShort = String((firstModeFree ?? u.text).prefix(110))
            let aShort: String
            if let aText = a?.text {
                aShort = String(aText.replacingOccurrences(of: "\n", with: "; ").prefix(110))
            } else {
                aShort = ""
            }
            archivedSummaryLines.append("- [\(ts)] user: \(uShort) -> agent: \(aShort)")
        }
        if archivedSummaryLines.count > 40 {
            let drop = archivedSummaryLines.count - 40
            archivedSummaryLines.removeFirst(drop)
        }
    }

    func buildOpenAIMessages() -> [ChatMessage] {
        lock.lock()
        defer { lock.unlock() }

        var messages: [ChatMessage] = []
        messages.append(ChatMessage(role: .system, text: MobilePrompts.systemPrompt))

        if !archivedSummaryLines.isEmpty {
            let summary = "[ARCHIVED PHONE MEMORY SUMMARY]\n" + archivedSummaryLines.joined(separator: "\n")
            messages.append(ChatMessage(role: .user, text: summary))
            messages.append(ChatMessage(role: .assistant, text: "Acknowledged prior phone history."))
        }

        let boundaryGeneration = taskGeneration
        let hasBoundary = boundaryGeneration > 0
        if hasBoundary {
            let goalSuffix = currentTaskGoal.map { " Current goal: \($0)." } ?? ""
            let boundary = "\(Self.newTaskBoundaryPromptPrefix) 上一任务已结束，以下历史仅作参考；" +
                "不要沿用上一任务的购物车/结算页面或未完成流程，必须以当前截图与用户新目标为准核对商品/金额后再行动。" +
                goalSuffix
            messages.append(ChatMessage(role: .user, text: boundary))
        }

        // Only attach raw base64 image payloads for the most recent `keepRecentImages` visual turns
        // of the current task (when a task boundary has been marked); legacy calls keep old behavior.
        let imageTurnIndices: [Int]
        if hasBoundary {
            imageTurnIndices = turns.enumerated().compactMap { idx, turn in
                (turn.frame != nil && turn.taskGeneration == boundaryGeneration) ? idx : nil
            }
        } else {
            imageTurnIndices = turns.enumerated().compactMap { idx, turn -> Int? in
                turn.frame != nil ? idx : nil
            }
        }
        let activeImageSet = Set(imageTurnIndices.suffix(keepRecentImages))

        for (idx, turn) in turns.enumerated() {
            if turn.role == "user", let frame = turn.frame, activeImageSet.contains(idx) {
                let cached = turn.cachedBase64() ?? (value: frame.jpegData.base64EncodedString(), didEncode: false)
                if cached.didEncode {
                    base64EncodeCount += 1
                }
                messages.append(ChatMessage(role: .user, text: turn.text, imageJPEGBase64: cached.value))
            } else {
                let note: String
                if let frame = turn.frame {
                    let previousTaskNote = (hasBoundary && turn.taskGeneration < boundaryGeneration)
                        ? " [previous task screenshot omitted]"
                        : ""
                    note = "\(turn.text)\n[Historical screenshot seq=\(frame.sequence) (\(frame.pixelWidth)x\(frame.pixelHeight))]\(previousTaskNote)"
                    if !activeImageSet.contains(idx) {
                        // 该帧已不在最近图片窗口内（或属于上一任务），不会再次作为图片发送，释放缓存。
                        turn.releaseImageCache()
                    }
                } else {
                    note = turn.text
                }
                let role = ChatMessage.Role(rawValue: turn.role) ?? .user
                messages.append(ChatMessage(role: role, text: note))
            }
        }
        return messages
    }

    var turnCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return turns.count
    }

    var archivedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return archivedSummaryLines.count
    }

    /// 当前任务代次（`beginNewTask` 调用次数）。
    var currentTaskGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return taskGeneration
    }

    /// 是否已标记过任务边界。
    var hasTaskBoundary: Bool { currentTaskGeneration > 0 }

    /// 图片 base64 实际编码次数（测试钩子：验证多轮/多次构建同一帧只编码一次）。
    var base64EncodingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return base64EncodeCount
    }
}
