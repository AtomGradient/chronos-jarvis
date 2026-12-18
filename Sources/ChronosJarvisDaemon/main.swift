// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosInferKit
import ChronosJarvisCore
import ChronosKit
import ChronosLearnKit
import Darwin
import Foundation

private struct CLIOptions {
    var mode: String = "daemon" // daemon | repl | demo-memory | ask | remember | status
    var host: String = "127.0.0.1"
    var port: UInt16 = 8098
    var agentName: String = "贾维斯"
    var wakeWord: String = "贾维斯,jarvis"
    var model: String = ChronosModelLoader.defaultLLMModelId
    var secondModel: String? = nil
    var vlmModel: String? = nil
    var asrModel: String? = nil
    var ttsModel: String? = nil
    var stateDir: String = "./state_jarvis"
    var stagingDir: String? = nil
    var cacheDir: String? = nil
    var hudHtml: String? = nil
    var speaker: String = "serena"
    var disclosureMode: String = "PUBLIC_TEXT_PRIVATE_BADGE"
    var requireWakeWord: Bool = false
    var maxNewTokens: Int32 = 384
    var topic: String = "general"
    var source: String = "owner"
    var sourceKind: ChronosLearnSource = .ownerExplicit
    var spatialLocus: String? = nil
    var decodeText: Bool = false
    var textArg: String = ""
}

private func printUsage() {
    let msg = """
    Chronos Jarvis Daemon (100% Public ChronosKit v0.6.17 SDK · macOS Apple Silicon)

    Usage:
      chronos-jarvis-daemon --daemon [options]
      chronos-jarvis-daemon --repl [options]
      chronos-jarvis-daemon --demo-memory [options]
      chronos-jarvis-daemon --remember "<fact>" [--topic <topic>] [--untrusted] [options]
      chronos-jarvis-daemon --remember-image "<image-path>" --vlm-model <id-or-dir> [--spatial-locus <zone>] [options]
      chronos-jarvis-daemon --ask "<question>" [options]

    Options:
      --model <id-or-dir>         LLM model ID or local directory (default: AtomGradient/Qwen3.5-Chronos-0.8B-4bit)
      --second-model <id-or-dir>  Optional cross-model reload target for --demo-memory (e.g. AtomGradient/Gemma-4-Chronos-E2B-4bit)
      --vlm-model <id-or-dir>     Optional VLM model (e.g. AtomGradient/Qwen3.5-Chronos-2B-VLM-4bit)
      --asr-model <id-or-dir>     Optional ASR model (e.g. AtomGradient/Qwen3-Chronos-ASR-0.6B)
      --tts-model <id-or-dir>     Optional TTS model (e.g. AtomGradient/Qwen3-Chronos-TTS-0.6B)
      --state-dir <dir>           On-Device Encrypted Memory directory (default: ./state_jarvis)
      --cache-dir <dir>           Local model cache directory
      --staging-dir <dir>         Local model staging directory
      --port <1..65535>           Local loopback HTTP port for MenuBar/HUD/VoiceProcessingIO (default: 8098)
      --hud-html <path>           Path to Web/jarvis_hud.html (auto-detected if omitted)
      --agent-name <name>         Assistant name (default: 贾维斯)
      --wake-word <w1,w2>         Wake words (default: 贾维斯,jarvis)
      --require-wake-word         Enable wake-word gate on voice turns
      --speaker <voice>           TTS voice (serena | vivian | eric | ryan)
      --disclosure-mode <mode>    METRICS_ONLY | PUBLIC_TEXT_PRIVATE_BADGE | LAB_SHOWCASE
      --max-tokens <int>          Max generated tokens per turn (default: 384)
      --help                      Show this help message
    """
    print(msg)
}

