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

    func testMultiturnPromptAndActionObservationLoopProtocol() {
        // 1. Action extraction ignores internal <think> blocks and parses both <action> and <tool_call>
        let rawWithAction = """
        <think>Maybe call fake_tool: <action>{"tool":"ignored_in_think","x":1}</action></think>
        好的，已经帮您记下下周三上午十点的评审。<action>{"tool":"remember_fact","fact":"下周三上午十点评审","topic":"schedule"}</action>
        <tool_call>{"name":"set_speaker","arguments":{"speaker":"vivian"}}</tool_call>
        """
        let calls = JarvisWakeParser.extractActionCalls(rawWithAction)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].tool, "remember_fact")
        XCTAssertEqual(calls[0].argumentsObject()["fact"] as? String, "下周三上午十点评审")
        XCTAssertEqual(calls[1].tool, "set_speaker")
        XCTAssertEqual(calls[1].argumentsObject()["speaker"] as? String, "vivian")
        XCTAssertEqual(JarvisWakeParser.cleanSpokenReply(rawWithAction), "好的，已经帮您记下下周三上午十点的评审。")
        XCTAssertEqual(JarvisWakeParser.cleanSpokenReply("<done/>"), "")

        // 2. Incremental streamer suppresses <action>, <observation>, and <done/> across arbitrary token splits
        var streamer = JarvisIncrementalClauseStreamer()
        var spokenOut: [String] = []
        for tok in ["好的，日程已记好。", "<act", "ion>{\"tool\":\"remember_fact\"}</action>", "<do", "ne/>"] {
            spokenOut.append(contentsOf: streamer.append(tok))
        }
        spokenOut.append(contentsOf: streamer.finish())
        XCTAssertEqual(spokenOut, ["好的，日程已记好。"])

        // 3. Qwen3.5/3.8 ChatML multi-turn + <observation> continuation composition
        let qwenTemplate = "<|im_start|>system\nYou are a helpful assistant.\n[RECORD] 偏好美式咖啡\n<|im_end|>\n<|im_start|>user\n需要。<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
        let prior: [JarvisDialogueTurn] = [
            JarvisDialogueTurn(user: "讲个简单的笑话。", assistant: "为什么数学书很忧郁？因为它有太多问题。"),
            JarvisDialogueTurn(user: "不好笑。", assistant: "那需要我再换一个试试吗？"),
        ]
        let obsStep = JarvisObservationStep(
            assistantRaw: "<action>{\"tool\":\"inspect_memory\",\"query\":\"咖啡\"}</action>",
            observationText: "<observation>[{\"ok\":true}]</observation>"
        )
        let qwenPrompt = JarvisAgentEngine.composeMultiturnPrompt(
            singleTurnTemplate: qwenTemplate,
            query: "需要。",
            agentName: "贾维斯",
            systemPrompt: JarvisEngineConfig.defaultPlainSpokenSystemPrompt,
            actionInstruction: "动作规则",
            priorTurns: prior,
            observationSteps: [obsStep]
        )
        XCTAssertTrue(qwenPrompt.hasPrefix("<|im_start|>system\n你是贾维斯。"))
        XCTAssertTrue(qwenPrompt.contains("[RECORD] 偏好美式咖啡"))
        XCTAssertTrue(qwenPrompt.contains("<|im_start|>user\n讲个简单的笑话。<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n为什么数学书很忧郁？因为它有太多问题。<|im_end|>\n"))
        XCTAssertTrue(qwenPrompt.contains("<|im_start|>user\n不好笑。<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n那需要我再换一个试试吗？<|im_end|>\n"))
        XCTAssertTrue(qwenPrompt.contains("<|im_start|>user\n需要。<|im_end|>\n"))
        XCTAssertTrue(qwenPrompt.contains("<observation>[{\"ok\":true}]</observation>"))
        XCTAssertTrue(qwenPrompt.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"))

        // 4. Gemma-4 <|turn> multi-turn + <observation> continuation composition
        let gemmaTemplate = "<bos><|turn>user\n已知个人记忆：偏好美式咖啡\n请回答：继续<turn|>\n<|turn>model\n"
        let gemmaPrompt = JarvisAgentEngine.composeMultiturnPrompt(
            singleTurnTemplate: gemmaTemplate,
            query: "继续",
            agentName: "贾维斯",
            systemPrompt: "纯文本口语",
            actionInstruction: "",
            priorTurns: [JarvisDialogueTurn(user: "介绍美国历史", assistant: "美国独立于1776年（播报途中被用户打断）", wasInterrupted: true)],
            observationSteps: [obsStep]
        )
        XCTAssertTrue(gemmaPrompt.contains("介绍美国历史<turn|>\n<|turn>model\n美国独立于1776年（播报途中被用户打断）<turn|>\n"))
        XCTAssertTrue(gemmaPrompt.contains("已知个人记忆：偏好美式咖啡"))
        XCTAssertTrue(gemmaPrompt.contains("<observation>[{\"ok\":true}]</observation>"))
        XCTAssertTrue(gemmaPrompt.hasSuffix("<|turn>model\n"))
    }

    func testContinualLearningIntrospectionReplayAndObservationRouting() throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("chronos_jarvis_replay_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let learn = try ChronosLearnSession(maxHotSlots: 32)
        defer { learn.close() }

        _ = try learn.ingestExperienceV2(
            ExperienceV2(
                source: "owner",
                sourceKind: .ownerExplicit,
                observedAtUtc: "2026-12-18T10:00:00Z",
                topic: "coffee_pref",
                text: "平时早上喜欢喝热美式咖啡，不加糖。"
            )
        )

        // 1. Endogenous self-interoception (`S_self` in H)
        let upd = try learn.syncInteroception(
            nowUtcIso: "2026-12-18T10:05:00Z",
            thermalLoad: 0.2,
            memoryPressure: 0.1,
            batteryLevel: 1.0
        )
        XCTAssertGreaterThanOrEqual(upd, 0)

        // 2. Structured memory introspection (`chronos_learn_introspect`)
        let introspectJSON = try learn.introspect(includeCold: true, limit: 16)
        XCTAssertTrue(introspectJSON.contains("热美式咖啡"))

        // 3. Quiet-Wake SWR (phase 1) & Deep-Idle SWS (phase 2) replay consolidation
        let r1 = try learn.replay(nowUtcIso: "2026-12-18T10:10:00Z", phaseLevel: 1)
        XCTAssertEqual(r1.phaseLevel, 1)
        let r2 = try learn.replay(nowUtcIso: "2026-12-18T10:20:00Z", phaseLevel: 2)
        XCTAssertEqual(r2.phaseLevel, 2)

        // 4. Native observation-conditioned re-routing (`priorToolCall` + `toolObservation`)
        let routed = try learn.routeReadoutV2(
            query: "早上的饮品安排",
            options: ChronosLearnRouteOptions(
                routeMode: .auto,
                maxSlots: 4,
                neighborHops: 1,
                priorToolCall: "inspect_memory",
                toolObservation: "{\"matched\":\"咖啡偏好\"}"
            )
        )
        XCTAssertGreaterThanOrEqual(routed.routedSlotCount, 1)
        XCTAssertTrue(routed.capsule.contains("热美式咖啡"))
    }
}
