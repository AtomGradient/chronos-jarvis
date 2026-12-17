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

        // Session 1: Sovereign write + untrusted external tool write + encrypted save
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

            // EXTERNAL_UNTRUSTED must never overwrite sovereign hot slots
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

            // Unrelated query triggers ZERO_GATE (0 memory tokens leaked)
            let ood = try mem2.ask("What is the speed of light in vacuum?")
            XCTAssertEqual(ood.routedSlotCount, 0)
            XCTAssertTrue(ood.zeroGateActive)
        }
    }
}