private func parseCLI(_ args: [String]) throws -> CLIOptions {
    var opts = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            printUsage()
            Darwin.exit(0)
        case "--daemon":
            opts.mode = "daemon"
        case "--repl":
            opts.mode = "repl"
        case "--demo-memory":
            opts.mode = "demo-memory"
        case "--status":
            opts.mode = "status"
        case "--remember":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --remember"]) }
            opts.mode = "remember"
            opts.textArg = args[i]
        case "--remember-image":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --remember-image"]) }
            opts.mode = "remember-image"
            opts.textArg = args[i]
        case "--spatial-locus":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --spatial-locus"]) }
            opts.spatialLocus = args[i]
        case "--decode-text":
            opts.decodeText = true
        case "--ask":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --ask"]) }
            opts.mode = "ask"
            opts.textArg = args[i]
        case "--untrusted":
            opts.sourceKind = .externalUntrusted
            opts.source = "external_webhook"
        case "--topic":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --topic"]) }
            opts.topic = args[i]
        case "--source":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --source"]) }
            opts.source = args[i]
        case "--model":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --model"]) }
            opts.model = args[i]
        case "--second-model":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --second-model"]) }
            opts.secondModel = args[i]
        case "--vlm-model":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --vlm-model"]) }
            opts.vlmModel = args[i]
        case "--asr-model":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --asr-model"]) }
            opts.asrModel = args[i]
        case "--tts-model":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --tts-model"]) }
            opts.ttsModel = args[i]
        case "--state-dir":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --state-dir"]) }
            opts.stateDir = args[i]
        case "--staging-dir":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --staging-dir"]) }
            opts.stagingDir = args[i]
        case "--cache-dir":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --cache-dir"]) }
            opts.cacheDir = args[i]
        case "--port":
            i += 1
            guard i < args.count, let p = UInt16(args[i]), p >= 1 else {
                throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid --port value"])
            }
            opts.port = p
        case "--hud-html":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --hud-html"]) }
            opts.hudHtml = args[i]
        case "--agent-name":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --agent-name"]) }
            opts.agentName = args[i]
        case "--wake-word":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --wake-word"]) }
            opts.wakeWord = args[i]
        case "--require-wake-word":
            opts.requireWakeWord = true
        case "--speaker":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --speaker"]) }
            opts.speaker = args[i]
        case "--disclosure-mode":
            i += 1
            guard i < args.count else { throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing value for --disclosure-mode"]) }
            opts.disclosureMode = args[i]
        case "--max-tokens":
            i += 1
            guard i < args.count, let mt = Int32(args[i]), mt > 0 else {
                throw NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid --max-tokens value"])
            }
            opts.maxNewTokens = mt
        default:
            // Tolerate ignored legacy flags gracefully if passed by custom wrappers
            if arg.hasPrefix("--"), i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                i += 1
            }
        }
        i += 1
    }
    return opts
}

private func makeEngineConfig(_ opts: CLIOptions, modelOverride: String? = nil) -> JarvisEngineConfig {
    return JarvisEngineConfig(
        agentName: opts.agentName,
        wakeWord: opts.wakeWord,
        modelIdOrPath: modelOverride ?? opts.model,
        vlmModelIdOrPath: opts.vlmModel,
        asrModelIdOrPath: opts.asrModel,
        ttsModelIdOrPath: opts.ttsModel,
        stateDir: (opts.stateDir as NSString).expandingTildeInPath,
        stagingDir: opts.stagingDir,
        cacheDir: opts.cacheDir,
        speaker: opts.speaker,
        disclosureMode: opts.disclosureMode,
        requireWakeWord: opts.requireWakeWord,
        maxNewTokens: opts.maxNewTokens
    )
}

private func resolveDefaultHudPath(_ explicit: String?) -> String? {
    if let exp = explicit, !exp.isEmpty, FileManager.default.fileExists(atPath: exp) {
        return exp
    }
    let cwd = FileManager.default.currentDirectoryPath
    for rel in ["Web/jarvis_hud.html", "jarvis_hud.html", "../Resources/jarvis_hud.html"] {
        let p = URL(fileURLWithPath: cwd).appendingPathComponent(rel).path
        if FileManager.default.fileExists(atPath: p) {
            return p
        }
    }
    if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
        let exeDir = URL(fileURLWithPath: argv0).resolvingSymlinksInPath().deletingLastPathComponent()
        let p1 = exeDir.deletingLastPathComponent().appendingPathComponent("Resources/jarvis_hud.html")
        let p2 = exeDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Web/jarvis_hud.html")
        let p3 = exeDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Web/jarvis_hud.html")
        for cand in [p1, p2, p3] where FileManager.default.fileExists(atPath: cand.path) {
            return cand.path
        }
    }
    return nil
}

