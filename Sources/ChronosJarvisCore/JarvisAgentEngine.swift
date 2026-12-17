// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosInferKit
import ChronosKit
import ChronosLearnKit
import Foundation

public struct JarvisEngineConfig: Sendable {
    public var agentName: String
    public var wakeWord: String
    public var modelIdOrPath: String
    public var vlmModelIdOrPath: String?
    public var asrModelIdOrPath: String?
    public var ttsModelIdOrPath: String?
    public var stateDir: String
    public var emCacheDir: String?
    public var stagingDir: String?
    public var cacheDir: String?
    public var speaker: String
    public var disclosureMode: String
    public var requireWakeWord: Bool
    public var maxSeqTokens: Int32
    public var maxNewTokens: Int32
    public var preferMetal: Bool
    public var tauAmbig: Float

    public init(
        agentName: String = "贾维斯",
        wakeWord: String = "贾维斯,jarvis",
        modelIdOrPath: String = ChronosModelLoader.defaultLLMModelId,
        vlmModelIdOrPath: String? = nil,
        asrModelIdOrPath: String? = nil,
        ttsModelIdOrPath: String? = nil,
        stateDir: String,
        emCacheDir: String? = nil,
        stagingDir: String? = nil,
        cacheDir: String? = nil,
        speaker: String = "serena",
        disclosureMode: String = "PUBLIC_TEXT_PRIVATE_BADGE",
        requireWakeWord: Bool = false,
        maxSeqTokens: Int32 = 2048,
        maxNewTokens: Int32 = 160,
        preferMetal: Bool = true,
        tauAmbig: Float = 0.42
    ) {
        self.agentName = agentName
        self.wakeWord = wakeWord
        self.modelIdOrPath = modelIdOrPath
        self.vlmModelIdOrPath = vlmModelIdOrPath
        self.asrModelIdOrPath = asrModelIdOrPath
        self.ttsModelIdOrPath = ttsModelIdOrPath
        self.stateDir = stateDir
        self.emCacheDir = emCacheDir
        self.stagingDir = stagingDir
        self.cacheDir = cacheDir
        self.speaker = speaker
        self.disclosureMode = disclosureMode
        self.requireWakeWord = requireWakeWord
        self.maxSeqTokens = maxSeqTokens
        self.maxNewTokens = maxNewTokens
        self.preferMetal = preferMetal
        self.tauAmbig = tauAmbig
    }
}

public struct JarvisIngestReport: Sendable, Equatable {
    public let originEventId: String
    public let relationToPrior: Int32
    public let activeSlotCount: Int32
    public let coldRecordCount: Int32
    public let syncedGenerationId: Int32
    public let sourceKind: Int32
    public let dualHiddenCallCount: UInt64
    public let tier1FastKernelInvocations: UInt64
    public let tier2LatentArbiterInvocations: UInt64
    public let tier2GeneratedTextTokens: UInt64
    public let partialSpanSupersedeEdges: UInt64
    public let hardContradictEdges: UInt64
    public let externalUntrustedTier2SyncTriggers: UInt64
    public let externalUntrustedOverwriteLeaks: UInt64
}

public struct JarvisTurnReport: Sendable, Equatable {
    public let query: String
    public let rawAnswer: String
    public let cleanAnswer: String
    public let capsule: String
    public let routedSlotCount: Int32
    public let zeroGateActive: Bool
    public let splitPrefillUsed: Bool
    public let planeDegraded: Bool
    public let dualHiddenCallCount: UInt64
    public let decodeTokensPerSec: Double
    public let totalMs: Double
    public let wakeGated: Bool
}

public struct JarvisHistoryItem: Sendable, Codable, Equatable {
    public let tsLocal: String
    public let source: String
    public let syncedGen: Int32
    public let learnedGen: Int32
    public let ttfaMs: Double
    public let transcript: String
    public let reply: String
    public let action: String

