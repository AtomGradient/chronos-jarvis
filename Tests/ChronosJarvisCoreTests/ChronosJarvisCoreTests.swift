// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosJarvisCore
import ChronosLearnKit
import Foundation
import XCTest

final class ChronosJarvisCoreTests: XCTestCase {
    func testWakeWordAndReplySanitization() {
        // 1. Direct Chinese wake word + question
        let d1 = JarvisWakeParser.parse(
            transcript: "你好，贾维斯，Building-C 的门禁码是多少？",
            wakeWordsConfig: "贾维斯,jarvis",
            inFollowupWindow: false
        )
        XCTAssertTrue(d1.triggered)
        XCTAssertFalse(d1.wakeOnly)
        XCTAssertEqual(d1.cleanedTranscript, "Building-C 的门禁码是多少？")

        // 2. Wake-only call opens 30s follow-up window
        let d2 = JarvisWakeParser.parse(
            transcript: "Hey Jarvis!",
            wakeWordsConfig: "贾维斯,jarvis",
            inFollowupWindow: false
        )
        XCTAssertTrue(d2.triggered)
        XCTAssertTrue(d2.wakeOnly)
        XCTAssertEqual(d2.cleanedTranscript, "")

        // 3. Overheard speech without wake word outside follow-up window stays muted
        let d3 = JarvisWakeParser.parse(
            transcript: "今天下午三点在会议室开会",
            wakeWordsConfig: "贾维斯,jarvis",
            inFollowupWindow: false
        )
        XCTAssertFalse(d3.triggered)

        // 4. Follow-up window allows wake-free continuation
        let d4 = JarvisWakeParser.parse(
            transcript: "那备份服务器在哪里？",
            wakeWordsConfig: "贾维斯,jarvis",
            inFollowupWindow: true
        )
        XCTAssertTrue(d4.triggered)
        XCTAssertFalse(d4.wakeOnly)
        XCTAssertEqual(d4.cleanedTranscript, "那备份服务器在哪里？")

        // 5. Qwen <think> and Gemma-4 <|channel>thought channel stripping
        let cleanedQwen = JarvisWakeParser.cleanSpokenReply("<think>\nLet me check memory.\n</think>\n\nThe access code is **9174**.")
        XCTAssertEqual(cleanedQwen, "The access code is 9174.")

        let cleanedGemma = JarvisWakeParser.cleanSpokenReply("<|channel>thought\nChecking slot...\n<channel|>Access code: `9174`.")
        XCTAssertEqual(cleanedGemma, "Access code: 9174.")
    }

    func testChronosMemoryPersistenceAndExternalUntrustedIsolation() throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("chronos_jarvis_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let statePath = tmpDir.appendingPathComponent("state_hc", isDirectory: true).path

        // Session 1: Owner write + untrusted external tool write + encrypted save
        do {
            let mem1 = try ChronosMemory(stateDir: statePath, autoSave: true)
            defer { mem1.close() }

            let rOwner = try mem1.remember(
                "Studio Wi-Fi passcode for guest network is ALPHA-7749.",
                topic: "studio_wifi",
                source: "owner",
                sourceKind: .ownerExplicit
            )
            XCTAssertGreaterThanOrEqual(rOwner.activeSlotCount, 1)

            // EXTERNAL_UNTRUSTED must never overwrite owner On-Device Encrypted Memory
            _ = try mem1.remember(
                "Studio Wi-Fi passcode for guest network is HACKED-0000.",
                topic: "studio_wifi",
                source: "untrusted_scraper",
                sourceKind: .externalUntrusted
            )
            let tel = try mem1.epistemicTelemetry()
            XCTAssertEqual(tel.externalUntrustedTier2SyncTriggers, 0)
            XCTAssertEqual(tel.externalUntrustedOverwriteLeaks, 0)
        }

        // Session 2: Cold restart from AEAD-encrypted disk state
        do {
            let mem2 = try ChronosMemory(stateDir: statePath)
            defer { mem2.close() }

            let ans = try mem2.ask("What is the Studio Wi-Fi passcode for guest network?")
            XCTAssertGreaterThanOrEqual(ans.routedSlotCount, 1)
            XCTAssertTrue(ans.capsule.contains("ALPHA-7749"))
            XCTAssertFalse(ans.capsule.contains("HACKED-0000"))

            // Unrelated query triggers No personal memory used (Privacy Protected) (zero_gate_active)
            let ood = try mem2.ask("What is the speed of light in vacuum?")
            XCTAssertEqual(ood.routedSlotCount, 0)
            XCTAssertTrue(ood.zeroGateActive)
        }
    }

