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
}