    enum CodingKeys: String, CodingKey {
        case tsLocal = "ts_local"
        case source
        case syncedGen = "synced_gen"
        case learnedGen = "learned_gen"
        case ttfaMs = "ttfa_ms"
        case transcript
        case reply
        case action
    }
}

/// Pure public-SDK (`ChronosKit v0.6.16+`) macOS Sovereign Resident Agent Engine.
///
/// Uses zero private Chronos headers:
/// - `ChronosBrain` (`ChronosLearnSession` + `ChronosInferSession` + `0x100 VSP1` latent slow arbiter + `.v9ek` fast kernel)
/// - Optional `ChronosVLMSession`, `ChronosASRSession`, `ChronosTTSSession`
public final class JarvisAgentEngine: @unchecked Sendable {
    public let config: JarvisEngineConfig
    public let brain: ChronosBrain
    public private(set) var tts: ChronosTTSSession?

    private let lock = NSRecursiveLock()
    private var isClosed = false

    // Live runtime state for MenuBar + HUD + VoiceProcessingIO Barge-In Daemon
    public var agentName: String
    public var wakeWord: String
    public var speaker: String
    public var disclosureMode: String
    public var requireWakeWord: Bool
    public var micMuted: Bool = false
    public var privateSession: Bool = false
    public var proactiveEnabled: Bool = true
    public var currentStatus: String = "STANDBY"
    public var currentLifecycle: String = "READY"
    public var micRmsNorm: Double = 0.0
    public var speakerRmsNorm: Double = 0.0
    public var bgRms: Double = 35.0
    public var followupDeadline: Date = .distantPast
    public var lastTranscript: String = ""
    public var lastReply: String = ""
    public var lastOverheardTranscript: String = ""
    public var activeReplyPartial: String = ""
    public var lastRoutedCapsule: String = ""
    public var lastRoutedSlots: Int32 = 0
    public var lastAsrMs: Double = 0.0
    public var lastTtfaMs: Double = 0.0
    public var lastTokPerSec: Double = 0.0
    public var syncedGen: Int32 = 0
    public var hotSha256: String = ""
    public var history: [JarvisHistoryItem] = []
    private var activeEpoch: UInt64 = 1

    private struct ResolvedLocalBundle {
        let modelDir: String
        let v9rkPath: String?
        let v9ekPath: String?
    }

    private static func resolveLocalBundle(
        _ spec: String,
        stagingDir: String?,
        cacheDir: String?
    ) -> ResolvedLocalBundle? {
        let fm = FileManager.default
        let home = NSHomeDirectory()

        func inspectCandidate(_ dirURL: URL, outerRoot: URL?) -> ResolvedLocalBundle? {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            let cfgPath = dirURL.appendingPathComponent("config.json").path
            guard fm.fileExists(atPath: cfgPath) else {
                return nil
            }
            let realDir = dirURL.resolvingSymlinksInPath()
            let v9rkCand = dirURL.appendingPathComponent(ChronosModelLoader.defaultV9rkFilename)
            let realV9rk = fm.fileExists(atPath: v9rkCand.path)
                ? v9rkCand.resolvingSymlinksInPath().path
                : nil

            var v9ekCands: [URL] = [
                dirURL.appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
                dirURL.deletingLastPathComponent().appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
                realDir.appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
                realDir.deletingLastPathComponent().appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
            ]
            if let root = outerRoot {
                v9ekCands.insert(root.appendingPathComponent(ChronosModelLoader.defaultV9ekFilename), at: 1)
            }
            let realV9ek = v9ekCands.first(where: { fm.fileExists(atPath: $0.path) })?
                .resolvingSymlinksInPath().path

            return ResolvedLocalBundle(
                modelDir: realDir.path,
                v9rkPath: realV9rk,
                v9ekPath: realV9ek
            )
        }

        let expandedSpec = (spec as NSString).expandingTildeInPath
        var specIsDir: ObjCBool = false
        if fm.fileExists(atPath: expandedSpec, isDirectory: &specIsDir) {
            let u = specIsDir.boolValue
                ? URL(fileURLWithPath: expandedSpec, isDirectory: true)
                : URL(fileURLWithPath: expandedSpec).deletingLastPathComponent()
            if let hit = inspectCandidate(u, outerRoot: u.deletingLastPathComponent()) {
                return hit
            }
        }

        let slug = spec.split(separator: "/").last.map(String.init) ?? spec
        let rawRoots: [String?] = [
            stagingDir,
            cacheDir,
            "\(home)/.cache/chronos/models",
            "\(home)/Library/Caches/Chronos/models",
        ]
        for rawRoot in rawRoots {
            guard let r = rawRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else {
                continue
            }
            let rootURL = URL(fileURLWithPath: (r as NSString).expandingTildeInPath, isDirectory: true)
            let candDir = rootURL.appendingPathComponent(slug, isDirectory: true)
            if let hit = inspectCandidate(candDir, outerRoot: rootURL) {
                return hit
            }
        }
        return nil
    }

