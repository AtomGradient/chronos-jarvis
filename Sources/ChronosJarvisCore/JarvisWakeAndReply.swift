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

    /// Strips `<think>...</think>`, `<|channel>thought...<channel|>`, `<action>...</action>`, `<tool_call>...</tool_call>`,
    /// and lightweight Markdown markers so TTS synthesizes clean natural speech across Qwen3.5/3.8 and Gemma-4 families.
    public static func cleanSpokenReply(_ rawReply: String) -> String {
        var s = rawReply
        let blockPairs: [(String, String)] = [
            ("<think>", "</think>"),
            ("<|channel>thought", "<channel|>"),
            ("<action>", "</action>"),
            ("<tool_call>", "</tool_call>"),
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
