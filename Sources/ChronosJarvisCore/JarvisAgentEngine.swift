// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if canImport(ChronosInferC)
import ChronosInferC
#endif
import ChronosInferKit
import ChronosKit
import ChronosLearnKit
import Foundation

public struct JarvisEngineConfig: Sendable {
    public static let defaultPlainSpokenSystemPrompt =
        "不允许输出任何 Markdown 格式（禁止使用星号、井号、反引号、代码块、破折号列表或数字编号列表）和任何 Emoji 表情符号，只使用自然简练的纯文本口语回答。"

    public var agentName: String
    public var wakeWord: String
    public var systemPrompt: String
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
        systemPrompt: String = Self.defaultPlainSpokenSystemPrompt,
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
        maxNewTokens: Int32 = 384,
        preferMetal: Bool = true,
        tauAmbig: Float = 0.42
    ) {
        self.agentName = agentName
        self.wakeWord = wakeWord
        self.systemPrompt = systemPrompt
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

/// Pure public-SDK (`ChronosKit v0.6.17+`) macOS On-Device Resident Agent Engine.
///
/// Uses zero private Chronos headers:
/// - `ChronosBrain` (`ChronosLearnSession` + `ChronosInferSession` + deep conflict check + `.v9ek` fast kernel)
/// - Optional `ChronosVLMSession`, `ChronosASRSession`, `ChronosTTSSession`
/// - Strict two-lock concurrency: `computeLock` serializes all Metal/FFI execution single-flight while
///   `stateLock` serves `/health`, `/api/status`, `/api/levels`, and `/v1/audio/interrupt` with zero blocking.
public final class JarvisAgentEngine: @unchecked Sendable {
    /// Natural spoken reply budget for low-latency conversational voice turns.
    public static let defaultVoiceMaxNewTokens: Int32 = 160
    public let config: JarvisEngineConfig
    public let brain: ChronosBrain
    public private(set) var tts: ChronosTTSSession?

    /// Serializes all stateful Metal / `ChronosBrain` / ASR / VLM / TTS operations single-flight.
    private let computeLock = NSRecursiveLock()
    /// Protects lightweight UI/HTTP telemetry state for non-blocking status polling & instant barge-in.
    private let stateLock = NSLock()
    private var isClosed = false

    // Live runtime state (protected by `stateLock`)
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

    // Cached FFI telemetry snapshot (refreshed under `computeLock`, read under `stateLock`)
    private var cachedActiveHotSlots: Int32 = 0
    private var cachedMaxHotSlots: Int32 = 32
    private var cachedColdRecordCount: Int32 = 0
    private var cachedBackendName: String = "metal"
    private var cachedDeviceName: String = "macOS Apple Silicon"
    private var cachedHasV9ek: Bool = false
    private var cachedTier1Calls: UInt64 = 0
    private var cachedTier2Calls: UInt64 = 0
    private var cachedTier2GenTokens: UInt64 = 0
    private var cachedPartialSupersedeEdges: UInt64 = 0
    private var cachedHardContradictEdges: UInt64 = 0
    private var cachedUntrustedTier2Triggers: UInt64 = 0
    private var cachedUntrustedOverwriteLeaks: UInt64 = 0
    private var cachedDualHiddenCalls: UInt64 = 0
    private let hasASR: Bool
    private let hasVLM: Bool
    private let hasTTS: Bool

    private struct ResolvedLocalBundle {
        let modelDir: String
        let v9rkPath: String?
        let visionV9rkPath: String?
        let v9ekPath: String?
    }

    private static func defaultCandidateModelRoots(stagingDir: String?, cacheDir: String?) -> [String] {
        let home = NSHomeDirectory()
        var roots: [String] = []
        for explicit in [stagingDir, cacheDir] {
            if let s = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                roots.append((s as NSString).expandingTildeInPath)
            }
        }
        let cwd = FileManager.default.currentDirectoryPath
        if !cwd.isEmpty && cwd != "/" {
            roots.append(URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".models", isDirectory: true).path)
        }
        if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
            let exeDir = URL(fileURLWithPath: argv0).resolvingSymlinksInPath().deletingLastPathComponent()
            var cursor = exeDir
            for _ in 0..<4 {
                cursor = cursor.deletingLastPathComponent()
                if cursor.path != "/" {
                    roots.append(cursor.appendingPathComponent(".models", isDirectory: true).path)
                }
            }
        }
        roots.append("\(home)/.cache/chronos/models")
        roots.append("\(home)/Library/Caches/Chronos/models")

        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }

    private static func resolveLocalBundle(
        _ spec: String,
        stagingDir: String?,
        cacheDir: String?
    ) -> ResolvedLocalBundle? {
        let fm = FileManager.default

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
            let visV9rkCand = dirURL.appendingPathComponent("chronos_coupling_vision.v9rk")
            let realVisV9rk = fm.fileExists(atPath: visV9rkCand.path)
                ? visV9rkCand.resolvingSymlinksInPath().path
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
                visionV9rkPath: realVisV9rk,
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
        for rootPath in defaultCandidateModelRoots(stagingDir: stagingDir, cacheDir: cacheDir) {
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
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

        let localPrimary = Self.resolveLocalBundle(
            config.modelIdOrPath,
            stagingDir: config.stagingDir,
            cacheDir: config.cacheDir
        )
        let openedBrain: ChronosBrain
        if let local = localPrimary {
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

        // Deterministic greedy sampling for reliable factual recall & tool grounding
        try? openedBrain.infer.configureSampling(
            temperature: 0.0,
            topP: 1.0,
            topK: 1,
            repeatPenalty: 1.05,
            seed: 42,
            disableThinking: true
        )

        let loadedTts: ChronosTTSSession?
        do {
            var attachedSensoryBridge = false
            if let vlmModel = config.vlmModelIdOrPath, !vlmModel.isEmpty {
                let vlmSess: ChronosVLMSession
                if let localVlm = Self.resolveLocalBundle(vlmModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    vlmSess = try ChronosVLMSession(modelDir: localVlm.modelDir, v9rkPath: localVlm.visionV9rkPath)
                } else {
                    vlmSess = try ChronosVLMSession.fromPretrained(
                        vlmModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
                try openedBrain.attachVLM(vlmSess, ownsVLM: true)
                attachedSensoryBridge = true
            }

            if let asrModel = config.asrModelIdOrPath, !asrModel.isEmpty {
                let asrSess: ChronosASRSession
                if let localAsr = Self.resolveLocalBundle(asrModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    asrSess = try ChronosASRSession(modelDir: localAsr.modelDir, v9rkPath: localAsr.v9rkPath)
                } else {
                    asrSess = try ChronosASRSession.fromPretrained(
                        asrModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
                try openedBrain.attachASR(asrSess, ownsASR: true)
                attachedSensoryBridge = true
            }

            // Re-anchor primary LLM `.v9rk` (`modality_kind=0`) after sensory bridges (`modality_kind=1..2`)
            // so `modal_bridges[1..2]` stay registered while continuous memory routing & fast kernel remain active.
            if attachedSensoryBridge {
                let primaryV9rk = localPrimary?.v9rkPath
                    ?? Self.resolveLocalBundle(
                        config.modelIdOrPath,
                        stagingDir: config.stagingDir,
                        cacheDir: config.cacheDir
                    )?.v9rkPath
                if let rk = primaryV9rk, !rk.isEmpty {
                    try? openedBrain.learn.loadV9rkBridge(path: rk)
                }
            }

            var ttsCandidate: ChronosTTSSession? = nil
            if let ttsModel = config.ttsModelIdOrPath, !ttsModel.isEmpty {
                if let localTts = Self.resolveLocalBundle(ttsModel, stagingDir: config.stagingDir, cacheDir: config.cacheDir) {
                    ttsCandidate = try ChronosTTSSession(modelDir: localTts.modelDir)
                } else {
                    ttsCandidate = try ChronosTTSSession.fromPretrained(
                        ttsModel,
                        stagingDir: config.stagingDir ?? config.cacheDir,
                        cacheDir: nil
                    )
                }
            }
            loadedTts = ttsCandidate
        } catch {
            openedBrain.close()
            throw error
        }

        self.config = config
        self.brain = openedBrain
        self.tts = loadedTts
        self.hasASR = (openedBrain.asr != nil)
        self.hasVLM = (openedBrain.vlm != nil)
        self.hasTTS = (loadedTts != nil)
        self.agentName = config.agentName
        self.wakeWord = config.wakeWord
        self.speaker = config.speaker
        self.disclosureMode = config.disclosureMode
        self.requireWakeWord = config.requireWakeWord

        refreshCachedTelemetryUnderComputeLock()
    }

    deinit {
        close()
    }

    private func requireOpenUnderComputeLock() throws {
        stateLock.lock()
        let closed = isClosed
        stateLock.unlock()
        if closed {
            throw NSError(
                domain: "ChronosJarvis.Closed",
                code: -9,
                userInfo: [NSLocalizedDescriptionKey: "JarvisAgentEngine is already closed"]
            )
        }
    }

    /// Refreshes cached FFI telemetry snapshot. Must be called while holding `computeLock` (or during `init`).
    private func refreshCachedTelemetryUnderComputeLock(
        savedGen: Int32? = nil,
        savedDigest: String? = nil
    ) {
        let learnInfo = try? brain.learn.info()
        let inferInfo = try? brain.infer.info()
        let tel = try? brain.epistemicTelemetry()
        let dualCalls = brain.dualHiddenCallCount

        stateLock.lock()
        if let g = savedGen {
            syncedGen = g
        } else if let info = learnInfo {
            syncedGen = max(syncedGen, info.currentGenerationId)
        }
        if let d = savedDigest, !d.isEmpty {
            hotSha256 = d
        } else if let info = learnInfo, !info.hotCognitiveDigest.isEmpty {
            hotSha256 = info.hotCognitiveDigest
        }
        if let info = learnInfo {
            cachedActiveHotSlots = info.activeSlotCount
            cachedMaxHotSlots = info.maxHotSlots
            cachedColdRecordCount = info.coldRecordCount
        }
        if let inf = inferInfo {
            cachedBackendName = inf.backendName
            cachedDeviceName = inf.deviceName
        }
        if let t = tel {
            cachedHasV9ek = t.hasV9ekFastKernel
            cachedTier1Calls = t.tier1FastKernelInvocations
            cachedTier2Calls = t.tier2LatentArbiterInvocations
            cachedTier2GenTokens = t.tier2GeneratedTextTokens
            cachedPartialSupersedeEdges = t.partialSpanSupersedeEdges
            cachedHardContradictEdges = t.hardContradictEdges
            cachedUntrustedTier2Triggers = t.externalUntrustedTier2SyncTriggers
            cachedUntrustedOverwriteLeaks = t.externalUntrustedOverwriteLeaks
        }
        cachedDualHiddenCalls = dualCalls
        stateLock.unlock()
    }

    public func close() {
        // Signal atomic cancellation first so any in-flight Metal decode exits promptly before computeLock wait
        stateLock.lock()
        if isClosed {
            stateLock.unlock()
            return
        }
        isClosed = true
        activeEpoch &+= 1
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        stateLock.unlock()

        brain.infer.cancel()
        brain.vlm?.cancel()
        brain.asr?.cancel()
        tts?.cancel()

        computeLock.lock()
        let ttsRef = tts
        tts = nil
        ttsRef?.destroy()
        brain.close()
        computeLock.unlock()
    }

    public func currentEpoch() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeEpoch
    }

    @discardableResult
    public func interruptAudio(requestedEpoch: UInt64? = nil) -> UInt64 {
        stateLock.lock()
        activeEpoch &+= 1
        let ep = activeEpoch
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        stateLock.unlock()
        brain.infer.cancel()
        tts?.cancel()
        return ep
    }

    /// Parses owner vs untrusted source kind from HTTP JSON body (`source_kind` string/int OR `untrusted: true`).
    public static func parseLearnSourceKind(from obj: [String: Any]) -> ChronosLearnSource {
        if let untrustedBool = obj["untrusted"] as? Bool, untrustedBool {
            return .externalUntrusted
        }
        if let untrustedNum = (obj["untrusted"] as? NSNumber)?.intValue, untrustedNum != 0 {
            return .externalUntrusted
        }
        if let kindNum = (obj["source_kind"] as? NSNumber)?.int32Value, !(obj["source_kind"] is Bool) {
            switch kindNum {
            case 2:
                return .externalUntrusted
            case 1:
                return .passiveObserve
            case 3:
                return .pendingTelemetry
            default:
                return .ownerExplicit
            }
        }
        let rawKind = (obj["source_kind"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "owner_explicit"
        switch rawKind {
        case "external_untrusted", "untrusted", "2":
            return .externalUntrusted
        case "passive_observe", "passive", "1":
            return .passiveObserve
        case "pending_telemetry", "pending", "3":
            return .pendingTelemetry
        default:
            return .ownerExplicit
        }
    }

    /// Owner or external memory ingestion (`OWNER_EXPLICIT`, `PASSIVE_OBSERVE`, or `EXTERNAL_UNTRUSTED` zero-trust isolation).
    public func remember(
        _ text: String,
        topic: String = "general",
        source: String = "owner",
        sourceKind: ChronosLearnSource = .ownerExplicit,
        observedAtUtc: String = "NOW",
        spatialScope: ChronosLearnSpatialScope = .domainWide,
        spatialLocus: String? = nil
    ) throws -> JarvisIngestReport {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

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
        let tel = try brain.epistemicTelemetry()
        refreshCachedTelemetryUnderComputeLock(savedGen: saved.generationId, savedDigest: saved.hotSha256)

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

    /// Visual observation capture (Current View) when a `ChronosVLMSession` is attached.
    public func rememberVisual(
        imagePath: String,
        decodeText: Bool = false,
        spatialLocus: String? = nil,
        topic: String = "visual_observation"
    ) throws -> ChronosLearnIngestOutcome {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        let out: ChronosLearnIngestOutcome
        do {
            out = try brain.rememberVisual(
                imagePath: imagePath,
                decodeText: decodeText,
                topic: topic,
                spatialScope: .localFov,
                spatialLocus: spatialLocus
            )
        } catch let nsErr as NSError where nsErr.domain == ChronosVLMSession.errorDomain && nsErr.code > 0 {
            #if canImport(ChronosInferC)
            // ChronosInferKit v0.6.17 checks `rc != 0` instead of `rc < 0` on `v9_vlm_capture_visual_hidden_f32`
            // (which returns positive `t_vis` on success after populating the vision cache). Complete the visual tap directly:
            guard let vlmSession = brain.vlm,
                  let rawPtr = Mirror(reflecting: vlmSession).children.first(where: { $0.label == "session" })?.value as? OpaquePointer else {
                throw nsErr
            }
            var opts = V9VlmOptions()
            v9_vlm_options_init(&opts)
            opts.max_new_tokens = 0
            opts.min_pixels = 65536
            opts.max_pixels = 1048576

            let (e0, hm, tVis, dVis): ([Float], [Float], Int32, Int32) = try imagePath.withCString { pathCStr in
                var img = V9VlmImageInput()
                v9_vlm_image_input_init(&img)
                img.image_path_utf8 = pathCStr

                var probeInfo = V9VlmHiddenTapInfo()
                probeInfo.struct_size = MemoryLayout<V9VlmHiddenTapInfo>.stride
                let probeRc = v9_vlm_capture_visual_hidden_f32(rawPtr, &img, &opts, nil, nil, nil, 0, &probeInfo)
                if probeRc < 0 && probeRc != -28 {
                    throw NSError(domain: ChronosVLMSession.errorDomain, code: Int(probeRc), userInfo: [NSLocalizedDescriptionKey: "v9_vlm_capture_visual_hidden_f32 probe failed (rc=\(probeRc))"])
                }
                let t = max(1, Int(probeInfo.visual_tokens))
                let d = max(1, Int(probeInfo.hidden_size))
                let cap = t * d
                var e0Buf = [Float](repeating: 0, count: cap)
                var hmBuf = [Float](repeating: 0, count: cap)
                var hashBuf = [UInt64](repeating: 0, count: t)
                var outInfo = V9VlmHiddenTapInfo()
                outInfo.struct_size = MemoryLayout<V9VlmHiddenTapInfo>.stride
                let rc = v9_vlm_capture_visual_hidden_f32(rawPtr, &img, &opts, &e0Buf, &hmBuf, &hashBuf, Int32(cap), &outInfo)
                if rc < 0 {
                    throw NSError(domain: ChronosVLMSession.errorDomain, code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "v9_vlm_capture_visual_hidden_f32 failed (rc=\(rc))"])
                }
                let actual = Int(outInfo.visual_tokens) * Int(outInfo.hidden_size)
                if actual < e0Buf.count {
                    e0Buf.removeSubrange(actual..<e0Buf.count)
                    hmBuf.removeSubrange(actual..<hmBuf.count)
                }
                return (e0Buf, hmBuf, outInfo.visual_tokens, outInfo.hidden_size)
            }
            let caption = decodeText
                ? (try vlmSession.describe(imagePath: imagePath, prompt: "Describe this image concisely.", maxNewTokens: 96).text)
                : ""
            out = try brain.learn.ingestExperienceV2(
                ExperienceV2(
                    source: "vlm_sensor",
                    sourceKind: .passiveObserve,
                    observedAtUtc: "NOW",
                    topic: topic,
                    text: caption,
                    observationKind: .stateHead,
                    spatialScope: .localFov,
                    spatialLocus: spatialLocus,
                    sensitivity: 0,
                    validTtlSec: 0,
                    epistemicPrecision: 1.0,
                    modality: "vlm",
                    dHidden: dVis,
                    nTok: tVis,
                    e0Hidden: e0,
                    hmHidden: hm
                )
            )
            #else
            throw nsErr
            #endif
        }
        let saved = try brain.save(stateDir: config.stateDir)
        refreshCachedTelemetryUnderComputeLock(savedGen: saved.generationId, savedDigest: saved.hotSha256)
        return out
    }

    /// Runs offline / quiet-wake consolidation replay (`phaseLevel = 1` SWR or `2` SWS) serialized under `computeLock`.
    public func idleConsolidate(phaseLevel: Int32 = 2) throws {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        let isoNow = ISO8601DateFormatter().string(from: Date())
        _ = try brain.learn.replay(nowUtcIso: isoNow, phaseLevel: phaseLevel)
        let saved = try brain.save(stateDir: config.stateDir)
        refreshCachedTelemetryUnderComputeLock(savedGen: saved.generationId, savedDigest: saved.hotSha256)
    }

    /// Routes `query` against `ChronosLearnSession` using the unmodified user query (preserving exact manifold
    /// retrieval and privacy gating), then invokes `ChronosInferSession` with `config.systemPrompt` enforcing
    /// pure plain-text spoken output (no Markdown, no Emoji).
    private func askBrainWithSystemPromptUnderComputeLock(
        _ query: String,
        maxNewTokens: Int32,
        onToken: ((Int32, Int32, String) -> Bool)?
    ) throws -> (
        text: String,
        capsule: String,
        routedSlotCount: Int32,
        zeroGateActive: Bool,
        splitPrefillUsed: Bool,
        planeDegraded: Bool,
        dualHiddenCallCount: UInt64,
        inferOutput: ChronosInferOutput
    ) {
        let tap = try? brain.infer.captureDualHiddenSequence(
            text: query,
            includeNll: false,
            includeHashes: true,
            retainState: false
        )
        let routed = try brain.learn.routeReadoutV2(
            query: query,
            options: ChronosLearnRouteOptions(
                routeMode: .auto,
                maxSlots: 4,
                neighborHops: 1,
                dHidden: tap?.hiddenSize ?? 0,
                queryNTok: tap?.packedLearnNTok ?? 0,
                queryE0Hidden: tap?.e0,
                queryHmHidden: tap?.hm
            ),
            includeCleanChat: false,
            maxSlotsOut: 4
        )
        let zeroGate = (routed.routedSlotCount == 0)
        let activeCapsule: String? = zeroGate ? nil : routed.capsule

        stateLock.lock()
        let curName = self.agentName
        stateLock.unlock()
        let sysRule = config.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let framedQuestion: String
        if sysRule.isEmpty {
            framedQuestion = query
        } else {
            framedQuestion = "你是\(curName)。系统提示词：\(sysRule)\n用户：\(query)"
        }

        let inferOut = try brain.infer.answer(
            question: framedQuestion,
            routedCapsule: activeCapsule,
            maxNewTokens: maxNewTokens,
            allowMemoReuse: false,
            onToken: onToken
        )
        return (
            text: inferOut.text,
            capsule: activeCapsule ?? "",
            routedSlotCount: routed.routedSlotCount,
            zeroGateActive: zeroGate,
            splitPrefillUsed: false,
            planeDegraded: tap == nil,
            dualHiddenCallCount: brain.dualHiddenCallCount,
            inferOutput: inferOut
        )
    }

    /// Asynchronously ingests a completed non-private conversational turn into On-Device Encrypted Memory
    /// (`PASSIVE_OBSERVE`) AFTER audio/text delivery finishes so continual learning adds 0 ms to TTFA.
    private func schedulePassiveDialogueLearningIfEligible(
        query: String,
        reply: String,
        source: String,
        alreadyLearnedExplicitly: Bool
    ) {
        guard !alreadyLearnedExplicitly else { return }
        let trimmedQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedA = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedQ.count >= 4, !trimmedA.isEmpty else { return }
        stateLock.lock()
        let isPriv = self.privateSession
        let curName = self.agentName
        let closed = self.isClosed
        stateLock.unlock()
        guard !isPriv, !closed else { return }

        let conciseReply = trimmedA.count > 220 ? String(trimmedA.prefix(220)) + "…" : trimmedA
        let episodeText = "对话记录｜用户：\(trimmedQ)｜\(curName)：\(conciseReply)"

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let skipNow = self.isClosed || self.privateSession
            self.stateLock.unlock()
            if skipNow { return }
            _ = try? self.remember(
                episodeText,
                topic: "dialogue",
                source: source,
                sourceKind: .passiveObserve
            )
        }
    }

    /// Full conversational or programmatic turn with optional wake-word gating, memory routing, and privacy protection on unrelated queries.
    public func ask(
        _ rawText: String,
        bypassWake: Bool = true,
        source: String = "local_user",
        learnDeclarativeUpdate: Bool = false,
        topic: String = "dialogue",
        maxNewTokens: Int32? = nil,
        onToken: ((String) -> Bool)? = nil
    ) throws -> JarvisTurnReport {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        let now = Date()
        let needWake: Bool
        let curWakeCfg: String
        let inFollowup: Bool
        stateLock.lock()
        needWake = self.requireWakeWord && !bypassWake
        curWakeCfg = self.wakeWord
        inFollowup = now < self.followupDeadline
        stateLock.unlock()

        let effectiveQuery: String
        if needWake {
            let dec = JarvisWakeParser.parse(
                transcript: rawText,
                wakeWordsConfig: curWakeCfg,
                inFollowupWindow: inFollowup
            )
            if !dec.triggered {
                stateLock.lock()
                lastOverheardTranscript = rawText
                stateLock.unlock()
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
                stateLock.lock()
                followupDeadline = Date().addingTimeInterval(30.0)
                lastTranscript = rawText
                lastReply = greeting
                lastOverheardTranscript = ""
                stateLock.unlock()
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

        stateLock.lock()
        currentStatus = "THINKING"
        activeReplyPartial = ""
        lastOverheardTranscript = ""
        let isPrivate = self.privateSession
        stateLock.unlock()

        var learnedGen: Int32 = 0
        if learnDeclarativeUpdate && !isPrivate {
            let rep = try remember(effectiveQuery, topic: topic, source: source, sourceKind: .ownerExplicit)
            learnedGen = rep.syncedGenerationId
        }

        let tokenLimit = maxNewTokens ?? config.maxNewTokens
        let ans: (
            text: String,
            capsule: String,
            routedSlotCount: Int32,
            zeroGateActive: Bool,
            splitPrefillUsed: Bool,
            planeDegraded: Bool,
            dualHiddenCallCount: UInt64,
            inferOutput: ChronosInferOutput
        )
        do {
            ans = try askBrainWithSystemPromptUnderComputeLock(
                effectiveQuery,
                maxNewTokens: tokenLimit,
                onToken: { [weak self] _, _, piece in
                    if let self = self {
                        self.stateLock.lock()
                        self.activeReplyPartial += piece
                        self.stateLock.unlock()
                    }
                    if let cb = onToken {
                        return cb(piece)
                    }
                    return true
                }
            )
        } catch {
            stateLock.lock()
            if currentStatus == "THINKING" {
                currentStatus = "STANDBY"
            }
            activeReplyPartial = ""
            stateLock.unlock()
            throw error
        }

        let clean = JarvisWakeParser.cleanSpokenReply(ans.text)
        let displayReply = clean.isEmpty ? ans.text.trimmingCharacters(in: .whitespacesAndNewlines) : clean

        let tsFmt = DateFormatter()
        tsFmt.dateFormat = "HH:mm:ss"
        let tsStr = tsFmt.string(from: Date())

        refreshCachedTelemetryUnderComputeLock()

        stateLock.lock()
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        lastTranscript = effectiveQuery
        lastReply = displayReply
        lastRoutedCapsule = ans.capsule
        lastRoutedSlots = ans.routedSlotCount
        lastTtfaMs = ans.inferOutput.prefillMs
        lastTokPerSec = ans.inferOutput.decodeTokensPerSec
        followupDeadline = Date().addingTimeInterval(30.0)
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
        stateLock.unlock()

        let interactiveSources: Set<String> = ["vpio_bargein", "ask_stream", "menubar_text", "hud_console", "hud_duplex", "ptt_audio", "api_ask"]
        if interactiveSources.contains(source) {
            schedulePassiveDialogueLearningIfEligible(
                query: effectiveQuery,
                reply: displayReply,
                source: source,
                alreadyLearnedExplicitly: learnDeclarativeUpdate
            )
        }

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

    /// Sentence-level pipelined LLM -> TTS turn: streams `onTextToken` immediately (<200 ms first token)
    /// and interleaves clause-by-clause `ChronosTTSSession` synthesis on the single-flight Metal thread
    /// as soon as Clause #0 is ready (<0.7s TTFA instead of waiting 3~8s for full LLM completion).
    public func askStreamingSpeech(
        _ rawText: String,
        bypassWake: Bool = false,
        source: String = "vpio_bargein",
        learnDeclarativeUpdate: Bool = false,
        topic: String = "dialogue",
        maxNewTokens: Int32? = nil,
        voice: String? = nil,
        onTextToken: ((String) -> Bool)? = nil,
        onSpeechStart: (() -> Bool)? = nil,
        onAudioChunkInt16: ((Data) -> Bool)? = nil
    ) throws -> JarvisTurnReport {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        let turnStartedAt = CFAbsoluteTimeGetCurrent()
        let turnEpoch = currentEpoch()

        let now = Date()
        let needWake: Bool
        let curWakeCfg: String
        let inFollowup: Bool
        let resolvedVoice: String
        stateLock.lock()
        needWake = self.requireWakeWord && !bypassWake
        curWakeCfg = self.wakeWord
        inFollowup = now < self.followupDeadline
        resolvedVoice = voice ?? self.speaker
        stateLock.unlock()

        let effectiveQuery: String
        if needWake {
            let dec = JarvisWakeParser.parse(
                transcript: rawText,
                wakeWordsConfig: curWakeCfg,
                inFollowupWindow: inFollowup
            )
            if !dec.triggered {
                stateLock.lock()
                lastOverheardTranscript = rawText
                stateLock.unlock()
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
                var firstAudioAt: CFAbsoluteTime? = nil
                _ = onTextToken?(greeting)
                if let ttsSession = self.tts, let audioCb = onAudioChunkInt16 {
                    if onSpeechStart?() != false {
                        stateLock.lock()
                        currentStatus = "SPEAKING"
                        stateLock.unlock()
                        _ = try? synthesizeSingleClauseUnderComputeLock(
                            ttsSession: ttsSession,
                            clause: greeting,
                            voiceId: resolvedVoice,
                            turnEpoch: turnEpoch,
                            firstAudioAt: &firstAudioAt,
                            onChunkInt16: audioCb
                        )
                    }
                }
                let ttfaMs = firstAudioAt.map { ($0 - turnStartedAt) * 1000.0 } ?? 0.5
                stateLock.lock()
                currentStatus = "STANDBY"
                speakerRmsNorm = 0.0
                followupDeadline = Date().addingTimeInterval(30.0)
                lastTranscript = rawText
                lastReply = greeting
                lastOverheardTranscript = ""
                lastTtfaMs = ttfaMs
                stateLock.unlock()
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
                    totalMs: (CFAbsoluteTimeGetCurrent() - turnStartedAt) * 1000.0,
                    wakeGated: false
                )
            }
            effectiveQuery = dec.cleanedTranscript
        } else {
            effectiveQuery = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        stateLock.lock()
        currentStatus = "THINKING"
        activeReplyPartial = ""
        lastTranscript = effectiveQuery
        lastOverheardTranscript = ""
        let isPrivate = self.privateSession
        stateLock.unlock()
        defer {
            stateLock.lock()
            if currentStatus == "THINKING" || currentStatus == "SPEAKING" {
                currentStatus = "STANDBY"
            }
            activeReplyPartial = ""
            speakerRmsNorm = 0.0
            stateLock.unlock()
        }

        var learnedGen: Int32 = 0
        if learnDeclarativeUpdate && !isPrivate {
            let rep = try remember(effectiveQuery, topic: topic, source: source, sourceKind: .ownerExplicit)
            learnedGen = rep.syncedGenerationId
        }

        let effectiveMaxTokens: Int32
        if let explicit = maxNewTokens, explicit > 0 {
            effectiveMaxTokens = min(explicit, config.maxNewTokens)
        } else {
            effectiveMaxTokens = min(Self.defaultVoiceMaxNewTokens, config.maxNewTokens)
        }

        var clauseStreamer = JarvisIncrementalClauseStreamer()
        var speechStarted = false
        var aborted = false
        var firstTokenAt: CFAbsoluteTime? = nil
        var firstAudioAt: CFAbsoluteTime? = nil

        // Producer-Consumer decoupling: LLM keeps decoding at ~50 tok/s into `pendingClauses` while a dedicated
        // TTS worker synthesizes queued sentences concurrently (ChronosInferKit coordinates fine-grained Metal bursts
        // via SharedCmlxStreamMutex while Talker runs on AMX/CPU, eliminating inter-sentence ring-buffer underruns).
        let queueCond = NSCondition()
        var pendingClauses: [String] = []
        var llmProducerDone = false
        var ttsBusyInitialCushion = false
        var emittedPcmBytes: Int = 0
        var stageIndex: Int = 0
        let kInitialCushionBytes = 24000 * 2 * 2 // 2.0s of 24kHz Int16 mono PCM cushion before overlapping 9B LLM + TTS on GPU
        let ttsDoneSem = DispatchSemaphore(value: 0)
        let hasTtsPipeline = (self.tts != nil && onAudioChunkInt16 != nil)

        if let ttsSession = self.tts, let audioCb = onAudioChunkInt16 {
            let ttsCaps = try? ttsSession.capabilities()
            let hardMaxBytes = max(120, (ttsCaps?.maxTextBytes ?? 240) - 8)
            // Keep each TTS call in the 45~70 Chinese-char sweet spot (~135-210 UTF-8 bytes) so Talker KV-cache
            // stays short (<140 codec frames) and runs faster than 1.2x real-time without long-sequence slowdown.
            let maxBatchUtf8Bytes = min(216, hardMaxBytes)
            let maxTtsTokens: Int32 = min(320, max(160, ttsCaps?.maxNewTokens ?? 320))
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                defer {
                    queueCond.lock()
                    ttsBusyInitialCushion = false
                    queueCond.broadcast()
                    queueCond.unlock()
                    ttsDoneSem.signal()
                }
                guard let self = self else { return }
                while true {
                    queueCond.lock()
                    if stageIndex > 0 {
                        // Stage 0 already buffered ~1.4s+ of audio cushion while 9B LLM finished decoding in parallel;
                        // wait briefly for `llmProducerDone` so Stage 1+ runs with ZERO 9B LLM unified-memory contention
                        // and coalesces up to `capabilities().maxTextBytes` per TTS call!
                        while !llmProducerDone && !aborted && self.currentEpoch() == turnEpoch {
                            queueCond.wait(until: Date().addingTimeInterval(0.05))
                        }
                    } else {
                        while pendingClauses.isEmpty && !llmProducerDone && !aborted && self.currentEpoch() == turnEpoch {
                            ttsBusyInitialCushion = false
                            queueCond.broadcast()
                            queueCond.wait(until: Date().addingTimeInterval(0.05))
                        }
                    }
                    if aborted || self.currentEpoch() != turnEpoch {
                        aborted = true
                        ttsBusyInitialCushion = false
                        pendingClauses.removeAll()
                        queueCond.broadcast()
                        queueCond.unlock()
                        self.brain.infer.cancel()
                        return
                    }
                    if pendingClauses.isEmpty && llmProducerDone {
                        ttsBusyInitialCushion = false
                        queueCond.broadcast()
                        queueCond.unlock()
                        return
                    }
                    let stageByteBudget = (stageIndex == 0) ? min(135, maxBatchUtf8Bytes) : maxBatchUtf8Bytes
                    var batch = pendingClauses.removeFirst()
                    if batch.utf8.count > maxBatchUtf8Bytes {
                        let safeChars = max(24, (maxBatchUtf8Bytes / 3) - 4)
                        let subClauses = JarvisWakeParser.splitIntoSpokenClauses(batch, maxClauseChars: safeChars)
                        if let firstSub = subClauses.first {
                            batch = firstSub
                            if subClauses.count > 1 {
                                pendingClauses.insert(contentsOf: subClauses.dropFirst(), at: 0)
                            }
                        }
                    } else {
                        while let nxt = pendingClauses.first {
                            let needPause = !(batch.hasSuffix("。") || batch.hasSuffix("！") || batch.hasSuffix("？")
                                || batch.hasSuffix("；") || batch.hasSuffix("，") || batch.hasSuffix(".")
                                || batch.hasSuffix("!") || batch.hasSuffix("?") || batch.hasSuffix(";") || batch.hasSuffix(","))
                            let candidate = batch + (needPause ? "。" : "") + nxt
                            if candidate.utf8.count <= stageByteBudget {
                                batch = candidate
                                pendingClauses.removeFirst()
                            } else {
                                break
                            }
                        }
                    }
                    if stageIndex == 0 && emittedPcmBytes < kInitialCushionBytes {
                        ttsBusyInitialCushion = true
                    } else {
                        ttsBusyInitialCushion = false
                    }
                    stageIndex += 1
                    queueCond.unlock()

                    if !speechStarted {
                        speechStarted = true
                        if let startCb = onSpeechStart, !startCb() {
                            queueCond.lock()
                            aborted = true
                            ttsBusyInitialCushion = false
                            pendingClauses.removeAll()
                            queueCond.broadcast()
                            queueCond.unlock()
                            self.brain.infer.cancel()
                            return
                        }
                    }
                    self.stateLock.lock()
                    self.currentStatus = "SPEAKING"
                    self.stateLock.unlock()
                    do {
                        let ok = try self.synthesizeSingleClauseUnderComputeLock(
                            ttsSession: ttsSession,
                            clause: batch,
                            voiceId: resolvedVoice,
                            maxNewTokens: maxTtsTokens,
                            turnEpoch: turnEpoch,
                            firstAudioAt: &firstAudioAt,
                            onChunkInt16: { pcmChunk in
                                queueCond.lock()
                                emittedPcmBytes += pcmChunk.count
                                if emittedPcmBytes >= kInitialCushionBytes && ttsBusyInitialCushion {
                                    ttsBusyInitialCushion = false
                                    queueCond.broadcast()
                                }
                                queueCond.unlock()
                                return audioCb(pcmChunk)
                            }
                        )
                        queueCond.lock()
                        if ttsBusyInitialCushion {
                            ttsBusyInitialCushion = false
                            queueCond.broadcast()
                        }
                        queueCond.unlock()
                        if !ok {
                            queueCond.lock()
                            aborted = true
                            pendingClauses.removeAll()
                            queueCond.broadcast()
                            queueCond.unlock()
                            self.brain.infer.cancel()
                            return
                        }
                    } catch {
                        queueCond.lock()
                        ttsBusyInitialCushion = false
                        queueCond.broadcast()
                        queueCond.unlock()
                        fputs("[ChronosJarvisDaemon] clause TTS error: \(error.localizedDescription)\n", stderr)
                    }
                }
            }
        }

        func enqueueClausesForTTS(_ clauses: [String]) -> Bool {
            guard hasTtsPipeline, !clauses.isEmpty else { return !aborted }
            queueCond.lock()
            if aborted || self.currentEpoch() != turnEpoch {
                aborted = true
                queueCond.unlock()
                return false
            }
            pendingClauses.append(contentsOf: clauses)
            if stageIndex == 0 && emittedPcmBytes < kInitialCushionBytes {
                ttsBusyInitialCushion = true
            }
            queueCond.broadcast()
            // Yield GPU exclusively to ChronosTTSSession until the initial 2.0s PCM cushion is buffered (or Clause #0 finishes),
            // preventing 9B LLM + 0.6B TTS GPU contention from starving Chunk #1 right after speaker playback begins!
            while ttsBusyInitialCushion && !aborted && self.currentEpoch() == turnEpoch {
                queueCond.wait(until: Date().addingTimeInterval(0.05))
            }
            let keepGoing = !aborted && (self.currentEpoch() == turnEpoch)
            queueCond.unlock()
            return keepGoing
        }

        let ans: (
            text: String,
            capsule: String,
            routedSlotCount: Int32,
            zeroGateActive: Bool,
            splitPrefillUsed: Bool,
            planeDegraded: Bool,
            dualHiddenCallCount: UInt64,
            inferOutput: ChronosInferOutput
        )
        do {
            ans = try askBrainWithSystemPromptUnderComputeLock(
                effectiveQuery,
                maxNewTokens: effectiveMaxTokens,
                onToken: { [weak self] _, _, piece in
                    guard let self = self else { return false }
                    if self.currentEpoch() != turnEpoch {
                        queueCond.lock()
                        aborted = true
                        pendingClauses.removeAll()
                        queueCond.broadcast()
                        queueCond.unlock()
                        return false
                    }
                    queueCond.lock()
                    let alreadyAborted = aborted
                    queueCond.unlock()
                    if alreadyAborted { return false }

                    if firstTokenAt == nil && !piece.isEmpty {
                        firstTokenAt = CFAbsoluteTimeGetCurrent()
                    }
                    self.stateLock.lock()
                    self.activeReplyPartial += piece
                    self.stateLock.unlock()

                    if let textCb = onTextToken, !textCb(piece) {
                        queueCond.lock()
                        aborted = true
                        pendingClauses.removeAll()
                        queueCond.broadcast()
                        queueCond.unlock()
                        self.tts?.cancel()
                        return false
                    }
                    let readyClauses = clauseStreamer.append(piece)
                    if !readyClauses.isEmpty {
                        return enqueueClausesForTTS(readyClauses)
                    }
                    return true
                }
            )
        } catch {
            queueCond.lock()
            aborted = true
            llmProducerDone = true
            pendingClauses.removeAll()
            queueCond.broadcast()
            queueCond.unlock()
            if hasTtsPipeline { ttsDoneSem.wait() }
            throw error
        }

        if !aborted && self.currentEpoch() == turnEpoch {
            let tailClauses = clauseStreamer.finish()
            if !tailClauses.isEmpty {
                _ = enqueueClausesForTTS(tailClauses)
            }
        }
        queueCond.lock()
        llmProducerDone = true
        queueCond.broadcast()
        queueCond.unlock()

        if hasTtsPipeline {
            ttsDoneSem.wait()
        }

        let clean = JarvisWakeParser.cleanSpokenReply(ans.text)
        let displayReply = clean.isEmpty ? ans.text.trimmingCharacters(in: .whitespacesAndNewlines) : clean

        let tsFmt = DateFormatter()
        tsFmt.dateFormat = "HH:mm:ss"
        let tsStr = tsFmt.string(from: Date())

        let measuredTtfaMs: Double
        if let fa = firstAudioAt {
            measuredTtfaMs = (fa - turnStartedAt) * 1000.0
        } else if let ft = firstTokenAt {
            measuredTtfaMs = (ft - turnStartedAt) * 1000.0
        } else {
            measuredTtfaMs = ans.inferOutput.prefillMs
        }

        refreshCachedTelemetryUnderComputeLock()

        stateLock.lock()
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        lastTranscript = effectiveQuery
        lastReply = displayReply
        lastRoutedCapsule = ans.capsule
        lastRoutedSlots = ans.routedSlotCount
        lastTtfaMs = measuredTtfaMs
        lastTokPerSec = ans.inferOutput.decodeTokensPerSec
        followupDeadline = Date().addingTimeInterval(30.0)
        let item = JarvisHistoryItem(
            tsLocal: tsStr,
            source: source,
            syncedGen: syncedGen,
            learnedGen: learnedGen,
            ttfaMs: (measuredTtfaMs * 10.0).rounded() / 10.0,
            transcript: effectiveQuery,
            reply: displayReply,
            action: ""
        )
        history.insert(item, at: 0)
        if history.count > 24 {
            history.removeLast(history.count - 24)
        }
        stateLock.unlock()

        if !aborted && self.currentEpoch() == turnEpoch {
            schedulePassiveDialogueLearningIfEligible(
                query: effectiveQuery,
                reply: displayReply,
                source: source,
                alreadyLearnedExplicitly: learnDeclarativeUpdate
            )
        }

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
            totalMs: (CFAbsoluteTimeGetCurrent() - turnStartedAt) * 1000.0,
            wakeGated: false
        )
    }

    private func synthesizeSingleClauseUnderComputeLock(
        ttsSession: ChronosTTSSession,
        clause: String,
        voiceId: String,
        maxNewTokens: Int32 = 384,
        turnEpoch: UInt64,
        firstAudioAt: inout CFAbsoluteTime?,
        onChunkInt16: @escaping (Data) -> Bool
    ) throws -> Bool {
        var streamedAny = false
        var keepStreaming = true
        var localFirstAudioAt = firstAudioAt
        let out = try ttsSession.synthesize(
            text: clause,
            voiceId: voiceId,
            maxNewTokens: maxNewTokens,
            guardedDefaults: true,
            doSample: true,
            temperature: 0.6,
            topP: 0.9,
            pcmCapacitySamples: 24000 * 90,
            onAudioChunk: { [weak self] _, f32Chunk, _ in
                guard let self = self else { return false }
                if self.currentEpoch() != turnEpoch {
                    keepStreaming = false
                    return false
                }
                guard !f32Chunk.isEmpty else { return true }
                let pcmData = Self.float32ToInt16LEData(f32Chunk)
                var sumSq: Double = 0.0
                for v in f32Chunk { sumSq += Double(v * v) }
                let rms = sqrt(sumSq / Double(f32Chunk.count))
                self.stateLock.lock()
                self.speakerRmsNorm = min(1.0, rms)
                self.stateLock.unlock()

                if localFirstAudioAt == nil {
                    localFirstAudioAt = CFAbsoluteTimeGetCurrent()
                }
                streamedAny = true
                let ok = onChunkInt16(pcmData)
                if !ok {
                    keepStreaming = false
                }
                return ok
            }
        )
        firstAudioAt = localFirstAudioAt
        if !streamedAny && keepStreaming && currentEpoch() == turnEpoch && !out.pcmSamples.isEmpty {
            let pcmData = Self.float32ToInt16LEData(out.pcmSamples)
            if firstAudioAt == nil {
                firstAudioAt = CFAbsoluteTimeGetCurrent()
            }
            keepStreaming = onChunkInt16(pcmData)
        }
        return keepStreaming && (currentEpoch() == turnEpoch)
    }

    /// Transcribes 16 kHz mono Float32 PCM via `ChronosASRSession` if attached (serialized under `computeLock`).
    public func transcribePCM16k(_ samples: [Float], language: String? = nil) throws -> ChronosASROutput {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        guard let asrSession = brain.asr else {
            throw NSError(
                domain: "ChronosJarvis.ASRUnavailable",
                code: -95,
                userInfo: [NSLocalizedDescriptionKey: "ASR model not loaded. Pass --asr-model AtomGradient/Qwen3-Chronos-ASR-0.6B to enable voice transcription."]
            )
        }
        let out = try asrSession.transcribe(pcmSamples: samples, sampleRateHz: 16000, language: language)
        stateLock.lock()
        lastAsrMs = out.elapsedMs
        stateLock.unlock()
        return out
    }

    /// Synthesizes 24 kHz mono Int16 PCM via `ChronosTTSSession` if attached (serialized under `computeLock`).
    public func synthesizePCM24kInt16(
        text: String,
        voice: String? = nil,
        onChunkInt16: ((Data) -> Bool)? = nil
    ) throws -> Data {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        guard let ttsSession = self.tts else {
            throw NSError(
                domain: "ChronosJarvis.TTSUnavailable",
                code: -95,
                userInfo: [NSLocalizedDescriptionKey: "TTS model not loaded. Pass --tts-model AtomGradient/Qwen3-Chronos-TTS-0.6B to enable voice synthesis."]
            )
        }
        stateLock.lock()
        let voiceId = voice ?? self.speaker
        currentStatus = "SPEAKING"
        stateLock.unlock()
        defer {
            stateLock.lock()
            if currentStatus == "SPEAKING" {
                currentStatus = "STANDBY"
            }
            speakerRmsNorm = 0.0
            stateLock.unlock()
        }

        let clauses = JarvisWakeParser.splitIntoSpokenClauses(text)
        guard !clauses.isEmpty else {
            return Data()
        }

        var fullPCM = Data()
        var abortedByCaller = false

        for clause in clauses {
            if abortedByCaller { break }
            var streamedClauseBytes = Data()
            let out = try ttsSession.synthesize(
                text: clause,
                voiceId: voiceId,
                maxNewTokens: 384,
                guardedDefaults: true,
                doSample: true,
                temperature: 0.6,
                topP: 0.9,
                pcmCapacitySamples: 24000 * 45,
                onAudioChunk: { [weak self] _, f32Chunk, _ in
                    let pcmData = Self.float32ToInt16LEData(f32Chunk)
                    if let self = self, !f32Chunk.isEmpty {
                        var sumSq: Double = 0.0
                        for v in f32Chunk { sumSq += Double(v * v) }
                        let rms = sqrt(sumSq / Double(f32Chunk.count))
                        self.stateLock.lock()
                        self.speakerRmsNorm = min(1.0, rms)
                        self.stateLock.unlock()
                    }
                    streamedClauseBytes.append(pcmData)
                    if let cb = onChunkInt16 {
                        let keepGoing = cb(pcmData)
                        if !keepGoing {
                            abortedByCaller = true
                        }
                        return keepGoing
                    }
                    return true
                }
            )
            if !streamedClauseBytes.isEmpty {
                fullPCM.append(streamedClauseBytes)
            } else {
                fullPCM.append(Self.float32ToInt16LEData(out.pcmSamples))
            }
        }
        return fullPCM
    }

    public static func float32ToInt16LEData(_ samples: [Float]) -> Data {
        var i16 = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let v = samples[i].isFinite ? samples[i] : 0.0
            let clamped = max(-1.0, min(1.0, v))
            i16[i] = Int16((clamped * 32767.0).rounded())
        }
        return i16.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Safely decodes raw little-endian IEEE-754 Float32 bytes into `[-1, 1]` samples without alignment assumptions.
    public static func decodeRawFloat32LE(_ rawData: Data) -> [Float] {
        guard rawData.count >= 4, rawData.count % 4 == 0 else { return [] }
        let sampleCount = rawData.count / 4
        var out = [Float](repeating: 0.0, count: sampleCount)
        rawData.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<sampleCount {
                let off = i * 4
                let bits = UInt32(bytes[off])
                    | (UInt32(bytes[off + 1]) << 8)
                    | (UInt32(bytes[off + 2]) << 16)
                    | (UInt32(bytes[off + 3]) << 24)
                let f = Float(bitPattern: bits)
                out[i] = f.isFinite ? max(-1.0, min(1.0, f)) : 0.0
            }
        }
        return out
    }

    /// Chunk-aware RIFF/WAVE decoder supporting PCM 16/24/32-bit, IEEE Float32 (`formatTag == 3`),
    /// `WAVE_FORMAT_EXTENSIBLE` (`0xFFFE`), `JUNK`/`FLLR`/`LIST` chunks, stereo-to-mono downmix,
    /// and linear resampling to `16000 Hz`. Strictly rejects non-RIFF/WAVE payloads with `[]`.
    public static func decodeWavToMono16kFloat32(_ wavData: Data) -> [Float] {
        guard wavData.count >= 44 else { return [] }
        return wavData.withUnsafeBytes { rawBuf -> [Float] in
            guard let bytes = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let totalLen = wavData.count

            func u16LE(_ off: Int) -> UInt16 {
                UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8)
            }
            func u32LE(_ off: Int) -> UInt32 {
                UInt32(bytes[off])
                    | (UInt32(bytes[off + 1]) << 8)
                    | (UInt32(bytes[off + 2]) << 16)
                    | (UInt32(bytes[off + 3]) << 24)
            }
            func fourCC(_ off: Int) -> (UInt8, UInt8, UInt8, UInt8) {
                (bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3])
            }

            // Validate "RIFF" (0x52,0x49,0x46,0x46) and "WAVE" (0x57,0x41,0x56,0x45)
            guard fourCC(0) == (0x52, 0x49, 0x46, 0x46),
                  fourCC(8) == (0x57, 0x41, 0x56, 0x45) else {
                return []
            }

            var audioFormat: UInt16 = 0
            var numChannels: Int = 0
            var sampleRate: Int = 0
            var bitsPerSample: Int = 0
            var sawFmt = false
            var dataOffset: Int = 0
            var dataLength: Int = 0
            var sawData = false

            var cursor = 12
            while cursor + 8 <= totalLen {
                let tag = fourCC(cursor)
                let chunkSize = Int(u32LE(cursor + 4))
                let payloadStart = cursor + 8
                guard chunkSize >= 0, payloadStart <= totalLen else { break }
                let clampedEnd = min(totalLen, payloadStart + chunkSize)

                if tag == (0x66, 0x6D, 0x74, 0x20) { // "fmt "
                    guard clampedEnd - payloadStart >= 16 else { return [] }
                    var fmtCode = u16LE(payloadStart)
                    let ch = Int(u16LE(payloadStart + 2))
                    let sr = Int(u32LE(payloadStart + 4))
                    let bps = Int(u16LE(payloadStart + 14))
                    if fmtCode == 0xFFFE, clampedEnd - payloadStart >= 40 {
                        // WAVE_FORMAT_EXTENSIBLE SubFormat GUID starts at +24 (first 2 bytes = subformat tag)
                        fmtCode = u16LE(payloadStart + 24)
                    }
                    audioFormat = fmtCode
                    numChannels = ch
                    sampleRate = sr
                    bitsPerSample = bps
                    sawFmt = true
                } else if tag == (0x64, 0x61, 0x74, 0x61) { // "data"
                    dataOffset = payloadStart
                    dataLength = clampedEnd - payloadStart
                    sawData = true
                    break
                }

                let paddedSize = chunkSize + (chunkSize & 1)
                if paddedSize < 0 || payloadStart > totalLen - paddedSize {
                    break
                }
                cursor = payloadStart + paddedSize
            }

            guard sawFmt, sawData,
                  (audioFormat == 1 || audioFormat == 3),
                  (1...8).contains(numChannels),
                  (4000...192000).contains(sampleRate),
                  dataLength > 0 else {
                return []
            }

            let bytesPerSample = bitsPerSample / 8
            guard (audioFormat == 1 && (bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32))
                    || (audioFormat == 3 && bitsPerSample == 32),
                  bytesPerSample > 0 else {
                return []
            }

            let frameStride = bytesPerSample * numChannels
            let frameCount = dataLength / frameStride
            guard frameCount > 0 else { return [] }

            var mono = [Float](repeating: 0.0, count: frameCount)
            let invCh = 1.0 / Float(numChannels)
            for f in 0..<frameCount {
                var acc: Float = 0.0
                let fBase = dataOffset + f * frameStride
                for c in 0..<numChannels {
                    let sOff = fBase + c * bytesPerSample
                    let sample: Float
                    if audioFormat == 1 && bitsPerSample == 16 {
                        let s16 = Int16(bitPattern: u16LE(sOff))
                        sample = Float(s16) / 32768.0
                    } else if audioFormat == 1 && bitsPerSample == 24 {
                        let b0 = Int32(bytes[sOff])
                        let b1 = Int32(bytes[sOff + 1]) << 8
                        let b2 = Int32(Int8(bitPattern: bytes[sOff + 2])) << 16
                        sample = Float(b0 | b1 | b2) / 8388608.0
                    } else if audioFormat == 1 && bitsPerSample == 32 {
                        let s32 = Int32(bitPattern: u32LE(sOff))
                        sample = Float(Double(s32) / 2147483648.0)
                    } else {
                        let flt = Float(bitPattern: u32LE(sOff))
                        sample = flt.isFinite ? flt : 0.0
                    }
                    acc += sample
                }
                mono[f] = max(-1.0, min(1.0, acc * invCh))
            }

            if sampleRate == 16000 {
                return mono
            }
            let outCount = Int((Double(frameCount) * 16000.0 / Double(sampleRate)).rounded())
            guard outCount > 0 else { return [] }
            if frameCount == 1 {
                return [Float](repeating: mono[0], count: outCount)
            }
            var resampled = [Float](repeating: 0.0, count: outCount)
            let ratio = Double(sampleRate) / 16000.0
            let maxIdx = frameCount - 1
            for i in 0..<outCount {
                let srcPos = Double(i) * ratio
                let idx0 = min(maxIdx, Int(srcPos))
                let idx1 = min(maxIdx, idx0 + 1)
                let frac = Float(srcPos - Double(idx0))
                resampled[i] = mono[idx0] + (mono[idx1] - mono[idx0]) * frac
            }
            return resampled
        }
    }

    /// Backwards-compatible alias forwarding to `decodeWavToMono16kFloat32`.
    public static func decodeWavInt16ToFloat32(_ wavData: Data) -> [Float] {
        decodeWavToMono16kFloat32(wavData)
    }

    public func healthJSONObject() -> [String: Any] {
        stateLock.lock()
        let lc = currentLifecycle
        let st = currentStatus
        let gen = syncedGen
        stateLock.unlock()
        return [
            "ok": true,
            "sdk": "ChronosKit",
            "version": "0.6.17",
            "lifecycle": lc,
            "status": st,
            "synced_gen": gen,
        ]
    }

    public func levelsJSONObject() -> [String: Any] {
        stateLock.lock()
        let mr = micRmsNorm
        let sr = speakerRmsNorm
        stateLock.unlock()
        return [
            "mic_rms": mr,
            "speaker_rms": sr,
        ]
    }

    public func statusJSONObject() -> [String: Any] {
        stateLock.lock()
        defer { stateLock.unlock() }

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

        let modelShortName = config.modelIdOrPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .last.map(String.init) ?? config.modelIdOrPath
        let accelLabel = cachedBackendName.lowercased().contains("metal") ? "本机芯片加速" : "本机运行"
        let summaryLines = [
            "本地模型：\(modelShortName)（\(accelLabel) · \(cachedDeviceName)）",
            "记忆：近期记忆 \(cachedActiveHotSlots) 条 · 历史记录 \(cachedColdRecordCount) 条 · 已更新 \(syncedGen) 次",
            "记忆核对：快速核对 \(cachedTier1Calls) 次 · 深度核对 \(cachedTier2Calls) 次 · 外部不可信信息篡改个人记忆 \(cachedUntrustedOverwriteLeaks) 次",
            "隐私：对话与记忆全部加密保存在本机，不上传云端",
        ]
        _ = (cachedMaxHotSlots, cachedHasV9ek, cachedTier2GenTokens)

        return [
            "ok": true,
            "sdk_version": "0.6.17",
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
            "active_hot_slots": cachedActiveHotSlots,
            "cold_total": cachedColdRecordCount,
            "hot_sha256": hotSha256,
            "backend": cachedBackendName,
            "execution_mode": "ChronosKit-v0.6.17",
            "node": cachedDeviceName,
            "asr_ready": hasASR,
            "tts_ready": hasTTS,
            "vlm_ready": hasVLM,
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
                "has_v9ek_fast_kernel": cachedHasV9ek,
                "tier1_fast_kernel_invocations": cachedTier1Calls,
                "tier2_latent_arbiter_invocations": cachedTier2Calls,
                "tier2_generated_text_tokens": cachedTier2GenTokens,
                "partial_span_supersede_edges": cachedPartialSupersedeEdges,
                "hard_contradict_edges": cachedHardContradictEdges,
                "external_untrusted_tier2_sync_triggers": cachedUntrustedTier2Triggers,
                "external_untrusted_overwrite_leaks": cachedUntrustedOverwriteLeaks,
                "dual_hidden_call_count": cachedDualHiddenCalls,
            ],
            "history": histObjs,
        ]
    }

    public func applyConfigPatch(_ obj: [String: Any]) {
        stateLock.lock()
        defer { stateLock.unlock() }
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
        stateLock.lock()
        defer { stateLock.unlock() }
        if let mr = (obj["mic_rms"] as? NSNumber)?.doubleValue, mr.isFinite {
            micRmsNorm = min(1.0, max(0.0, mr / 32768.0))
        }
        if let sr = (obj["speaker_rms"] as? NSNumber)?.doubleValue, sr.isFinite {
            speakerRmsNorm = min(1.0, max(0.0, sr / 32768.0))
        }
        if let bg = (obj["bg_rms"] as? NSNumber)?.doubleValue, bg.isFinite, bg >= 0.0 {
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