    public init(config: JarvisEngineConfig) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: config.stateDir, withIntermediateDirectories: true)
        let effectiveEmCache = config.emCacheDir ?? URL(fileURLWithPath: config.stateDir)
            .appendingPathComponent("em_cache", isDirectory: true).path
        try fm.createDirectory(atPath: effectiveEmCache, withIntermediateDirectories: true)

        let openedBrain: ChronosBrain
        if let local = Self.resolveLocalBundle(
            config.modelIdOrPath,
            stagingDir: config.stagingDir,
            cacheDir: config.cacheDir
        ) {
            openedBrain = try ChronosBrain(
                modelPath: local.modelDir,
                v9rkPath: local.v9rkPath,
                v9ekPath: local.v9ekPath,
                stateDir: config.stateDir,
                emCacheDir: effectiveEmCache,
                capsuleFormat: .structuredAntiBleed,
                maxSeqTokens: config.maxSeqTokens,
                preferMetal: config.preferMetal,
                autoSave: true,
                enableSplitPrefill: true,
                tauAmbig: config.tauAmbig
            )
        } else {
            openedBrain = try ChronosBrain.fromPretrained(
                config.modelIdOrPath,
                stateDir: config.stateDir,
                capsuleFormat: .structuredAntiBleed,
                stagingDir: config.stagingDir ?? config.cacheDir,
                cacheDir: nil,
                maxSeqTokens: config.maxSeqTokens,
                preferMetal: config.preferMetal,
                autoSave: true,
                enableSplitPrefill: true,
                emCacheDir: effectiveEmCache,
                tauAmbig: config.tauAmbig
            )
        }

        // deterministic greedy sampling for reliable factual recall & tool grounding
        try? openedBrain.infer.configureSampling(
            temperature: 0.0,
            topP: 1.0,
            topK: 1,
            repeatPenalty: 1.05,
            seed: 42,
            disableThinking: true
        )

        do {
            if let vlmModel = config.vlmModelIdOrPath, !vlmModel.isEmpty {
                let vlmSess: ChronosVLMSession
                if let localVlm = Self.resolveLocalBundle(vlmModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    vlmSess = try ChronosVLMSession(modelDir: localVlm.modelDir)
                } else {
                    vlmSess = try ChronosVLMSession.fromPretrained(
                        vlmModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
                try openedBrain.attachVLM(vlmSess, ownsVLM: true)
            }

            if let asrModel = config.asrModelIdOrPath, !asrModel.isEmpty {
                let asrSess: ChronosASRSession
                if let localAsr = Self.resolveLocalBundle(asrModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    asrSess = try ChronosASRSession(modelDir: localAsr.modelDir)
                } else {
                    asrSess = try ChronosASRSession.fromPretrained(
                        asrModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
                try openedBrain.attachASR(asrSess, ownsASR: true)
            }

            var loadedTts: ChronosTTSSession? = nil
            if let ttsModel = config.ttsModelIdOrPath, !ttsModel.isEmpty {
                if let localTts = Self.resolveLocalBundle(ttsModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    loadedTts = try ChronosTTSSession(modelDir: localTts.modelDir)
                } else {
                    loadedTts = try ChronosTTSSession.fromPretrained(
                        ttsModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
            }
            self.tts = loadedTts
        } catch {
            openedBrain.close()
            throw error
        }

        self.config = config
        self.brain = openedBrain
        self.agentName = config.agentName
        self.wakeWord = config.wakeWord
        self.speaker = config.speaker
        self.disclosureMode = config.disclosureMode
        self.requireWakeWord = config.requireWakeWord

        if let info = try? openedBrain.learn.info() {
            self.syncedGen = info.currentGenerationId
            self.hotSha256 = info.hotCognitiveDigest
        }
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        let ttsRef = tts
        tts = nil
        lock.unlock()
        ttsRef?.destroy()
        brain.close()
    }

    public func currentEpoch() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return activeEpoch
    }

    @discardableResult
    public func interruptAudio(requestedEpoch: UInt64? = nil) -> UInt64 {
        lock.lock()
        activeEpoch &+= 1
        let ep = activeEpoch
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        lock.unlock()
        brain.infer.cancel()
        tts?.cancel()
        return ep
    }

    /// Sovereign or external memory ingestion (`OWNER_EXPLICIT`, `PASSIVE_OBSERVE`, or `EXTERNAL_UNTRUSTED` zero-trust isolation).
    public func remember(
        _ text: String,
        topic: String = "general",
        source: String = "owner",
        sourceKind: ChronosLearnSource = .ownerExplicit,
        observedAtUtc: String = "NOW",
        spatialScope: ChronosLearnSpatialScope = .domainWide,
        spatialLocus: String? = nil
    ) throws -> JarvisIngestReport {
        lock.lock()
        defer { lock.unlock() }

        let outcome = try brain.remember(
            text,
            topic: topic,
            source: source,
            sourceKind: sourceKind,
            observedAtUtc: observedAtUtc,
            spatialScope: spatialScope,
            spatialLocus: spatialLocus
        )
        let saved = try brain.save(stateDir: config.stateDir)
        syncedGen = saved.generationId
        hotSha256 = saved.hotSha256

        let tel = try brain.epistemicTelemetry()
        return JarvisIngestReport(
            originEventId: outcome.originEventId,
            relationToPrior: outcome.relationToPrior,
            activeSlotCount: outcome.activeSlotCount,
            coldRecordCount: outcome.coldRecordCount,
            syncedGenerationId: saved.generationId,
            sourceKind: sourceKind.rawValue,
            dualHiddenCallCount: brain.dualHiddenCallCount,
            tier1FastKernelInvocations: tel.tier1FastKernelInvocations,
            tier2LatentArbiterInvocations: tel.tier2LatentArbiterInvocations,
            tier2GeneratedTextTokens: tel.tier2GeneratedTextTokens,
            partialSpanSupersedeEdges: tel.partialSpanSupersedeEdges,
            hardContradictEdges: tel.hardContradictEdges,
            externalUntrustedTier2SyncTriggers: tel.externalUntrustedTier2SyncTriggers,
            externalUntrustedOverwriteLeaks: tel.externalUntrustedOverwriteLeaks
        )
    }

    /// Visual perception direct manifold tap (`Plane A2`, `LOCAL_FOV`) when a `ChronosVLMSession` is attached.
    public func rememberVisual(
        imagePath: String,
        decodeText: Bool = false,
        spatialLocus: String? = nil,
        topic: String = "visual_observation"
    ) throws -> ChronosLearnIngestOutcome {
        lock.lock()
        defer { lock.unlock() }
        let out = try brain.rememberVisual(
            imagePath: imagePath,
            decodeText: decodeText,
            topic: topic,
            spatialScope: .localFov,
            spatialLocus: spatialLocus
        )
        let saved = try brain.save(stateDir: config.stateDir)
        syncedGen = saved.generationId
        hotSha256 = saved.hotSha256
        return out
    }

    /// Full conversational or programmatic turn with optional wake-word gating, memory routing, and `Split-Prefill` `ZERO_GATE`.
    public func ask(
        _ rawText: String,
        bypassWake: Bool = true,
        source: String = "local_user",
        learnDeclarativeUpdate: Bool = false,
        topic: String = "dialogue",
        maxNewTokens: Int32? = nil,
        onToken: ((String) -> Bool)? = nil
    ) throws -> JarvisTurnReport {
        let now = Date()
        let needWake: Bool
        let curWakeCfg: String
        let inFollowup: Bool
        lock.lock()
        needWake = self.requireWakeWord && !bypassWake
        curWakeCfg = self.wakeWord
        inFollowup = now < self.followupDeadline
        lock.unlock()

        let effectiveQuery: String
        if needWake {
            let dec = JarvisWakeParser.parse(
                transcript: rawText,
                wakeWordsConfig: curWakeCfg,
                inFollowupWindow: inFollowup
            )
            if !dec.triggered {
                lock.lock()
                lastOverheardTranscript = rawText
                lock.unlock()
                return JarvisTurnReport(
                    query: rawText,
                    rawAnswer: "",
                    cleanAnswer: "",
                    capsule: "",
                    routedSlotCount: 0,
                    zeroGateActive: true,
                    splitPrefillUsed: false,
                    planeDegraded: false,
                    dualHiddenCallCount: brain.dualHiddenCallCount,
                    decodeTokensPerSec: 0.0,
                    totalMs: 0.0,
                    wakeGated: true
                )
            }
            if dec.wakeOnly {
                let greeting = "我在，请说。"
                lock.lock()
                followupDeadline = Date().addingTimeInterval(30.0)
                lastTranscript = rawText
                lastReply = greeting
                lastOverheardTranscript = ""
                lock.unlock()
                return JarvisTurnReport(
                    query: rawText,
                    rawAnswer: greeting,
                    cleanAnswer: greeting,
                    capsule: "",
                    routedSlotCount: 0,
                    zeroGateActive: true,
                    splitPrefillUsed: false,
                    planeDegraded: false,
                    dualHiddenCallCount: brain.dualHiddenCallCount,
                    decodeTokensPerSec: 0.0,
                    totalMs: 0.5,
                    wakeGated: false
                )
            }
            effectiveQuery = dec.cleanedTranscript
        } else {
            effectiveQuery = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        lock.lock()
        currentStatus = "THINKING"
        activeReplyPartial = ""
        lastOverheardTranscript = ""
        let isPrivate = self.privateSession
        lock.unlock()

        var learnedGen: Int32 = 0
        if learnDeclarativeUpdate && !isPrivate {
            let rep = try remember(effectiveQuery, topic: topic, source: source, sourceKind: .ownerExplicit)
            learnedGen = rep.syncedGenerationId
        }

        let tokenLimit = maxNewTokens ?? config.maxNewTokens
        let ans = try brain.ask(
            effectiveQuery,
            maxNewTokens: tokenLimit,
            onToken: { [weak self] _, _, piece in
                if let self = self {
                    self.lock.lock()
                    self.activeReplyPartial += piece
                    self.lock.unlock()
                }
                if let cb = onToken {
                    return cb(piece)
                }
                return true
            }
        )

        let clean = JarvisWakeParser.cleanSpokenReply(ans.text)
        let displayReply = clean.isEmpty ? ans.text.trimmingCharacters(in: .whitespacesAndNewlines) : clean

        let tsFmt = DateFormatter()
        tsFmt.dateFormat = "HH:mm:ss"
        let tsStr = tsFmt.string(from: Date())

        lock.lock()
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        lastTranscript = effectiveQuery
        lastReply = displayReply
        lastRoutedCapsule = ans.capsule
        lastRoutedSlots = ans.routedSlotCount
        lastTtfaMs = ans.inferOutput.prefillMs
        lastTokPerSec = ans.inferOutput.decodeTokensPerSec
        followupDeadline = Date().addingTimeInterval(30.0)
        if let info = try? brain.learn.info() {
            syncedGen = max(syncedGen, info.currentGenerationId)
            if hotSha256.isEmpty {
                hotSha256 = info.hotCognitiveDigest
            }
        }
        let item = JarvisHistoryItem(
            tsLocal: tsStr,
            source: source,
            syncedGen: syncedGen,
            learnedGen: learnedGen,
            ttfaMs: (ans.inferOutput.prefillMs * 10.0).rounded() / 10.0,
            transcript: effectiveQuery,
            reply: displayReply,
            action: ""
        )
        history.insert(item, at: 0)
        if history.count > 24 {
            history.removeLast(history.count - 24)
        }
        lock.unlock()

        return JarvisTurnReport(
            query: effectiveQuery,
            rawAnswer: ans.text,
            cleanAnswer: displayReply,
            capsule: ans.capsule,
            routedSlotCount: ans.routedSlotCount,
            zeroGateActive: ans.zeroGateActive,
            splitPrefillUsed: ans.splitPrefillUsed,
            planeDegraded: ans.planeDegraded,
            dualHiddenCallCount: ans.dualHiddenCallCount,
            decodeTokensPerSec: ans.inferOutput.decodeTokensPerSec,
            totalMs: ans.inferOutput.totalMs,
            wakeGated: false
        )
    }

    /// Transcribes 16 kHz mono Float32 PCM via `ChronosASRSession` if attached.
    public func transcribePCM16k(_ samples: [Float], language: String? = nil) throws -> ChronosASROutput {
        guard let asrSession = brain.asr else {
            throw NSError(
                domain: "ChronosJarvis.ASRUnavailable",
                code: -95,
                userInfo: [NSLocalizedDescriptionKey: "ASR model not loaded. Pass --asr-model AtomGradient/Qwen3-Chronos-ASR-0.6B to enable voice transcription."]
            )
        }
        let out = try asrSession.transcribe(pcmSamples: samples, sampleRateHz: 16000, language: language)
        lock.lock()
        lastAsrMs = out.elapsedMs
        lock.unlock()
        return out
    }

    /// Synthesizes 24 kHz mono Int16 PCM via `ChronosTTSSession` if attached.
    public func synthesizePCM24kInt16(
        text: String,
        voice: String? = nil,
        onChunkInt16: ((Data) -> Bool)? = nil
    ) throws -> Data {
        guard let ttsSession = self.tts else {
            throw NSError(
                domain: "ChronosJarvis.TTSUnavailable",
                code: -95,
                userInfo: [NSLocalizedDescriptionKey: "TTS model not loaded. Pass --tts-model AtomGradient/Qwen3-Chronos-TTS-0.6B to enable voice synthesis."]
            )
        }
        let voiceId = voice ?? self.speaker
        lock.lock()
        currentStatus = "SPEAKING"
        lock.unlock()
        defer {
            lock.lock()
            if currentStatus == "SPEAKING" {
                currentStatus = "STANDBY"
            }
            speakerRmsNorm = 0.0
            lock.unlock()
        }

        let out = try ttsSession.synthesize(
            text: text,
            voiceId: voiceId,
            onAudioChunk: { [weak self] _, f32Chunk, _ in
                let pcmData = Self.float32ToInt16LEData(f32Chunk)
                if let self = self, !f32Chunk.isEmpty {
                    var sumSq: Double = 0.0
                    for v in f32Chunk { sumSq += Double(v * v) }
                    let rms = sqrt(sumSq / Double(f32Chunk.count))
                    self.lock.lock()
                    self.speakerRmsNorm = min(1.0, rms)
                    self.lock.unlock()
                }
                if let cb = onChunkInt16 {
                    return cb(pcmData)
                }
                return true
            }
        )
        return Self.float32ToInt16LEData(out.pcmSamples)
    }

    public static func float32ToInt16LEData(_ samples: [Float]) -> Data {
        var i16 = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let clamped = max(-1.0, min(1.0, samples[i]))
            i16[i] = Int16((clamped * 32767.0).rounded())
        }
        return i16.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Parses standard 16-bit PCM WAV bytes into mono Float32 samples in `[-1, 1]`.
    public static func decodeWavInt16ToFloat32(_ wavData: Data) -> [Float] {
        guard wavData.count > 44 else { return [] }
        let payload = wavData.subdata(in: 44..<wavData.count)
        let sampleCount = payload.count / 2
        if sampleCount <= 0 { return [] }
        var out = [Float](repeating: 0.0, count: sampleCount)
        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                let s = Int16(littleEndian: base[i])
                out[i] = Float(s) / 32768.0
            }
        }
        return out
    }

    public func statusJSONObject() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }

        let learnInfo = try? brain.learn.info()
        let inferInfo = try? brain.infer.info()
        let tel = try? brain.epistemicTelemetry()
        let remFollowup = max(0.0, followupDeadline.timeIntervalSinceNow)
        let hideText = (disclosureMode == "METRICS_ONLY") || privateSession

        let histObjs: [[String: Any]] = hideText ? [] : history.map { h in
            [
                "ts_local": h.tsLocal,
                "source": h.source,
                "synced_gen": h.syncedGen,
                "learned_gen": h.learnedGen,
                "ttfa_ms": h.ttfaMs,
                "transcript": h.transcript,
                "reply": h.reply,
                "action": h.action,
            ]
        }

        let summaryLines = [
            "SDK: ChronosKit v0.6.16 (H/C ⊥ E_m, Capsule Format=3 Anti-Bleed)",
            "LLM: \(config.modelIdOrPath) (\(inferInfo?.backendName ?? "metal") · \(inferInfo?.deviceName ?? "Apple Silicon"))",
            "Memory: Gen #\(syncedGen) · Hot Slots=\(learnInfo?.activeSlotCount ?? 0)/\(learnInfo?.maxHotSlots ?? 32) · Cold Records=\(learnInfo?.coldRecordCount ?? 0)",
            "Epistemic: .v9ek=\((tel?.hasV9ekFastKernel == true) ? "ON" : "OFF") · Tier-1=\(tel?.tier1FastKernelInvocations ?? 0) · Tier-2 VSP1=\(tel?.tier2LatentArbiterInvocations ?? 0) (gen_tok=\(tel?.tier2GeneratedTextTokens ?? 0))",
        ]

        return [
            "ok": true,
            "sdk_version": "0.6.16",
            "agent_name": agentName,
            "wake_word": wakeWord,
            "speaker": speaker,
            "tts_voices": ["serena", "vivian", "eric", "ryan"],
            "tts_default_voice": "serena",
            "lifecycle": currentLifecycle,
            "boot_stage": "READY",
            "status": currentStatus,
            "mic_muted": micMuted,
            "mic_listening_enabled": !micMuted,
            "require_wake_word": requireWakeWord,
            "private_session": privateSession,
            "proactive_enabled": proactiveEnabled,
            "last_secret_redacted": 0,
            "disclosure_mode": disclosureMode,
            "disclosure_remaining_s": 1800,
            "disclosure_pending_mode": "",
            "followup_remaining_s": (remFollowup * 10.0).rounded() / 10.0,
            "mic_rms": micRmsNorm,
            "speaker_rms": speakerRmsNorm,
            "bg_rms": bgRms,
            "synced_gen": syncedGen,
            "active_hot_slots": learnInfo?.activeSlotCount ?? 0,
            "cold_total": learnInfo?.coldRecordCount ?? 0,
            "hot_sha256": hotSha256,
            "backend": inferInfo?.backendName ?? "metal",
            "execution_mode": "ChronosKit-v0.6.16",
            "node": inferInfo?.deviceName ?? "macOS Apple Silicon",
            "asr_ready": brain.asr != nil,
            "tts_ready": tts != nil,
            "vlm_ready": brain.vlm != nil,
            "active_tools": 0,
            "last_asr_ms": (lastAsrMs * 10.0).rounded() / 10.0,
            "last_ttfa_ms": (lastTtfaMs * 10.0).rounded() / 10.0,
            "last_tok_per_s": (lastTokPerSec * 10.0).rounded() / 10.0,
            "last_routed_slots": lastRoutedSlots,
            "last_routed_tool": lastRoutedSlots > 0 ? "manifold_format3" : "zero_gate",
            "last_routed_capsule": (disclosureMode == "LAB_SHOWCASE" && !privateSession) ? lastRoutedCapsule : "",
            "last_transcript": hideText ? "" : lastTranscript,
            "last_reply": hideText ? "" : lastReply,
            "last_overheard_transcript": hideText ? "" : lastOverheardTranscript,
            "active_reply_partial": hideText ? "" : activeReplyPartial,
            "active_turn_routed_slots": lastRoutedSlots,
            "active_turn_elapsed_ms": 0,
            "active_turn_tts_underruns": 0,
            "office_summary": summaryLines.joined(separator: "\n"),
            "epistemic_telemetry": [
                "has_v9ek_fast_kernel": tel?.hasV9ekFastKernel ?? false,
                "tier1_fast_kernel_invocations": tel?.tier1FastKernelInvocations ?? 0,
                "tier2_latent_arbiter_invocations": tel?.tier2LatentArbiterInvocations ?? 0,
                "tier2_generated_text_tokens": tel?.tier2GeneratedTextTokens ?? 0,
                "partial_span_supersede_edges": tel?.partialSpanSupersedeEdges ?? 0,
                "hard_contradict_edges": tel?.hardContradictEdges ?? 0,
                "external_untrusted_tier2_sync_triggers": tel?.externalUntrustedTier2SyncTriggers ?? 0,
                "external_untrusted_overwrite_leaks": tel?.externalUntrustedOverwriteLeaks ?? 0,
                "dual_hidden_call_count": brain.dualHiddenCallCount,
            ],
            "history": histObjs,
        ]
    }

    public func applyConfigPatch(_ obj: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        if let m = obj["mic_muted"] as? Bool { micMuted = m }
        if let w = obj["require_wake_word"] as? Bool { requireWakeWord = w }
        if let p = obj["private_session"] as? Bool { privateSession = p }
        if let pr = obj["proactive_enabled"] as? Bool { proactiveEnabled = pr }
        if let spk = obj["speaker"] as? String, !spk.isEmpty { speaker = spk }
        if let ww = obj["wake_word"] as? String, !ww.isEmpty { wakeWord = ww }
        if let dm = obj["disclosure_mode"] as? String,
           ["METRICS_ONLY", "PUBLIC_TEXT_PRIVATE_BADGE", "LAB_SHOWCASE"].contains(dm) {
            disclosureMode = dm
        }
    }

    public func updateAudioMeter(_ obj: [String: Any]) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        if let mr = (obj["mic_rms"] as? NSNumber)?.doubleValue {
            micRmsNorm = min(1.0, max(0.0, mr / 32768.0))
        }
        if let sr = (obj["speaker_rms"] as? NSNumber)?.doubleValue {
            speakerRmsNorm = min(1.0, max(0.0, sr / 32768.0))
        }
        if let bg = (obj["bg_rms"] as? NSNumber)?.doubleValue, bg >= 0.0 {
            bgRms = bg
        }
        if let rec = obj["recording"] as? Bool {
            if rec && currentStatus == "STANDBY" {
                currentStatus = "LISTENING"
            } else if !rec && currentStatus == "LISTENING" {
                currentStatus = "STANDBY"
            }
        }
        let remFollowup = max(0.0, followupDeadline.timeIntervalSinceNow)
        return [
            "ok": true,
            "mic_muted": micMuted,
            "wake_gated": requireWakeWord && remFollowup <= 0.1,
        ]
    }
}