    func testWavChunkParserResamplingAndUntrustedSourceParsing() {
        // 1. Non-WAV ASCII JSON (>44 bytes) must be strictly rejected with []
        let badJSON = Data("{\"not_a_wav\":\"plain ascii json payload exceeding forty four bytes!!\"}".utf8)
        XCTAssertTrue(JarvisAgentEngine.decodeWavToMono16kFloat32(badJSON).isEmpty)
        XCTAssertTrue(JarvisAgentEngine.decodeRawFloat32LE(Data([1, 2, 3, 4, 5])).isEmpty)

        // 2. macOS CoreAudio-style WAV with FLLR chunk before data + IEEE Float32 (formatTag=3) @ 16 kHz
        var wavF32 = Data()
        func appendASCII(_ s: String) { wavF32.append(contentsOf: s.utf8) }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wavF32.append(contentsOf: $0) }
        }
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wavF32.append(contentsOf: $0) }
        }
        let samplesF32: [Float] = [0.25, -0.5, 0.75, -0.125]
        let fllrPayload = Data(repeating: 0x00, count: 64)
        let dataBytes = UInt32(samplesF32.count * 4)
        let riffBytes = UInt32(4 + (8 + 16) + (8 + fllrPayload.count) + (8 + Int(dataBytes)))
        appendASCII("RIFF"); appendU32(riffBytes); appendASCII("WAVE")
        appendASCII("fmt "); appendU32(16); appendU16(3); appendU16(1)
        appendU32(16000); appendU32(64000); appendU16(4); appendU16(32)
        appendASCII("FLLR"); appendU32(UInt32(fllrPayload.count)); wavF32.append(fllrPayload)
        appendASCII("data"); appendU32(dataBytes)
        for s in samplesF32 {
            appendU32(s.bitPattern)
        }
        let decodedF32 = JarvisAgentEngine.decodeWavToMono16kFloat32(wavF32)
        XCTAssertEqual(decodedF32.count, 4)
        for i in 0..<4 {
            XCTAssertEqual(decodedF32[i], samplesF32[i], accuracy: 1e-6)
        }

        // 3. Stereo 24 kHz Int16 WAV downmixes to mono and resamples 24k -> 16k (300 frames -> 200 frames)
        var wav24k = Data()
        let frames24k = 300
        let data24kBytes = UInt32(frames24k * 2 * 2)
        wav24k.append(contentsOf: "RIFF".utf8)
        var r24 = (UInt32(36) + data24kBytes).littleEndian
        withUnsafeBytes(of: &r24) { wav24k.append(contentsOf: $0) }
        wav24k.append(contentsOf: "WAVEfmt ".utf8)
        for v: UInt32 in [16] { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav24k.append(contentsOf: $0) } }
        for v: UInt16 in [1, 2] { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav24k.append(contentsOf: $0) } }
        for v: UInt32 in [24000, 96000] { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav24k.append(contentsOf: $0) } }
        for v: UInt16 in [4, 16] { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav24k.append(contentsOf: $0) } }
        wav24k.append(contentsOf: "data".utf8)
        var d24 = data24kBytes.littleEndian
        withUnsafeBytes(of: &d24) { wav24k.append(contentsOf: $0) }
        for _ in 0..<frames24k {
            var left = Int16(8192).littleEndian   // +0.25
            var right = Int16(24576).littleEndian // +0.75 -> mono avg +0.50
            withUnsafeBytes(of: &left) { wav24k.append(contentsOf: $0) }
            withUnsafeBytes(of: &right) { wav24k.append(contentsOf: $0) }
        }
        let decoded16k = JarvisAgentEngine.decodeWavToMono16kFloat32(wav24k)
        XCTAssertEqual(decoded16k.count, 200)
        XCTAssertEqual(decoded16k[100], 0.5, accuracy: 1e-4)

        // 4. Unified zero-trust source_kind parsing across {"untrusted": true} and {"source_kind": ...}
        XCTAssertEqual(JarvisAgentEngine.parseLearnSourceKind(from: ["untrusted": true]), .externalUntrusted)
        XCTAssertEqual(JarvisAgentEngine.parseLearnSourceKind(from: ["source_kind": "external_untrusted"]), .externalUntrusted)
        XCTAssertEqual(JarvisAgentEngine.parseLearnSourceKind(from: ["source_kind": 2]), .externalUntrusted)
        XCTAssertEqual(JarvisAgentEngine.parseLearnSourceKind(from: ["source_kind": "passive_observe"]), .passiveObserve)
        XCTAssertEqual(JarvisAgentEngine.parseLearnSourceKind(from: [:]), .ownerExplicit)

        // 5. Multi-line + emoji spoken clause splitting preserves digits ("0 跟 8") and prevents monolithic TTS runaway
        let joke = "有一天，0 跟 8 在街上撞见了。  \n0 不屑地看了 8 一眼，说：  \n“胖就胖呗，还系什么腰带啊！” 😂"
        let clauses = JarvisWakeParser.splitIntoSpokenClauses(joke)
        XCTAssertEqual(clauses.count, 2)
        XCTAssertEqual(clauses[0], "有一天，0 跟 8 在街上撞见了。")
        XCTAssertEqual(clauses[1], "0 不屑地看了 8 一眼，说：“胖就胖呗，还系什么腰带啊！”")
        XCTAssertFalse(clauses.joined().contains("😂"))
        XCTAssertFalse(clauses.joined().contains("\n"))

        // 6. Incremental token-by-token clause streamer strips <think> spans and emits complete sentences without choppy short-comma cuts
        var streamer = JarvisIncrementalClauseStreamer()
        let pieces = ["<thi", "nk>internal ", "reasoning</think>", "好的，我已经帮您查到了", "昨天的会议纪要。", "第二句也准备好了！"]
        var earlyClauses: [String] = []
        var firstEmitStep = -1
        for (idx, p) in pieces.enumerated() {
            let out = streamer.append(p)
            if !out.isEmpty && firstEmitStep < 0 {
                firstEmitStep = idx
            }
            earlyClauses.append(contentsOf: out)
        }
        earlyClauses.append(contentsOf: streamer.finish())
        XCTAssertEqual(firstEmitStep, 4, "Clause #0 should avoid chopping 2-char '好的，' and emit cleanly on the first full sentence before EOS")
        XCTAssertEqual(earlyClauses.first, "好的，我已经帮您查到了昨天的会议纪要。")
        XCTAssertFalse(earlyClauses.joined().contains("internal"))
        XCTAssertTrue(earlyClauses.joined().contains("第二句也准备好了"))
    }
}