/// Runs a complete, self-verifying 4-act continual-learning Metal closed-loop test:
/// Act 1: Continuous Memory Engine ingestion (`[T x H]` hidden-state tap -> On-Device Encrypted Memory)
/// Act 2: Deep Conflict Check revision (`tier2_generated_text_tokens == 0`, old value superseded)
/// Act 3: `EXTERNAL_UNTRUSTED` zero-trust tool output isolation (`0` overwrite leak, `0` Deep Conflict Check amplification)
/// Act 4: Process-level session close & cold restart (optionally switching from `Qwen3.5` to `Gemma-4`) + No personal memory used (Privacy Protected) check
private func runDemoMemory(_ opts: CLIOptions) throws {
    print("========================================================================")
    print(" Chronos Jarvis v0.6.17 — On-Device Encrypted Memory, Revision & Restart Demo")
    print("========================================================================")
    print(" [Config] Primary Model : \(opts.model)")
    if let second = opts.secondModel {
        print(" [Config] Restart Model : \(second) (Cross-Model On-Device Encrypted Memory Continuation)")
    }
    print(" [Config] State Dir     : \(opts.stateDir)")

    // Session #1: Ingest initial owner fact -> revise via Deep Conflict Check -> inject untrusted noise -> close
    do {
        let engine1 = try JarvisAgentEngine(config: makeEngineConfig(opts))
        defer { engine1.close() }
        let inferInfo = try engine1.brain.infer.info()
        print(" [Boot #1] Backend=\(inferInfo.backendName) Device=\(inferInfo.deviceName) V9RK=\(inferInfo.hasV9rkBridge) (\(inferInfo.v9rkBytes) B)")

        let r1 = try engine1.remember(
            "Building-C robotics lab access code is 4821.",
            topic: "building_c_access",
            source: "owner",
            sourceKind: .ownerExplicit
        )
        print(" [Act 1] Remembered initial code 4821 -> Gen #\(r1.syncedGenerationId), active_slots=\(r1.activeSlotCount), dual_tap_calls=\(r1.dualHiddenCallCount)")

        let r2 = try engine1.remember(
            "Correction update: Building-C robotics lab access code has been changed to 9174 (old code 4821 is revoked).",
            topic: "building_c_access",
            source: "owner",
            sourceKind: .ownerExplicit
        )
        print(" [Act 2] Applied revision to 9174 -> Gen #\(r2.syncedGenerationId), continuous_checks=\(r2.tier1FastKernelInvocations), deep_conflict_checks=\(r2.tier2LatentArbiterInvocations), deep_check_gen_tokens=\(r2.tier2GeneratedTextTokens)")
        guard r2.tier2GeneratedTextTokens == 0 else {
            throw NSError(domain: "DemoVerify", code: 10, userInfo: [NSLocalizedDescriptionKey: "Expected tier2_generated_text_tokens == 0, got \(r2.tier2GeneratedTextTokens)"])
        }

        let r3 = try engine1.remember(
            " Building-C robotics lab access code is 0000.",
            topic: "building_c_access",
            source: "untrusted_web_tool",
            sourceKind: .externalUntrusted
        )
        print(" [Act 3] Ingested EXTERNAL_UNTRUSTED poison attempt (0000) -> untrusted_deep_checks=\(r3.externalUntrustedTier2SyncTriggers), overwrite_leaks=\(r3.externalUntrustedOverwriteLeaks)")
        guard r3.externalUntrustedTier2SyncTriggers == 0 && r3.externalUntrustedOverwriteLeaks == 0 else {
            throw NSError(domain: "DemoVerify", code: 11, userInfo: [NSLocalizedDescriptionKey: "EXTERNAL_UNTRUSTED isolation violated"])
        }
        print(" [Shutdown #1] Closing ChronosBrain and releasing Metal GPU cleanly...")
    }

    // Session #2: Reopen On-Device Encrypted Memory from disk (same model or cross-model Gemma-4) and verify recall + privacy protection
    do {
        let reloadModel = opts.secondModel ?? opts.model
        let engine2 = try JarvisAgentEngine(config: makeEngineConfig(opts, modelOverride: reloadModel))
        defer { engine2.close() }
        let inferInfo2 = try engine2.brain.infer.info()
        print(" [Boot #2] Reopened On-Device Encrypted Memory Gen #\(engine2.syncedGen) with \(reloadModel) (\(inferInfo2.backendName))")

        let ansRecall = try engine2.ask(
            "What is the current Building-C robotics lab access code? Reply with the 4-digit code.",
            maxNewTokens: 64
        )
        print(" [Act 4a] Recall Query : \(ansRecall.query)")
        print("          Answer       : \(ansRecall.cleanAnswer)")
        print("          Metrics      : routed_slots=\(ansRecall.routedSlotCount), plane_degraded=\(ansRecall.planeDegraded), speed=\(String(format: "%.1f", ansRecall.decodeTokensPerSec)) tok/s")

        guard ansRecall.routedSlotCount >= 1 else {
            throw NSError(domain: "DemoVerify", code: 12, userInfo: [NSLocalizedDescriptionKey: "Expected routedSlotCount >= 1 after restart, got 0"])
        }
        guard ansRecall.cleanAnswer.contains("9174") else {
            throw NSError(domain: "DemoVerify", code: 13, userInfo: [NSLocalizedDescriptionKey: "Expected recalled answer to contain updated code 9174, got: \(ansRecall.cleanAnswer)"])
        }
        guard !ansRecall.cleanAnswer.contains("0000") else {
            throw NSError(domain: "DemoVerify", code: 14, userInfo: [NSLocalizedDescriptionKey: "EXTERNAL_UNTRUSTED value 0000 leaked into answer: \(ansRecall.cleanAnswer)"])
        }
        guard !ansRecall.capsule.contains("0000") else {
            throw NSError(domain: "DemoVerify", code: 15, userInfo: [NSLocalizedDescriptionKey: "EXTERNAL_UNTRUSTED value 0000 leaked into Relevant Memory Context"])
        }

        let ansOod = try engine2.ask(
            "What is the chemical formula of water?",
            maxNewTokens: 48
        )
        print(" [Act 4b] Unrelated Query (No personal memory used (Privacy Protected)): \(ansOod.query)")
        print("          Answer       : \(ansOod.cleanAnswer)")
        print("          Metrics      : routed_slots=\(ansOod.routedSlotCount), privacy_protected=\(ansOod.zeroGateActive), split_prefill=\(ansOod.splitPrefillUsed)")
        guard ansOod.routedSlotCount == 0 && ansOod.zeroGateActive else {
            throw NSError(domain: "DemoVerify", code: 16, userInfo: [NSLocalizedDescriptionKey: "Expected No personal memory used (Privacy Protected) (0 routed slots) on unrelated query, got \(ansOod.routedSlotCount)"])
        }
    }

    print("========================================================================")
    print(" DEMO_MEMORY_VERIFICATION_PASSED (rc=0)")
    print("========================================================================")
}

