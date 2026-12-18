// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import Foundation

public struct JarvisWakeDecision: Sendable, Equatable {
    public let triggered: Bool
    public let wakeOnly: Bool
    public let cleanedTranscript: String

    public init(triggered: Bool, wakeOnly: Bool, cleanedTranscript: String) {
        self.triggered = triggered
        self.wakeOnly = wakeOnly
        self.cleanedTranscript = cleanedTranscript
    }
}

public struct JarvisActionCall: Sendable, Equatable {
    public let tool: String
    public let argumentsJSON: String

    public init(tool: String, argumentsJSON: String) {
        self.tool = tool
        self.argumentsJSON = argumentsJSON
    }

    public func argumentsObject() -> [String: Any] {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return [:]
        }
        return obj
    }
}

public enum JarvisWakeParser {
    private static let leadingFillers: [String] = [
        " ", "\t", "\r", "\n", ",", ".", "?", "!", ":", ";", "-",
        "，", "。", "？", "！", "：", "；", "、", "—"
    ]

    private static let greetings: [String] = [
        "你好", "您好", "嗨", "嘿", "喂", "请问", "hey", "hi", "hello"
    ]

    private static let boundaryChars: Set<Character> = [
        " ", "\t", "\r", "\n", ",", ".", "?", "!", ":", ";", "-",
        "，", "。", "？", "！", "：", "；", "、", "—"
    ]

    public static func stripLeadingPunctuationAndFillers(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed && !s.isEmpty {
            changed = false
            for prefix in leadingFillers where s.hasPrefix(prefix) {
                s.removeFirst(prefix.count)
                changed = true
                break
            }
        }
        return s
    }

    public static func parse(
        transcript: String,
        wakeWordsConfig: String = "贾维斯,jarvis",
        inFollowupWindow: Bool = false
    ) -> JarvisWakeDecision {
        let raw = stripLeadingPunctuationAndFillers(transcript)
        if raw.isEmpty {
            return JarvisWakeDecision(triggered: false, wakeOnly: false, cleanedTranscript: "")
        }

        var work = raw
        var workLow = work.lowercased()
        for g in greetings where workLow.hasPrefix(g) {
            if g.utf8.first.map({ $0 < 0x80 }) == true, workLow.count > g.count {
                let nextIdx = workLow.index(workLow.startIndex, offsetBy: g.count)
                let nextCh = workLow[nextIdx]
                if nextCh.isLetter || nextCh.isNumber || nextCh == "_" {
                    continue
                }
            }
            let afterIdx = work.index(work.startIndex, offsetBy: g.count)
            let cand = stripLeadingPunctuationAndFillers(String(work[afterIdx...]))
            if !cand.isEmpty {
                work = cand
                workLow = work.lowercased()
            }
            break
        }

        var wakes: [String] = []
        let normalizedConfig = wakeWordsConfig.replacingOccurrences(of: "，", with: ",")
        for part in normalizedConfig.split(separator: ",") {
            let tok = stripLeadingPunctuationAndFillers(String(part)).lowercased()
            if tok.isEmpty { continue }
            if !wakes.contains(tok) { wakes.append(tok) }
            if tok.hasSuffix("儿"), tok.count >= 4 {
                let stem = String(tok.dropLast())
                if !wakes.contains(stem) { wakes.append(stem) }
            }
        }
        if wakes.isEmpty {
            wakes = ["贾维斯", "jarvis"]
        }
        wakes.sort { $0.count > $1.count }

        var matchedWake = false
        var remainder = raw
        for w in wakes {
            if workLow.count < w.count { continue }
            if workLow.hasPrefix(w) {
                let boundaryOK: Bool
                if workLow.count == w.count {
                    boundaryOK = true
                } else {
                    let bIdx = workLow.index(workLow.startIndex, offsetBy: w.count)
                    boundaryOK = boundaryChars.contains(workLow[bIdx])
                }
                if boundaryOK {
                    matchedWake = true
                    let rIdx = work.index(work.startIndex, offsetBy: w.count)
                    remainder = stripLeadingPunctuationAndFillers(String(work[rIdx...]))
                    break
                }
            }
        }

        if !matchedWake && !inFollowupWindow {
            return JarvisWakeDecision(triggered: false, wakeOnly: false, cleanedTranscript: "")
        }

        let finalQ = matchedWake ? remainder : raw
        let checkEmpty = finalQ.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n,.?!:;，。？！：；、—-"))
        if matchedWake && checkEmpty.isEmpty {
            return JarvisWakeDecision(triggered: true, wakeOnly: true, cleanedTranscript: "")
        }
        return JarvisWakeDecision(triggered: true, wakeOnly: false, cleanedTranscript: finalQ)
    }

