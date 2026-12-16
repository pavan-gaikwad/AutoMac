import Foundation

/// A single completed user <-> AutoMac interaction stored in rolling conversation memory.
public struct ConversationTurn: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let userMessage: String
    public let resolvedGoal: String?
    public let assistantResponse: String
    public let isInformational: Bool
    public let activeAppName: String?
    public let activeWindowTitle: String?
    public let actionsTaken: [String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        userMessage: String,
        resolvedGoal: String? = nil,
        assistantResponse: String,
        isInformational: Bool = false,
        activeAppName: String? = nil,
        activeWindowTitle: String? = nil,
        actionsTaken: [String] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.userMessage = userMessage
        self.resolvedGoal = resolvedGoal
        self.assistantResponse = assistantResponse
        self.isInformational = isInformational
        self.activeAppName = activeAppName
        self.activeWindowTitle = activeWindowTitle
        self.actionsTaken = actionsTaken
    }
}

/// Rolling multi-turn conversation memory helpers shared across the Fast OS Lane, Visual Lane,
/// Query Micro-Extractor, Task Planner, and Answer LLM.
public enum ConversationMemory {
    /// Default rolling conversation freshness window (20 minutes).
    public static let defaultMaxAge: TimeInterval = 20 * 60
    /// Maximum turns retained in memory.
    public static let maxStoredTurns: Int = 12

    /// Filters turns to the active rolling window (oldest -> newest).
    public static func recentTurns(
        from history: [ConversationTurn],
        now: Date = Date(),
        maxAge: TimeInterval = defaultMaxAge,
        maxTurns: Int = 6
    ) -> [ConversationTurn] {
        let fresh = history.filter { turn in
            let age = now.timeIntervalSince(turn.timestamp)
            return age <= maxAge
        }
        if fresh.count <= maxTurns {
            return fresh
        }
        return Array(fresh.suffix(maxTurns))
    }

    /// Formats recent conversation turns as a compact context block for Decision Models,
    /// Task Planner, and the Query Micro-Extractor.
    public static func formattedContextBlock(
        from history: [ConversationTurn],
        maxTurns: Int = 6
    ) -> String? {
        let turns = history.suffix(maxTurns)
        guard !turns.isEmpty else { return nil }

        var lines: [String] = [
            "RECENT CONVERSATION (oldest -> newest; use this to resolve follow-ups like \"this\", \"that\", \"it\", \"another one\", \"similar\"):"
        ]
        for turn in turns {
            var contextTags: [String] = []
            if let app = turn.activeAppName, !app.isEmpty {
                contextTags.append("App: \(app)")
            }
            if let window = turn.activeWindowTitle, !window.isEmpty {
                let shortWin = window.count > 90 ? String(window.prefix(90)) + "…" : window
                contextTags.append("Window: \"\(shortWin)\"")
            }
            let tagSuffix = contextTags.isEmpty ? "" : " [\(contextTags.joined(separator: " | "))]"
            lines.append("- User: \"\(turn.userMessage)\"\(tagSuffix)")
            if let resolved = turn.resolvedGoal, !resolved.isEmpty, resolved.caseInsensitiveCompare(turn.userMessage) != .orderedSame {
                lines.append("  Resolved: \"\(resolved)\"")
            }
            let responseSummary = turn.assistantResponse.trimmingCharacters(in: .whitespacesAndNewlines)
            if !responseSummary.isEmpty {
                let shortResp = responseSummary.count > 220 ? String(responseSummary.prefix(220)) + "…" : responseSummary
                lines.append("  AutoMac: \"\(shortResp)\"")
            } else if !turn.actionsTaken.isEmpty {
                lines.append("  AutoMac actions: \(turn.actionsTaken.prefix(3).joined(separator: "; "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// True when the user explicitly asks to clear/reset the conversation context.
    public static func isResetCommand(_ transcript: String) -> Bool {
        let normalized = transcript
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let resetPhrases: Set<String> = [
            "new conversation",
            "start a new conversation",
            "start new conversation",
            "reset conversation",
            "clear conversation",
            "forget conversation",
            "forget that",
            "new chat",
            "start a new chat",
            "clear chat",
            "reset chat",
            "clear memory",
            "reset memory",
            "start fresh",
            "start over"
        ]
        return resetPhrases.contains(normalized)
    }

    /// Heuristic detector for follow-up / anaphoric utterances that refer to previous turns or
    /// the currently open media/page (e.g. "find another set similar to this and play it",
    /// "play something else by them", "tell me more about it", "actually play faster ones").
    public static func needsContextualResolution(
        _ transcript: String,
        history: [ConversationTurn]
    ) -> Bool {
        let lowered = " " + transcript
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "’", with: "'") + " "

        // Strong similarity / replacement cues that benefit from active-window + conversation resolution even on turn 1
        let strongActionCues = [
            " another ",
            " similar ",
            " like this",
            " like that",
            " same genre",
            " same artist",
            " same style",
            " same vibe",
            " same kind",
            " same one",
            " more like ",
            " one more ",
            " different one",
            " something else",
            " someone else"
        ]
        if strongActionCues.contains(where: { lowered.contains($0) }) {
            return true
        }

        guard !history.isEmpty else { return false }

        // Conversational follow-up & anaphora cues when prior turns exist.
        // Intentionally excludes overly broad standalone words ("this", "that", "it", "ok", "cool")
        // so normal commands like "click this button" or "okay open Safari" don't pay a serial LLM call.
        let historyCues = [
            " who else", " what else", " instead", " actually ", " follow up",
            " tell me more", " more about ", " what about ", " how about ",
            " next one", " other one", " that one", " this one",
            " that genre", " this genre", " that artist", " this artist",
            " that set", " this set", " that song", " this song",
            " that video", " this video", " that band", " this band",
            " that channel", " this channel",
            " by them", " by him", " by her", " from them", " of theirs",
            " about it", " on it", " in it", " with it",
            " them ", " them.", " them?",
            " their ", " theirs ",
            " his ", " her ",
            " play one", " find one", " search one", " open one",
            " again "
        ]
        return historyCues.contains(where: { lowered.contains($0) })
    }
}
