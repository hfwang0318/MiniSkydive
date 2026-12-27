import Foundation

final class ConversationMemory {
    struct Turn: Equatable, Sendable {
        let role: String
        let text: String
        let frame: ScreenSnapshot?
        let ts: Date

        init(role: String, text: String, frame: ScreenSnapshot? = nil, ts: Date = Date()) {
            self.role = role
            self.text = text
            self.frame = frame
            self.ts = ts
        }
    }

    private let maxTurnsBeforeCompaction: Int
    private let keepRecentImages: Int
    private let lock = NSLock()
    private var turns: [Turn] = []
    private var archivedSummaryLines: [String] = []

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    init(maxTurnsBeforeCompaction: Int = 28, keepRecentImages: Int = 6) {
        self.maxTurnsBeforeCompaction = maxTurnsBeforeCompaction
        self.keepRecentImages = keepRecentImages
    }

    func clear() {
        lock.lock()
        turns.removeAll()
        archivedSummaryLines.removeAll()
        lock.unlock()
    }

    func appendUser(_ text: String, frame: ScreenSnapshot? = nil) {
        lock.lock()
        turns.append(Turn(role: "user", text: text, frame: frame))
        compactIfNeededLocked()
        lock.unlock()
    }

    func appendAssistant(_ text: String) {
        lock.lock()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        turns.append(Turn(role: "assistant", text: trimmed.isEmpty ? "noop" : text))
        compactIfNeededLocked()
        lock.unlock()
    }

    func recordUserCancellation(reason: String) {
        lock.lock()
        turns.append(Turn(
            role: "user",
            text: "[USER STOPPED TASK (\(reason))] The user explicitly interrupted the previous task. Do NOT resume or repeat it."
        ))
        turns.append(Turn(
            role: "assistant",
            text: "Understood — stopped immediately and will wait for new instructions."
        ))
        lock.unlock()
    }

    private func compactIfNeededLocked() {
        if turns.count <= maxTurnsBeforeCompaction { return }
        let targetKeep = max(maxTurnsBeforeCompaction / 2, 8)
        while turns.count >= targetKeep + 2 {
            let u = turns.removeFirst()
            let a: Turn? = (!turns.isEmpty && turns[0].role == "assistant") ? turns.removeFirst() : nil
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

        // Only attach raw base64 image payloads for the most recent `keepRecentImages` visual turns
        let imageTurnIndices = turns.enumerated().compactMap { idx, turn -> Int? in
            turn.frame != nil ? idx : nil
        }
        let activeImageSet = Set(imageTurnIndices.suffix(keepRecentImages))

        for (idx, turn) in turns.enumerated() {
            if turn.role == "user", let frame = turn.frame, activeImageSet.contains(idx) {
                let b64 = frame.jpegData.base64EncodedString()
                messages.append(ChatMessage(role: .user, text: turn.text, imageJPEGBase64: b64))
            } else {
                let note: String
                if let frame = turn.frame {
                    note = "\(turn.text)\n[Historical screenshot seq=\(frame.sequence) (\(frame.pixelWidth)x\(frame.pixelHeight))]"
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
}