    /// Extracts structured `<action>{...}</action>` or `<tool_call>{...}</tool_call>` invocations
    /// emitted outside hidden `<think>` / `<|channel>thought` blocks so the runtime can execute them,
    /// feed `<observation>...</observation>` back into the model, and continue fulfilling remaining user intents.
    public static func extractActionCalls(_ rawReply: String) -> [JarvisActionCall] {
        var visible = rawReply
        for (openTag, closeTag) in [("<think>", "</think>"), ("<|channel>thought", "<channel|>")] {
            while let openRange = visible.range(of: openTag, options: [.caseInsensitive]) {
                if let closeRange = visible.range(
                    of: closeTag,
                    options: [.caseInsensitive],
                    range: openRange.upperBound..<visible.endIndex
                ) {
                    visible.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else {
                    visible.removeSubrange(openRange.lowerBound..<visible.endIndex)
                    break
                }
            }
        }

        var calls: [JarvisActionCall] = []
        let actionTags: [(String, String)] = [("<action>", "</action>"), ("<tool_call>", "</tool_call>")]
        var searchStart = visible.startIndex

        while searchStart < visible.endIndex {
            var earliest: (open: Range<String.Index>, closeTag: String)? = nil
            for (openTag, closeTag) in actionTags {
                if let r = visible.range(of: openTag, options: [.caseInsensitive], range: searchStart..<visible.endIndex) {
                    if earliest == nil || r.lowerBound < earliest!.open.lowerBound {
                        earliest = (r, closeTag)
                    }
                }
            }
            guard let hit = earliest else { break }
            guard let closeRange = visible.range(
                of: hit.closeTag,
                options: [.caseInsensitive],
                range: hit.open.upperBound..<visible.endIndex
            ) else {
                break
            }
            let payload = String(visible[hit.open.upperBound..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            searchStart = closeRange.upperBound

            guard let data = payload.data(using: .utf8),
                  let rawObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            let toolName = ((rawObj["tool"] as? String) ?? (rawObj["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !toolName.isEmpty else { continue }

            var argsDict: [String: Any]
            if let nested = rawObj["arguments"] as? [String: Any] {
                argsDict = nested
            } else if let nestedStr = rawObj["arguments"] as? String,
                      let nestedData = nestedStr.data(using: .utf8),
                      let parsedNested = (try? JSONSerialization.jsonObject(with: nestedData)) as? [String: Any] {
                argsDict = parsedNested
            } else {
                argsDict = rawObj
                argsDict.removeValue(forKey: "tool")
                argsDict.removeValue(forKey: "name")
            }

            if JSONSerialization.isValidJSONObject(argsDict),
               let canonicalData = try? JSONSerialization.data(withJSONObject: argsDict, options: [.sortedKeys]),
               let canonicalStr = String(data: canonicalData, encoding: .utf8) {
                calls.append(JarvisActionCall(tool: toolName, argumentsJSON: canonicalStr))
            }
        }
        return calls
    }

    /// Strips `<think>...</think>`, `<|channel>thought...<channel|>`, `<action>...</action>`, `<tool_call>...</tool_call>`,
    /// `<observation>...</observation>`, `<done/>`, and lightweight Markdown markers so TTS synthesizes clean natural speech.
    public static func cleanSpokenReply(_ rawReply: String) -> String {
        var s = rawReply
        let blockPairs: [(String, String)] = [
            ("<think>", "</think>"),
            ("<|channel>thought", "<channel|>"),
            ("<action>", "</action>"),
            ("<tool_call>", "</tool_call>"),
            ("<observation>", "</observation>"),
            ("<tool_response>", "</tool_response>"),
            ("<done", ">"),
            ("</done", ">"),
        ]
        for (openTag, closeTag) in blockPairs {
            while let openRange = s.range(of: openTag, options: [.caseInsensitive]) {
                if let closeRange = s.range(
                    of: closeTag,
                    options: [.caseInsensitive],
                    range: openRange.upperBound..<s.endIndex
                ) {
                    s.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else {
                    s.removeSubrange(openRange.lowerBound..<s.endIndex)
                    break
                }
            }
        }
        let filtered = s.filter { $0 != "*" && $0 != "`" && $0 != "#" }
        return filtered.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isPronounceableScalar(_ u: UnicodeScalar) -> Bool {
        CharacterSet.alphanumerics.contains(u)
            || (0x4E00...0x9FFF).contains(u.value)
            || (0x3400...0x4DBF).contains(u.value)
    }

    private static func shouldStripPictograph(_ u: UnicodeScalar) -> Bool {
        if (0xFE00...0xFE0F).contains(u.value) || u.value == 0x200D || u.value == 0x20E3 {
            return true
        }
        if (0x1F000...0x1FAFF).contains(u.value) {
            return true
        }
        if u.value >= 0x2300 && (u.properties.isEmojiPresentation || u.properties.generalCategory == .otherSymbol) {
            return true
        }
        return false
    }

    /// Sanitizes Markdown/emojis and splits multi-sentence/multi-line replies into bounded natural spoken clauses
    /// so neural TTS never stalls or overflows on embedded newlines or emoji symbols.
    public static func splitIntoSpokenClauses(_ rawText: String, maxClauseChars: Int = 88) -> [String] {
        let base = cleanSpokenReply(rawText)
        guard !base.isEmpty else { return [] }

        var strippedScalars = String.UnicodeScalarView()
        strippedScalars.reserveCapacity(base.unicodeScalars.count)
        for u in base.unicodeScalars where !shouldStripPictograph(u) {
            strippedScalars.append(u)
        }
        let cleaned = String(strippedScalars)
        let chars = Array(cleaned)
        guard !chars.isEmpty else { return [] }

        let hardTerminators: Set<Character> = ["。", "！", "？", "；", "!", "?", ";"]
        let closingQuotes: Set<Character> = ["”", "\"", "’", "'", "）", ")", "】", "]"]
        let softBreaks: Set<Character> = ["，", ",", "：", ":", "、", "—"]

        var rawClauses: [String] = []
        var buf = ""

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" || ch == "\r" {
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    rawClauses.append(trimmed)
                }
                buf.removeAll(keepingCapacity: true)
                i += 1
                continue
            }

            buf.append(ch)

            let isDecimalDot: Bool = {
                guard ch == "." else { return false }
                let prevDigit = (i > 0) && chars[i - 1].isASCII && chars[i - 1].isNumber
                let nextDigit = (i + 1 < chars.count) && chars[i + 1].isASCII && chars[i + 1].isNumber
                return prevDigit && nextDigit
            }()

            if hardTerminators.contains(ch) || (ch == "." && !isDecimalDot) {
                while i + 1 < chars.count && closingQuotes.contains(chars[i + 1]) {
                    i += 1
                    buf.append(chars[i])
                }
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    rawClauses.append(trimmed)
                }
                buf.removeAll(keepingCapacity: true)
            } else if buf.count >= maxClauseChars && softBreaks.contains(ch) {
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    rawClauses.append(trimmed)
                }
                buf.removeAll(keepingCapacity: true)
            }
            i += 1
        }

        let tail = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            rawClauses.append(tail)
        }

        // Filter out punctuation-only fragments and merge colon-introducers / ultra-short fragments into the next clause.
        let pronounceable = rawClauses.filter { clause in
            clause.unicodeScalars.contains(where: isPronounceableScalar)
        }
        guard !pronounceable.isEmpty else { return [] }

        var merged: [String] = []
        var idx = 0
        while idx < pronounceable.count {
            var cur = pronounceable[idx]
            while idx + 1 < pronounceable.count {
                let pronCount = cur.unicodeScalars.filter(isPronounceableScalar).count
                let endsWithColon = cur.hasSuffix("：") || cur.hasSuffix(":")
                let nxt = pronounceable[idx + 1]
                if (pronCount <= 3 || endsWithColon) && (cur.count + nxt.count <= maxClauseChars) {
                    cur += nxt
                    idx += 1
                } else {
                    break
                }
            }
            merged.append(cur)
            idx += 1
        }
        return merged
    }
}

/// Stateful incremental sentence/clause extractor for live LLM `onToken` -> TTS pipelining.
/// Suppresses `<think>...</think>`, `<|channel>thought...<channel|>`, `<action>...</action>`,
/// and `<tool_call>...</tool_call>` spans in real time, then cuts the very first spoken clause
/// eagerly (on any sentence terminator or at the first natural comma/pause after ~12 chars)
/// so Time-To-First-Audio stays sub-second without waiting for the full LLM completion.
public struct JarvisIncrementalClauseStreamer: Sendable {
    private static let hiddenBlocks: [(open: String, close: String)] = [
        ("<think>", "</think>"),
        ("<|channel>thought", "<channel|>"),
        ("<action>", "</action>"),
        ("<tool_call>", "</tool_call>"),
        ("<observation>", "</observation>"),
        ("<tool_response>", "</tool_response>"),
        ("<done", ">"),
        ("</done", ">"),
    ]
    private static let hardTerminators: Set<Character> = ["。", "！", "？", "；", "!", "?", ";"]
    private static let closingQuotes: Set<Character> = ["”", "\"", "’", "'", "）", ")", "】", "]"]
    private static let softBreaks: Set<Character> = ["，", ",", "：", ":", "、", "—"]

    private var rawPending: String = ""
    private var activeCloseTag: String? = nil
    private var speechBuffer: String = ""
    public private(set) var emittedClauseCount: Int = 0

    public init() {}

    public mutating func append(_ piece: String) -> [String] {
        guard !piece.isEmpty else { return [] }
        rawPending.append(piece)
        drainSanitizedVisibleText()
        return extractReadyClauses(flushingAll: false)
    }

    public mutating func finish() -> [String] {
        if activeCloseTag != nil {
            // Unclosed thought/tool block at EOS: drop unclosed hidden tail safely.
            rawPending.removeAll(keepingCapacity: false)
            activeCloseTag = nil
        } else if !rawPending.isEmpty {
            appendFilteredVisible(rawPending)
            rawPending.removeAll(keepingCapacity: false)
        }
        return extractReadyClauses(flushingAll: true)
    }

    public mutating func resetPreservingEmittedCount() {
        rawPending.removeAll(keepingCapacity: false)
        activeCloseTag = nil
        speechBuffer.removeAll(keepingCapacity: false)
    }

    private mutating func drainSanitizedVisibleText() {
        while !rawPending.isEmpty {
            if let closeTag = activeCloseTag {
                if let closeRange = rawPending.range(of: closeTag, options: [.caseInsensitive]) {
                    rawPending.removeSubrange(rawPending.startIndex..<closeRange.upperBound)
                    activeCloseTag = nil
                    continue
                }
                // Keep only a bounded suffix that could match part of `closeTag` across token boundaries.
                let keepCount = max(0, closeTag.count - 1)
                if rawPending.count > keepCount {
                    rawPending = String(rawPending.suffix(keepCount))
                }
                return
            }

            // Find earliest full open tag if any.
            var earliestMatch: (range: Range<String.Index>, close: String)? = nil
            for blk in Self.hiddenBlocks {
                if let r = rawPending.range(of: blk.open, options: [.caseInsensitive]) {
                    if earliestMatch == nil || r.lowerBound < earliestMatch!.range.lowerBound {
                        earliestMatch = (r, blk.close)
                    }
                }
            }
            if let hit = earliestMatch {
                if hit.range.lowerBound > rawPending.startIndex {
                    appendFilteredVisible(String(rawPending[rawPending.startIndex..<hit.range.lowerBound]))
                }
                rawPending.removeSubrange(rawPending.startIndex..<hit.range.upperBound)
                activeCloseTag = hit.close
                continue
            }

            // Hold back any trailing `<...` prefix that might still complete into a hidden block open tag.
            if let ltIdx = rawPending.lastIndex(of: "<") {
                let tail = String(rawPending[ltIdx...]).lowercased()
                let couldMatchOpen = Self.hiddenBlocks.contains { $0.open.lowercased().hasPrefix(tail) }
                if couldMatchOpen {
                    if ltIdx > rawPending.startIndex {
                        appendFilteredVisible(String(rawPending[rawPending.startIndex..<ltIdx]))
                        rawPending.removeSubrange(rawPending.startIndex..<ltIdx)
                    }
                    return
                }
            }

            appendFilteredVisible(rawPending)
            rawPending.removeAll(keepingCapacity: true)
        }
    }

    private mutating func appendFilteredVisible(_ text: String) {
        for u in text.unicodeScalars {
            if u == "*" || u == "`" || u == "#" { continue }
            if (0xFE00...0xFE0F).contains(u.value) || u.value == 0x200D || u.value == 0x20E3 { continue }
            if (0x1F000...0x1FAFF).contains(u.value) { continue }
            if u.value >= 0x2300 && (u.properties.isEmojiPresentation || u.properties.generalCategory == .otherSymbol) {
                continue
            }
            speechBuffer.unicodeScalars.append(u)
        }
    }

    private static func pronounceableCount(_ s: String) -> Int {
        s.unicodeScalars.filter { u in
            CharacterSet.alphanumerics.contains(u)
                || (0x4E00...0x9FFF).contains(u.value)
                || (0x3400...0x4DBF).contains(u.value)
        }.count
    }

    private mutating func extractReadyClauses(flushingAll: Bool) -> [String] {
        if flushingAll {
            let remaining = speechBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            speechBuffer.removeAll(keepingCapacity: false)
            guard !remaining.isEmpty else { return [] }
            let split = JarvisWakeParser.splitIntoSpokenClauses(remaining)
            emittedClauseCount += split.count
            return split
        }

        var emitted: [String] = []
        while !speechBuffer.isEmpty {
            let chars = Array(speechBuffer)
            var cutEnd: Int? = nil
            // ChronosTTSSession natively streams sub-sentence codec chunks with 160-sample cosine cross-fade,
            // so prefer complete sentences (`。！？；.!?\n`) and only split at commas on long clauses (>=26 / >=64 chars).
            let softMinPronounceable = (emittedClauseCount == 0) ? 20 : 48
            let softMinTotalChars = (emittedClauseCount == 0) ? 26 : 64
            let hardMinPronounceable = (emittedClauseCount == 0) ? 4 : 8

            var i = 0
            while i < chars.count {
                let ch = chars[i]
                if ch == "\n" || ch == "\r" {
                    let prefix = String(chars[0..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.pronounceableCount(prefix) >= hardMinPronounceable {
                        cutEnd = i + 1
                        break
                    } else if prefix.isEmpty {
                        // Drop leading newlines
                        cutEnd = i + 1
                        break
                    }
                }

                let isDecimalDot: Bool = {
                    guard ch == "." else { return false }
                    let prevDigit = (i > 0) && chars[i - 1].isASCII && chars[i - 1].isNumber
                    // Wait for 1 lookahead char after ASCII '.' in case next token starts with a digit!
                    if i + 1 >= chars.count {
                        return prevDigit
                    }
                    let nextDigit = chars[i + 1].isASCII && chars[i + 1].isNumber
                    return prevDigit && nextDigit
                }()

                if Self.hardTerminators.contains(ch) || (ch == "." && !isDecimalDot && i + 1 < chars.count) {
                    var endIdx = i + 1
                    while endIdx < chars.count && Self.closingQuotes.contains(chars[endIdx]) {
                        endIdx += 1
                    }
                    // Wait 1 extra token if terminator is right at buffer end and a closing quote might follow,
                    // except for Clause #0 where immediate sub-second TTFA takes priority.
                    if endIdx == chars.count && emittedClauseCount > 0 && !["\n", "\r"].contains(ch) {
                        break
                    }
                    let candidate = String(chars[0..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.pronounceableCount(candidate) >= hardMinPronounceable {
                        cutEnd = endIdx
                        break
                    }
                } else if (i + 1) >= softMinTotalChars && Self.softBreaks.contains(ch) {
                    // Do not split right on a colon introducer ("如下：") unless it's already long.
                    let isColon = (ch == "：" || ch == ":")
                    if !isColon || (i + 1) >= 24 {
                        let candidate = String(chars[0...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if Self.pronounceableCount(candidate) >= softMinPronounceable {
                            cutEnd = i + 1
                            break
                        }
                    }
                }
                i += 1
            }

            guard let cut = cutEnd else { break }
            let chunk = String(chars[0..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            speechBuffer = (cut < chars.count) ? String(chars[cut..<chars.count]) : ""
            if Self.pronounceableCount(chunk) > 0 {
                emitted.append(chunk)
                emittedClauseCount += 1
            }
        }
        return emitted
    }
}