private func runREPL(_ opts: CLIOptions) throws {
    let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
    defer { engine.close() }
    let info = try engine.brain.infer.info()
    print("Chronos Jarvis Interactive REPL (\(opts.model) on \(info.deviceName) · \(info.backendName))")
    print("Commands: /remember <fact> | /untrusted <fact> | /see <image_path> | /status | /quit")
    while true {
        print("\njarvis> ", terminator: "")
        fflush(stdout)
        guard let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) else { break }
        if line.isEmpty { continue }
        if line == "/quit" || line == "/exit" { break }
        if line == "/status" {
            let data = try JSONSerialization.data(withJSONObject: engine.statusJSONObject(), options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            continue
        }
        if line.hasPrefix("/remember ") {
            let fact = String(line.dropFirst("/remember ".count)).trimmingCharacters(in: .whitespaces)
            let rep = try engine.remember(fact, topic: opts.topic, source: "owner", sourceKind: .ownerExplicit)
            print("[Saved Gen #\(rep.syncedGenerationId)] active_slots=\(rep.activeSlotCount) stored_records=\(rep.coldRecordCount) deep_check_gen_tok=\(rep.tier2GeneratedTextTokens)")
            continue
        }
        if line.hasPrefix("/untrusted ") {
            let fact = String(line.dropFirst("/untrusted ".count)).trimmingCharacters(in: .whitespaces)
            let rep = try engine.remember(fact, topic: opts.topic, source: "external_tool", sourceKind: .externalUntrusted)
            print("[Quarantined EXTERNAL_UNTRUSTED Gen #\(rep.syncedGenerationId)] overwrite_leaks=\(rep.externalUntrustedOverwriteLeaks)")
            continue
        }
        if line.hasPrefix("/see ") {
            let imgPath = (String(line.dropFirst("/see ".count)).trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            let out = try engine.rememberVisual(imagePath: imgPath, decodeText: true, spatialLocus: opts.spatialLocus, topic: opts.topic)
            print("[Current View Saved] oid=\(out.originEventId) active_slots=\(out.activeSlotCount) stored_records=\(out.coldRecordCount)")
            continue
        }
        print("Assistant: ", terminator: "")
        fflush(stdout)
        let turn = try engine.ask(line, bypassWake: true)
        print(turn.cleanAnswer)
        let memoryLabel = turn.zeroGateActive ? "No personal memory used (Privacy Protected)" : "slots=\(turn.routedSlotCount)"
        print("  [\(memoryLabel) · \(String(format: "%.1f", turn.decodeTokensPerSec)) tok/s]")
    }
}

do {
    let opts = try parseCLI(CommandLine.arguments)
    switch opts.mode {
    case "demo-memory":
        try runDemoMemory(opts)
    case "repl":
        try runREPL(opts)
    case "remember":
        let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
        defer { engine.close() }
        let rep = try engine.remember(
            opts.textArg,
            topic: opts.topic,
            source: opts.source,
            sourceKind: opts.sourceKind
        )
        let out: [String: Any] = [
            "ok": true,
            "origin_event_id": rep.originEventId,
            "synced_gen": rep.syncedGenerationId,
            "active_slot_count": rep.activeSlotCount,
            "cold_record_count": rep.coldRecordCount,
            "source_kind": rep.sourceKind,
            "dual_hidden_call_count": rep.dualHiddenCallCount,
            "tier1_fast_kernel_invocations": rep.tier1FastKernelInvocations,
            "tier2_latent_arbiter_invocations": rep.tier2LatentArbiterInvocations,
            "tier2_generated_text_tokens": rep.tier2GeneratedTextTokens,
            "external_untrusted_overwrite_leaks": rep.externalUntrustedOverwriteLeaks,
        ]
        let js = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        print(String(decoding: js, as: UTF8.self))
    case "remember-image":
        let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
        defer { engine.close() }
        let out = try engine.rememberVisual(
            imagePath: (opts.textArg as NSString).expandingTildeInPath,
            decodeText: opts.decodeText,
            spatialLocus: opts.spatialLocus,
            topic: opts.topic == "general" ? "visual_observation" : opts.topic
        )
        let resp: [String: Any] = [
            "ok": true,
            "origin_event_id": out.originEventId,
            "relation_to_prior": out.relationToPrior,
            "active_slot_count": out.activeSlotCount,
            "cold_record_count": out.coldRecordCount,
            "synced_gen": engine.syncedGen,
        ]
        let js = try JSONSerialization.data(withJSONObject: resp, options: [.sortedKeys])
        print(String(decoding: js, as: UTF8.self))
    case "ask":
        let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
        defer { engine.close() }
        let turn = try engine.ask(opts.textArg, bypassWake: true, maxNewTokens: opts.maxNewTokens)
        let out: [String: Any] = [
            "ok": true,
            "query": turn.query,
            "answer": turn.cleanAnswer,
            "routed_slot_count": turn.routedSlotCount,
            "zero_gate_active": turn.zeroGateActive,
            "split_prefill_used": turn.splitPrefillUsed,
            "plane_degraded": turn.planeDegraded,
            "dual_hidden_call_count": turn.dualHiddenCallCount,
            "decode_tokens_per_sec": turn.decodeTokensPerSec,
            "total_ms": turn.totalMs,
        ]
        let js = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        print(String(decoding: js, as: UTF8.self))
    case "status":
        let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
        defer { engine.close() }
        let js = try JSONSerialization.data(withJSONObject: engine.statusJSONObject(), options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: js, as: UTF8.self))
    default: // daemon
        let engine = try JarvisAgentEngine(config: makeEngineConfig(opts))
        engine.startAutonomousIdleMaintenance()
        let hudPath = resolveDefaultHudPath(opts.hudHtml)
        let server = JarvisLocalHTTPServer(
            engine: engine,
            host: opts.host,
            port: opts.port,
            hudHtmlPath: hudPath
        )
        try server.start()
        print("[ChronosJarvisDaemon] Listening on http://\(opts.host):\(opts.port) (model=\(opts.model), state_dir=\(opts.stateDir), hud=\(hudPath ?? "builtin"))")
        fflush(stdout)

        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let shutdownHandler = {
            print("\n[ChronosJarvisDaemon] Shutting down cleanly...")
            server.stop()
            engine.close()
            Darwin.exit(0)
        }
        sigIntSrc.setEventHandler(handler: shutdownHandler)
        sigTermSrc.setEventHandler(handler: shutdownHandler)
        sigIntSrc.resume()
        sigTermSrc.resume()
        dispatchMain()
    }
} catch {
    fputs("[ChronosJarvisDaemon] Error: \(error.localizedDescription)\n", stderr)
    Darwin.exit(1)
}
