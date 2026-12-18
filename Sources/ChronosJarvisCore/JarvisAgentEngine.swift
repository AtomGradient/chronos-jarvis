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
        "不允许输出任何 Markdown 格式（禁止使用星号、井号、反引号、代码块、破折号列表或数字编号列表）和任何 Emoji 表情符号，只使用自然流畅的纯文本口语回答。"
        + "当用户确认你上一轮的提议（如“需要”“好的”“继续”“换一个”）或在一句话中表达多个意图时，必须在当轮直接给出完整实质内容并逐一完成用户的全部意图，绝不能只说“好的，那我再换一个试试”之类的过渡空话就停下。"

    public var agentName: String
    public var wakeWord: String
    public var systemPrompt: String
    public var observationWindowSec: Double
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
        observationWindowSec: Double = 30.0,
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
        self.observationWindowSec = max(5.0, observationWindowSec)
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

public struct JarvisDialogueTurn: Sendable, Equatable {
    public let user: String
    public let assistant: String
    public let wasInterrupted: Bool

    public init(user: String, assistant: String, wasInterrupted: Bool = false) {
        self.user = user
        self.assistant = assistant
        self.wasInterrupted = wasInterrupted
    }
}

public struct JarvisObservationStep: Sendable, Equatable {
    public let assistantRaw: String
    public let observationText: String

    public init(assistantRaw: String, observationText: String) {
        self.assistantRaw = assistantRaw
        self.observationText = observationText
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
    public let executedAction: String
    public let observationSteps: Int

    public init(
        query: String,
        rawAnswer: String,
        cleanAnswer: String,
        capsule: String,
        routedSlotCount: Int32,
        zeroGateActive: Bool,
        splitPrefillUsed: Bool,
        planeDegraded: Bool,
        dualHiddenCallCount: UInt64,
        decodeTokensPerSec: Double,
        totalMs: Double,
        wakeGated: Bool,
        executedAction: String = "",
        observationSteps: Int = 0
    ) {
        self.query = query
        self.rawAnswer = rawAnswer
        self.cleanAnswer = cleanAnswer
        self.capsule = capsule
        self.routedSlotCount = routedSlotCount
        self.zeroGateActive = zeroGateActive
        self.splitPrefillUsed = splitPrefillUsed
        self.planeDegraded = planeDegraded
        self.dualHiddenCallCount = dualHiddenCallCount
        self.decodeTokensPerSec = decodeTokensPerSec
        self.totalMs = totalMs
        self.wakeGated = wakeGated
        self.executedAction = executedAction
        self.observationSteps = observationSteps
    }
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
    /// Natural spoken reply budget for low-latency multi-intent conversational voice turns.
    public static let defaultVoiceMaxNewTokens: Int32 = 220
    public static let maxObservationSteps: Int = 3
    public static let maxSessionTurns: Int = 10
    public static let maxSessionWindowUtf8Bytes: Int = 3200
    public let config: JarvisEngineConfig
    public let brain: ChronosBrain
    public private(set) var tts: ChronosTTSSession?

    /// Serializes all stateful Metal / `ChronosBrain` / ASR / VLM / TTS operations single-flight.
    private let computeLock = NSRecursiveLock()
    /// Protects lightweight UI/HTTP telemetry state for non-blocking status polling & instant barge-in.
    private let stateLock = NSRecursiveLock()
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
    public var lastAction: String = ""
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
    private var sessionTurns: [JarvisDialogueTurn] = []
    private var externalSpeakerPlaying: Bool = false
    private var pendingObservationAfterPlayback: Bool = false
    private var playbackFallbackDeadline: Date = .distantPast
    private var customActionTools: [String: (description: String, handler: @Sendable ([String: Any]) -> String)] = [:]
    private var lastInteractionAt: Date = Date()
    private var pendingQuietReplay: Bool = false
    private var pendingDeepConsolidation: Bool = false
    private var idleReplayRuns: Int = 0
    private var lastReplayPhase: Int32 = 0
    private var reinterpretedColdTotal: Int32 = 0
    private var consolidatedSlotsTotal: Int32 = 0
    private var selfInteroceptionUpdates: Int32 = 0
    private var idleMaintenanceTimer: DispatchSourceTimer? = nil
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
        let timer = idleMaintenanceTimer
        idleMaintenanceTimer = nil
        activeEpoch &+= 1
        currentStatus = "STANDBY"
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        stateLock.unlock()
        timer?.cancel()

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
        pendingObservationAfterPlayback = false
        externalSpeakerPlaying = false
        playbackFallbackDeadline = .distantPast
        if !micMuted {
            currentStatus = "OBSERVING"
            followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
        } else {
            currentStatus = "STANDBY"
        }
        activeReplyPartial = ""
        speakerRmsNorm = 0.0
        stateLock.unlock()
        brain.infer.cancel()
        tts?.cancel()
        return ep
    }

    /// Registers an additional host/app local action tool for `<action>` -> `<observation>` multi-intent execution.
    public func registerActionTool(
        name: String,
        description: String,
        handler: @escaping @Sendable ([String: Any]) -> String
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        stateLock.lock()
        customActionTools[cleanName] = (description: description, handler: handler)
        stateLock.unlock()
    }

    /// Returns a snapshot of the active in-memory multi-turn conversational context window.
    public func snapshotSessionTurns() -> [JarvisDialogueTurn] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sessionTurns
    }

    /// Clears the ephemeral multi-turn dialogue window (and optionally the UI `history` list) without touching persistent On-Device Encrypted Memory.
    public func clearSessionDialogue(clearUIHistory: Bool = false) {
        stateLock.lock()
        sessionTurns.removeAll()
        if clearUIHistory {
            history.removeAll()
            lastTranscript = ""
            lastReply = ""
            lastAction = ""
            lastOverheardTranscript = ""
        }
        pendingObservationAfterPlayback = false
        externalSpeakerPlaying = false
        if currentStatus == "OBSERVING" {
            currentStatus = "STANDBY"
            followupDeadline = .distantPast
        }
        stateLock.unlock()
    }

    private func refreshObservationExpiryLocked(now: Date = Date()) {
        if pendingObservationAfterPlayback && now >= playbackFallbackDeadline {
            pendingObservationAfterPlayback = false
            externalSpeakerPlaying = false
            speakerRmsNorm = 0.0
            if !micMuted {
                currentStatus = "OBSERVING"
                followupDeadline = now.addingTimeInterval(config.observationWindowSec)
            } else {
                currentStatus = "STANDBY"
            }
        }
        if currentStatus == "OBSERVING" {
            if micMuted || now >= followupDeadline {
                currentStatus = "STANDBY"
            }
        }
    }

    private func pushSessionTurnLocked(user: String, assistant: String, wasInterrupted: Bool) {
        guard !privateSession else { return }
        let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = assistant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty, !a.isEmpty else { return }
        let storedAssistant = (wasInterrupted && !a.contains("播报途中被用户打断"))
            ? "\(a)（播报途中被用户打断）"
            : a
        sessionTurns.append(JarvisDialogueTurn(user: u, assistant: storedAssistant, wasInterrupted: wasInterrupted))
        if sessionTurns.count > Self.maxSessionTurns {
            sessionTurns.removeFirst(sessionTurns.count - Self.maxSessionTurns)
        }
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
        if sourceKind != .externalUntrusted {
            stateLock.lock()
            pendingQuietReplay = true
            pendingDeepConsolidation = true
            lastInteractionAt = Date()
            stateLock.unlock()
        }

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
        stateLock.lock()
        pendingQuietReplay = true
        pendingDeepConsolidation = true
        lastInteractionAt = Date()
        stateLock.unlock()
        return out
    }

    private static func currentNormalizedThermalLoad() -> Float {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return 0.15
        case .fair: return 0.40
        case .serious: return 0.72
        case .critical: return 0.95
        @unknown default: return 0.25
        }
    }

    /// Synchronizes the endogenous self-referential meta-slot (`S_self` in `H`, zero observer back-action)
    /// via `ChronosLearnSession.syncInteroception` so Jarvis can natively introspect its own memory & host state.
    @discardableResult
    public func syncSelfInteroception() throws -> Int32 {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()
        return try syncSelfInteroceptionUnderComputeLock()
    }

    @discardableResult
    private func syncSelfInteroceptionUnderComputeLock() throws -> Int32 {
        let info = try? brain.learn.info()
        let maxSlots = max(Int32(1), info?.maxHotSlots ?? 32)
        let activeSlots = max(Int32(0), info?.activeSlotCount ?? 0)
        let memPressure = min(1.0, max(0.0, Float(activeSlots) / Float(maxSlots)))
        let isoNow = ISO8601DateFormatter().string(from: Date())
        let updated = try brain.learn.syncInteroception(
            nowUtcIso: isoNow,
            thermalLoad: Self.currentNormalizedThermalLoad(),
            memoryPressure: memPressure,
            batteryLevel: 1.0
        )
        if updated > 0 {
            stateLock.lock()
            selfInteroceptionUpdates &+= updated
            stateLock.unlock()
        }
        return updated
    }

    /// Structured introspection of active and paged historical memory slots via `ChronosBrain.introspect`.
    public func introspectMemory(
        sourceFilter: String? = nil,
        includeCold: Bool = true,
        limit: Int32 = 32,
        offset: Int32 = 0
    ) throws -> String {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()
        return try brain.introspect(
            sourceFilter: sourceFilter,
            includeCold: includeCold,
            limit: limit,
            offset: offset
        )
    }

    /// Runs offline / quiet-wake consolidation replay (`phaseLevel = 1` Quiet-Wake SWR or `2` Deep-Idle SWS)
    /// plus endogenous self-interoception refresh serialized under `computeLock`.
    @discardableResult
    public func idleConsolidate(phaseLevel: Int32 = 2) throws -> ChronosLearnReplayOutcome {
        computeLock.lock()
        defer { computeLock.unlock() }
        try requireOpenUnderComputeLock()

        let clampedPhase = max(Int32(1), min(Int32(2), phaseLevel))
        let isoNow = ISO8601DateFormatter().string(from: Date())
        let replayOut = try brain.learn.replay(nowUtcIso: isoNow, phaseLevel: clampedPhase)
        _ = try? syncSelfInteroceptionUnderComputeLock()
        let saved = try brain.save(stateDir: config.stateDir)
        refreshCachedTelemetryUnderComputeLock(savedGen: saved.generationId, savedDigest: saved.hotSha256)

        stateLock.lock()
        idleReplayRuns += 1
        lastReplayPhase = replayOut.phaseLevel
        reinterpretedColdTotal &+= replayOut.reinterpretedColdCount
        consolidatedSlotsTotal &+= replayOut.consolidatedSlotCount
        pendingQuietReplay = false
        if clampedPhase >= 2 {
            pendingDeepConsolidation = false
        }
        stateLock.unlock()
        return replayOut
    }

    /// Starts non-blocking background brain-inspired idle maintenance (`phase=1` Quiet-Wake SWR after 45s quiet,
    /// `phase=2` Deep-Idle SWS after 180s quiet) using `computeLock.try()` so it never stalls live speech or inference.
    public func startAutonomousIdleMaintenance(
        quietWakeDelaySec: TimeInterval = 45.0,
        deepIdleDelaySec: TimeInterval = 180.0
    ) {
        _ = try? syncSelfInteroception()
        stateLock.lock()
        if isClosed || idleMaintenanceTimer != nil {
            stateLock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 15.0, repeating: 15.0, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let closed = self.isClosed
            let status = self.currentStatus
            let spkPlaying = self.externalSpeakerPlaying
            let idleSec = Date().timeIntervalSince(self.lastInteractionAt)
            let wantDeep = self.pendingDeepConsolidation && idleSec >= deepIdleDelaySec
            let wantQuiet = self.pendingQuietReplay && idleSec >= quietWakeDelaySec
            self.stateLock.unlock()

            guard !closed, status == "STANDBY", !spkPlaying, (wantDeep || wantQuiet) else { return }
            guard self.computeLock.try() else { return }
            defer { self.computeLock.unlock() }
            let targetPhase: Int32 = wantDeep ? 2 : 1
            _ = try? self.idleConsolidate(phaseLevel: targetPhase)
        }
        idleMaintenanceTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    /// Composes a family-native multi-turn + `<observation>` continuation prompt from `ChronosInferSession.formatCapsulePrompt`,
    /// supporting both `Qwen3.5/3.8` ChatML (`<|im_start|>`) and `Gemma-4` (`<|turn>`) without private C++ headers.
    public static func composeMultiturnPrompt(
        singleTurnTemplate: String,
        query: String,
        agentName: String,
        systemPrompt: String,
        actionInstruction: String,
        priorTurns: [JarvisDialogueTurn],
        observationSteps: [JarvisObservationStep] = []
    ) -> String {
        // Bound prior turns to `maxSessionTurns` and `maxSessionWindowUtf8Bytes` from the most recent tail.
        var selectedRev: [JarvisDialogueTurn] = []
        var usedBytes = 0
        for turn in priorTurns.suffix(maxSessionTurns).reversed() {
            let turnBytes = turn.user.utf8.count + turn.assistant.utf8.count + 48
            if !selectedRev.isEmpty && (usedBytes + turnBytes > maxSessionWindowUtf8Bytes) {
                break
            }
            selectedRev.append(turn)
            usedBytes += turnBytes
        }
        let boundedTurns = Array(selectedRev.reversed())

        let cleanAgent = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAct = actionInstruction.trimmingCharacters(in: .whitespacesAndNewlines)

        var directiveParts: [String] = []
        if !cleanAgent.isEmpty && !cleanSys.isEmpty {
            directiveParts.append("你是\(cleanAgent)。\(cleanSys)")
        } else if !cleanAgent.isEmpty {
            directiveParts.append("你是\(cleanAgent)。")
        } else if !cleanSys.isEmpty {
            directiveParts.append(cleanSys)
        }
        if !cleanAct.isEmpty {
            directiveParts.append(cleanAct)
        }
        let directiveBlock = directiveParts.joined(separator: "\n")

        // 1. Qwen3.5 / Qwen3.8 ChatML framing
        if singleTurnTemplate.contains("<|im_start|>user\n") {
            let assistantOpenTag = "<|im_start|>assistant\n"
            let assistantPrefix: String
            if let r = singleTurnTemplate.range(of: assistantOpenTag, options: .backwards) {
                assistantPrefix = String(singleTurnTemplate[r.lowerBound...])
            } else {
                assistantPrefix = "<|im_start|>assistant\n<think>\n\n</think>\n\n"
            }

            var nativeSystemBody = ""
            if singleTurnTemplate.hasPrefix("<|im_start|>system\n"),
               let endSys = singleTurnTemplate.range(of: "<|im_end|>\n") {
                let bodyStart = singleTurnTemplate.index(singleTurnTemplate.startIndex, offsetBy: "<|im_start|>system\n".count)
                nativeSystemBody = String(singleTurnTemplate[bodyStart..<endSys.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var sysSections: [String] = []
            if !directiveBlock.isEmpty {
                sysSections.append(directiveBlock)
            }
            if !nativeSystemBody.isEmpty {
                sysSections.append(nativeSystemBody)
            }

            var out = ""
            if !sysSections.isEmpty {
                out += "<|im_start|>system\n" + sysSections.joined(separator: "\n") + "\n<|im_end|>\n"
            }
            for t in boundedTurns {
                out += "<|im_start|>user\n\(t.user)<|im_end|>\n"
                out += "\(assistantPrefix)\(t.assistant)<|im_end|>\n"
            }
            out += "<|im_start|>user\n\(query)<|im_end|>\n"
            for step in observationSteps {
                out += "\(assistantPrefix)\(step.assistantRaw)<|im_end|>\n"
                out += "<|im_start|>user\n\(step.observationText)<|im_end|>\n"
            }
            out += assistantPrefix
            return out
        }

        // 2. Gemma-4 `<|turn>` framing
        if let userOpen = singleTurnTemplate.range(of: "<|turn>user\n") {
            let bosPrefix = String(singleTurnTemplate[..<userOpen.lowerBound])
            let modelOpenTag = "<|turn>model\n"
            let modelPrefix: String
            let currentUserBody: String
            if let modelRange = singleTurnTemplate.range(of: modelOpenTag, options: .backwards) {
                modelPrefix = String(singleTurnTemplate[modelRange.lowerBound...])
                var between = String(singleTurnTemplate[userOpen.upperBound..<modelRange.lowerBound])
                if let closeTurn = between.range(of: "<turn|>", options: .backwards) {
                    between = String(between[..<closeTurn.lowerBound])
                }
                currentUserBody = between
            } else {
                modelPrefix = modelOpenTag
                currentUserBody = query
            }

            var out = bosPrefix
            if boundedTurns.isEmpty {
                let firstUser = directiveBlock.isEmpty ? currentUserBody : "\(directiveBlock)\n\n\(currentUserBody)"
                out += "<|turn>user\n\(firstUser)<turn|>\n"
            } else {
                for (idx, t) in boundedTurns.enumerated() {
                    let uText = (idx == 0 && !directiveBlock.isEmpty) ? "\(directiveBlock)\n\n\(t.user)" : t.user
                    out += "<|turn>user\n\(uText)<turn|>\n"
                    out += "<|turn>model\n\(t.assistant)<turn|>\n"
                }
                out += "<|turn>user\n\(currentUserBody)<turn|>\n"
            }
            for step in observationSteps {
                out += "<|turn>model\n\(step.assistantRaw)<turn|>\n"
                out += "<|turn>user\n\(step.observationText)<turn|>\n"
            }
            out += modelPrefix
            return out
        }

        return singleTurnTemplate
    }

    private func buildActionProtocolInstruction() -> String {
        stateLock.lock()
        let customList = customActionTools.map { "\($0.key): \($0.value.description)" }.sorted()
        stateLock.unlock()
        var lines: [String] = [
            "本地动作与观察续行机制：仅当用户明确要求执行下列本机操作时，在回复中输出 <action>{\"tool\":\"工具名\",...}</action>，系统执行后会向你返回 <observation>结果</observation>；若用户原话还包含其他尚未完成的意图，收到 <observation> 后必须继续用纯文本口语一并回答完（普通问答、追问、讲笑话、科普或闲聊严禁输出 <action>）：",
            "1) 记住或修改个人事实/日程/偏好：<action>{\"tool\":\"remember_fact\",\"fact\":\"要记住的内容\",\"topic\":\"general\"}</action>",
            "2) 仅当用户询问本机共存了多少条记忆、或系统未提供相关记录而用户明确要求检索历史记忆时：<action>{\"tool\":\"inspect_memory\",\"query\":\"检索词\"}</action>（若系统提示已附带相关记忆记录，直接据此作答，无需调用）",
            "3) 忘掉最近几轮对话：<action>{\"tool\":\"forget_recent_dialogue\",\"turns\":1}</action>",
            "4) 切换播报音色(serena/vivian/eric/ryan)：<action>{\"tool\":\"set_speaker\",\"speaker\":\"serena\"}</action>",
            "5) 开关唤醒词模式：<action>{\"tool\":\"set_wake_word_mode\",\"enabled\":true}</action>",
        ]
        for (idx, desc) in customList.enumerated() {
            lines.append("\(idx + 6)) \(desc)")
        }
        return lines.joined(separator: "\n")
    }

    private static func extractPlainCapsuleSnippets(_ capsule: String) -> [String] {
        var out: [String] = []
        for rawLine in capsule.split(separator: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("-") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            while line.hasPrefix("["), let closeBracket = line.firstIndex(of: "]") {
                line = String(line[line.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)
            }
            if !line.isEmpty {
                out.append(line)
            }
        }
        return out
    }

    private func executeActionCallsUnderComputeLock(
        _ calls: [JarvisActionCall],
        source: String,
        isPrivate: Bool,
        learnedGen: inout Int32,
        didForgetDialogue: inout Bool
    ) -> (observationPayload: String, rawObservationJSON: String, priorToolCallName: String, actionSummary: String) {
        var obsObjects: [[String: Any]] = []
        var summaries: [String] = []

        for call in calls {
            let args = call.argumentsObject()
            switch call.tool {
            case "remember_fact":
                let fact = ((args["fact"] as? String) ?? (args["text"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let topic = ((args["topic"] as? String) ?? "general")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isPrivate {
                    obsObjects.append(["ok": false, "tool": "remember_fact", "reason": "private_session_active"])
                    summaries.append("remember_fact[PRIVATE_SKIPPED]")
                } else if fact.isEmpty {
                    obsObjects.append(["ok": false, "tool": "remember_fact", "reason": "empty_fact"])
                } else if let rep = try? remember(
                    fact,
                    topic: topic.isEmpty ? "general" : topic,
                    source: source,
                    sourceKind: .ownerExplicit
                ) {
                    learnedGen = max(learnedGen, rep.syncedGenerationId)
                    obsObjects.append([
                        "ok": true,
                        "tool": "remember_fact",
                        "fact": fact,
                        "synced_gen": rep.syncedGenerationId,
                        "active_slots": rep.activeSlotCount,
                    ])
                    summaries.append("remember_fact")
                } else {
                    obsObjects.append(["ok": false, "tool": "remember_fact", "reason": "save_failed"])
                }

            case "inspect_memory":
                let q = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                _ = try? syncSelfInteroceptionUnderComputeLock()
                let info = try? brain.learn.info()
                var matched: [String] = []
                if !q.isEmpty && !isPrivate {
                    let tap = try? brain.infer.captureDualHiddenSequence(
                        text: q,
                        includeNll: false,
                        includeHashes: true,
                        retainState: false
                    )
                    if let r = try? brain.learn.routeReadoutV2(
                        query: q,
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
                    ), r.routedSlotCount > 0 {
                        matched = Self.extractPlainCapsuleSnippets(r.capsule)
                    }
                }
                stateLock.lock()
                let repRuns = self.idleReplayRuns
                let repReint = self.reinterpretedColdTotal
                let repCoal = self.consolidatedSlotsTotal
                stateLock.unlock()
                obsObjects.append([
                    "ok": true,
                    "tool": "inspect_memory",
                    "active_slots": info?.activeSlotCount ?? 0,
                    "cold_records": info?.coldRecordCount ?? 0,
                    "synced_gen": syncedGen,
                    "idle_replay_runs": repRuns,
                    "reinterpreted_cold_records": repReint,
                    "consolidated_slots": repCoal,
                    "matched_records": matched,
                ])
                summaries.append("inspect_memory")

            case "forget_recent_dialogue":
                let turns = max(1, min(24, (args["turns"] as? NSNumber)?.intValue ?? 1))
                didForgetDialogue = true
                stateLock.lock()
                let dropSession = min(turns, sessionTurns.count)
                if dropSession > 0 {
                    sessionTurns.removeLast(dropSession)
                }
                let dropHist = min(turns, history.count)
                if dropHist > 0 {
                    history.removeFirst(dropHist)
                }
                let remTurns = sessionTurns.count
                stateLock.unlock()
                obsObjects.append([
                    "ok": true,
                    "tool": "forget_recent_dialogue",
                    "forgot_turns": turns,
                    "remaining_session_turns": remTurns,
                ])
                summaries.append("forget_recent_dialogue(\(turns))")

            case "set_speaker":
                let spk = ((args["speaker"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let allowed = ["serena", "vivian", "eric", "ryan"]
                if allowed.contains(spk) {
                    stateLock.lock()
                    self.speaker = spk
                    stateLock.unlock()
                    obsObjects.append(["ok": true, "tool": "set_speaker", "speaker": spk])
                    summaries.append("set_speaker(\(spk))")
                } else {
                    obsObjects.append(["ok": false, "tool": "set_speaker", "allowed": allowed])
                }

            case "set_wake_word_mode":
                let en: Bool
                if let b = args["enabled"] as? Bool {
                    en = b
                } else if let n = args["enabled"] as? NSNumber {
                    en = n.boolValue
                } else {
                    en = false
                }
                stateLock.lock()
                self.requireWakeWord = en
                if en {
                    self.followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
                }
                stateLock.unlock()
                obsObjects.append(["ok": true, "tool": "set_wake_word_mode", "require_wake_word": en])
                summaries.append("set_wake_word_mode(\(en))")

            default:
                stateLock.lock()
                let custom = customActionTools[call.tool]
                stateLock.unlock()
                if let custom = custom {
                    let resultText = custom.handler(args)
                    obsObjects.append(["ok": true, "tool": call.tool, "result": resultText])
                    summaries.append(call.tool)
                } else {
                    obsObjects.append(["ok": false, "tool": call.tool, "reason": "unknown_tool"])
                }
            }
        }

        let jsonStr: String
        if let data = try? JSONSerialization.data(withJSONObject: obsObjects, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            jsonStr = s
        } else {
            jsonStr = "[{\"ok\":true}]"
        }
        let observationEnvelope =
            "<observation>\(jsonStr)</observation>\n"
            + "如果刚才的口语回复尚未向用户说明该结果，或者用户原话中还有其他尚未回答的意图/请求，请直接用纯文本自然口语接着完整说完（不要重复刚才已经说过的话，禁止任何 Markdown 和 Emoji）；如果所有意图和确认都已在刚才的话里完整说完，请只输出 <done/>。"
        return (observationEnvelope, jsonStr, calls.last?.tool ?? "", summaries.joined(separator: ", "))
    }

    private static func joinSpokenStepTexts(_ parts: [String]) -> String {
        let nonEmpty = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard var acc = nonEmpty.first else { return "" }
        let endPunct: Set<Character> = ["。", "！", "？", "；", ".", "!", "?", ";"]
        for nxt in nonEmpty.dropFirst() {
            if let lastCh = acc.last, !endPunct.contains(lastCh) {
                acc += "。"
            }
            acc += nxt
        }
        return acc
    }

    /// Routes `query` against `ChronosLearnSession`, formats a true multi-turn dialogue prompt with `sessionTurns`,
    /// and runs an `<action>` -> `<observation>` multi-step continuation loop (`<= maxObservationSteps`) so compound
    /// user intents and follow-up confirmations complete seamlessly in one conversational turn.
    private func runMultiturnObservationLoopUnderComputeLock(
        _ query: String,
        source: String,
        isPrivate: Bool,
        maxNewTokens: Int32,
        learnedGen: inout Int32,
        didForgetDialogue: inout Bool,
        onVisibleToken: ((String) -> Bool)?,
        onStepBoundaryBeforeObservation: (() -> Bool)? = nil
    ) throws -> (
        rawText: String,
        spokenText: String,
        capsule: String,
        routedSlotCount: Int32,
        zeroGateActive: Bool,
        splitPrefillUsed: Bool,
        planeDegraded: Bool,
        dualHiddenCallCount: UInt64,
        firstPrefillMs: Double,
        totalMs: Double,
        decodeTokensPerSec: Double,
        executedAction: String,
        observationStepsCount: Int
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
        var effectiveRoutedCount = routed.routedSlotCount
        var effectiveZeroGate = (routed.routedSlotCount == 0)
        var currentActiveCapsule: String? = effectiveZeroGate ? nil : routed.capsule

        stateLock.lock()
        let curName = self.agentName
        let priorTurns = isPrivate ? [] : self.sessionTurns
        lastInteractionAt = Date()
        stateLock.unlock()

        var currentSingleTurnTemplate = try brain.infer.formatCapsulePrompt(
            question: query,
            routedCapsule: currentActiveCapsule
        )
        let actionInstr = buildActionProtocolInstruction()

        var obsSteps: [JarvisObservationStep] = []
        var rawSteps: [String] = []
        var spokenSteps: [String] = []
        var actionSummaries: [String] = []
        var firstPrefillMs: Double = 0.0
        var totalDecodeMs: Double = 0.0
        var totalGenTokens: Int32 = 0
        var totalElapsedMs: Double = 0.0
        var cancelledByCallback = false

        for stepIdx in 0..<Self.maxObservationSteps {
            let prompt = Self.composeMultiturnPrompt(
                singleTurnTemplate: currentSingleTurnTemplate,
                query: query,
                agentName: curName,
                systemPrompt: config.systemPrompt,
                actionInstruction: actionInstr,
                priorTurns: priorTurns,
                observationSteps: obsSteps
            )

            var stepNeedsLeadingPeriod = false
            if stepIdx > 0, let prevSpoken = spokenSteps.last, !prevSpoken.isEmpty {
                let endPunct: Set<Character> = ["。", "！", "？", "；", ".", "!", "?", ";"]
                if let lastCh = prevSpoken.last, !endPunct.contains(lastCh) {
                    stepNeedsLeadingPeriod = true
                }
            }
            var emittedLeadingSep = false

            let stepOut = try brain.infer.generate(
                prompt: prompt,
                maxNewTokens: maxNewTokens,
                onToken: { _, _, piece in
                    guard !piece.isEmpty else { return true }
                    if stepNeedsLeadingPeriod && !emittedLeadingSep {
                        let cleanCheck = JarvisWakeParser.cleanSpokenReply(piece)
                        if !cleanCheck.isEmpty {
                            emittedLeadingSep = true
                            if let cb = onVisibleToken, !cb("。") {
                                cancelledByCallback = true
                                return false
                            }
                        }
                    }
                    if let cb = onVisibleToken, !cb(piece) {
                        cancelledByCallback = true
                        return false
                    }
                    return true
                }
            )

            if stepIdx == 0 {
                firstPrefillMs = stepOut.prefillMs
            }
            totalDecodeMs += stepOut.decodeMs
            totalGenTokens += stepOut.generatedTokens
            totalElapsedMs += stepOut.totalMs

            rawSteps.append(stepOut.text)
            let stepSpoken = JarvisWakeParser.cleanSpokenReply(stepOut.text)
            if !stepSpoken.isEmpty {
                spokenSteps.append(stepSpoken)
            }

            if cancelledByCallback || stepOut.finishReason == "cancelled" {
                break
            }

            let actionCalls = JarvisWakeParser.extractActionCalls(stepOut.text)
            if actionCalls.isEmpty || stepIdx + 1 >= Self.maxObservationSteps {
                break
            }

            if let boundaryCb = onStepBoundaryBeforeObservation, !boundaryCb() {
                break
            }

            let exec = executeActionCallsUnderComputeLock(
                actionCalls,
                source: source,
                isPrivate: isPrivate,
                learnedGen: &learnedGen,
                didForgetDialogue: &didForgetDialogue
            )
            if !exec.actionSummary.isEmpty {
                actionSummaries.append(exec.actionSummary)
            }
            // Native ChronosLearnKit observation-conditioned re-routing (`priorToolCall` + `toolObservation`):
            // lets newly observed tool/memory outcomes unlock multi-hop memory records for remaining user intents.
            if !isPrivate, !exec.priorToolCallName.isEmpty,
               let rerouted = try? brain.learn.routeReadoutV2(
                   query: query,
                   options: ChronosLearnRouteOptions(
                       routeMode: .auto,
                       maxSlots: 4,
                       neighborHops: 1,
                       priorToolCall: exec.priorToolCallName,
                       toolObservation: exec.rawObservationJSON,
                       dHidden: tap?.hiddenSize ?? 0,
                       queryNTok: tap?.packedLearnNTok ?? 0,
                       queryE0Hidden: tap?.e0,
                       queryHmHidden: tap?.hm
                   ),
                   includeCleanChat: false,
                   maxSlotsOut: 4
               ), rerouted.routedSlotCount > 0 {
                effectiveRoutedCount = max(effectiveRoutedCount, rerouted.routedSlotCount)
                effectiveZeroGate = false
                currentActiveCapsule = rerouted.capsule
                if let refreshedTpl = try? brain.infer.formatCapsulePrompt(
                    question: query,
                    routedCapsule: currentActiveCapsule
                ) {
                    currentSingleTurnTemplate = refreshedTpl
                }
            }
            obsSteps.append(JarvisObservationStep(
                assistantRaw: stepOut.text,
                observationText: exec.observationPayload
            ))
        }

        let avgTokPerSec = (totalDecodeMs > 0.5 && totalGenTokens > 0)
            ? (Double(totalGenTokens) * 1000.0 / totalDecodeMs)
            : 0.0

        return (
            rawText: rawSteps.joined(separator: "\n"),
            spokenText: Self.joinSpokenStepTexts(spokenSteps),
            capsule: currentActiveCapsule ?? "",
            routedSlotCount: effectiveRoutedCount,
            zeroGateActive: effectiveZeroGate,
            splitPrefillUsed: false,
            planeDegraded: tap == nil,
            dualHiddenCallCount: brain.dualHiddenCallCount,
            firstPrefillMs: firstPrefillMs,
            totalMs: totalElapsedMs,
            decodeTokensPerSec: avgTokPerSec,
            executedAction: actionSummaries.joined(separator: ", "),
            observationStepsCount: obsSteps.count
        )
    }

    /// Asynchronously ingests a completed non-private conversational turn into On-Device Encrypted Memory
    /// (`PASSIVE_OBSERVE`) AFTER audio/text delivery finishes so continual learning adds 0 ms to TTFA.
    private func schedulePassiveDialogueLearningIfEligible(
        query: String,
        reply: String,
        priorTopicHint: String?,
        source: String,
        alreadyLearnedExplicitly: Bool
    ) {
        guard !alreadyLearnedExplicitly else { return }
        let trimmedQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedA = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmedQ.count >= 4 || (trimmedQ.count >= 2 && trimmedA.count >= 24)), !trimmedA.isEmpty else { return }
        stateLock.lock()
        let isPriv = self.privateSession
        let curName = self.agentName
        let closed = self.isClosed
        stateLock.unlock()
        guard !isPriv, !closed else { return }

        let conciseReply = trimmedA.count > 220 ? String(trimmedA.prefix(220)) + "…" : trimmedA
        let episodeText: String
        if trimmedQ.count < 6, let hint = priorTopicHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            let shortHint = hint.count > 48 ? String(hint.prefix(48)) + "…" : hint
            episodeText = "对话记录｜承接「\(shortHint)」用户追问：\(trimmedQ)｜\(curName)：\(conciseReply)"
        } else {
            episodeText = "对话记录｜用户：\(trimmedQ)｜\(curName)：\(conciseReply)"
        }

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
                currentStatus = micMuted ? "STANDBY" : "OBSERVING"
                followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
                lastTranscript = rawText
                lastReply = greeting
                lastAction = ""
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
        pendingObservationAfterPlayback = false
        currentStatus = "THINKING"
        activeReplyPartial = ""
        lastOverheardTranscript = ""
        let isPrivate = self.privateSession
        let priorUserHint = self.sessionTurns.last?.user
        stateLock.unlock()

        var learnedGen: Int32 = 0
        var didForgetDialogue = false
        if learnDeclarativeUpdate && !isPrivate {
            let rep = try remember(effectiveQuery, topic: topic, source: source, sourceKind: .ownerExplicit)
            learnedGen = rep.syncedGenerationId
        }

        let tokenLimit = maxNewTokens ?? config.maxNewTokens
        var rawStreamAcc = ""
        let ans: (
            rawText: String,
            spokenText: String,
            capsule: String,
            routedSlotCount: Int32,
            zeroGateActive: Bool,
            splitPrefillUsed: Bool,
            planeDegraded: Bool,
            dualHiddenCallCount: UInt64,
            firstPrefillMs: Double,
            totalMs: Double,
            decodeTokensPerSec: Double,
            executedAction: String,
            observationStepsCount: Int
        )
        do {
            ans = try runMultiturnObservationLoopUnderComputeLock(
                effectiveQuery,
                source: source,
                isPrivate: isPrivate,
                maxNewTokens: tokenLimit,
                learnedGen: &learnedGen,
                didForgetDialogue: &didForgetDialogue,
                onVisibleToken: { [weak self] piece in
                    rawStreamAcc += piece
                    if let self = self {
                        let cleanPartial = JarvisWakeParser.cleanSpokenReply(rawStreamAcc)
                        self.stateLock.lock()
                        self.activeReplyPartial = cleanPartial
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

        let clean = ans.spokenText.isEmpty ? JarvisWakeParser.cleanSpokenReply(ans.rawText) : ans.spokenText
        let displayReply = clean.isEmpty
            ? (ans.executedAction.isEmpty ? ans.rawText.trimmingCharacters(in: .whitespacesAndNewlines) : "好的，已完成。")
            : clean

        let tsFmt = DateFormatter()
        tsFmt.dateFormat = "HH:mm:ss"
        let tsStr = tsFmt.string(from: Date())

        refreshCachedTelemetryUnderComputeLock()

        stateLock.lock()
        currentStatus = micMuted ? "STANDBY" : "OBSERVING"
        activeReplyPartial = ""
        lastTranscript = effectiveQuery
        lastReply = displayReply
        lastAction = ans.executedAction
        lastRoutedCapsule = ans.capsule
        lastRoutedSlots = ans.routedSlotCount
        lastTtfaMs = ans.firstPrefillMs
        lastTokPerSec = ans.decodeTokensPerSec
        followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
        if !didForgetDialogue {
            pushSessionTurnLocked(user: effectiveQuery, assistant: displayReply, wasInterrupted: false)
            let item = JarvisHistoryItem(
                tsLocal: tsStr,
                source: source,
                syncedGen: syncedGen,
                learnedGen: learnedGen,
                ttfaMs: (ans.firstPrefillMs * 10.0).rounded() / 10.0,
                transcript: effectiveQuery,
                reply: displayReply,
                action: ans.executedAction
            )
            history.insert(item, at: 0)
            if history.count > 24 {
                history.removeLast(history.count - 24)
            }
        }
        stateLock.unlock()

        let interactiveSources: Set<String> = ["vpio_bargein", "ask_stream", "menubar_text", "hud_console", "hud_duplex", "ptt_audio", "api_ask"]
        if interactiveSources.contains(source) && !didForgetDialogue {
            schedulePassiveDialogueLearningIfEligible(
                query: effectiveQuery,
                reply: displayReply,
                priorTopicHint: priorUserHint,
                source: source,
                alreadyLearnedExplicitly: learnDeclarativeUpdate || (learnedGen > 0)
            )
        }

        return JarvisTurnReport(
            query: effectiveQuery,
            rawAnswer: ans.rawText,
            cleanAnswer: displayReply,
            capsule: ans.capsule,
            routedSlotCount: ans.routedSlotCount,
            zeroGateActive: ans.zeroGateActive,
            splitPrefillUsed: ans.splitPrefillUsed,
            planeDegraded: ans.planeDegraded,
            dualHiddenCallCount: ans.dualHiddenCallCount,
            decodeTokensPerSec: ans.decodeTokensPerSec,
            totalMs: ans.totalMs,
            wakeGated: false,
            executedAction: ans.executedAction,
            observationSteps: ans.observationStepsCount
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
                var wakeAudioBytes = 0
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
                            onChunkInt16: { chunk in
                                wakeAudioBytes += chunk.count
                                return audioCb(chunk)
                            }
                        )
                    }
                }
                let ttfaMs = firstAudioAt.map { ($0 - turnStartedAt) * 1000.0 } ?? 0.5
                stateLock.lock()
                if source == "vpio_bargein" && wakeAudioBytes > 0 && externalSpeakerPlaying {
                    currentStatus = "SPEAKING"
                    pendingObservationAfterPlayback = true
                    playbackFallbackDeadline = Date().addingTimeInterval(min(8.0, Double(wakeAudioBytes) / 48000.0 + 0.8))
                    followupDeadline = playbackFallbackDeadline.addingTimeInterval(config.observationWindowSec)
                } else {
                    currentStatus = micMuted ? "STANDBY" : "OBSERVING"
                    speakerRmsNorm = 0.0
                    followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
                }
                lastTranscript = rawText
                lastReply = greeting
                lastAction = ""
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
        pendingObservationAfterPlayback = false
        currentStatus = "THINKING"
        activeReplyPartial = ""
        lastTranscript = effectiveQuery
        lastOverheardTranscript = ""
        let isPrivate = self.privateSession
        let priorUserHint = self.sessionTurns.last?.user
        stateLock.unlock()
        defer {
            stateLock.lock()
            if currentStatus == "THINKING" || (currentStatus == "SPEAKING" && !pendingObservationAfterPlayback) {
                currentStatus = "STANDBY"
                speakerRmsNorm = 0.0
            }
            activeReplyPartial = ""
            stateLock.unlock()
        }

        var learnedGen: Int32 = 0
        var didForgetDialogue = false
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

        var rawStreamAcc = ""
        let ans: (
            rawText: String,
            spokenText: String,
            capsule: String,
            routedSlotCount: Int32,
            zeroGateActive: Bool,
            splitPrefillUsed: Bool,
            planeDegraded: Bool,
            dualHiddenCallCount: UInt64,
            firstPrefillMs: Double,
            totalMs: Double,
            decodeTokensPerSec: Double,
            executedAction: String,
            observationStepsCount: Int
        )
        do {
            ans = try runMultiturnObservationLoopUnderComputeLock(
                effectiveQuery,
                source: source,
                isPrivate: isPrivate,
                maxNewTokens: effectiveMaxTokens,
                learnedGen: &learnedGen,
                didForgetDialogue: &didForgetDialogue,
                onVisibleToken: { [weak self] piece in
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
                    rawStreamAcc += piece
                    let cleanPartial = JarvisWakeParser.cleanSpokenReply(rawStreamAcc)
                    self.stateLock.lock()
                    self.activeReplyPartial = cleanPartial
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
                },
                onStepBoundaryBeforeObservation: { [weak self] in
                    guard let self = self else { return false }
                    if aborted || self.currentEpoch() != turnEpoch {
                        return false
                    }
                    let stepTail = clauseStreamer.finish()
                    clauseStreamer.resetPreservingEmittedCount()
                    if !stepTail.isEmpty {
                        return enqueueClausesForTTS(stepTail)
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

        let wasInterrupted = aborted || (self.currentEpoch() != turnEpoch)
        let clean = ans.spokenText.isEmpty ? JarvisWakeParser.cleanSpokenReply(ans.rawText) : ans.spokenText
        let displayReply = clean.isEmpty
            ? (ans.executedAction.isEmpty ? ans.rawText.trimmingCharacters(in: .whitespacesAndNewlines) : "好的，已完成。")
            : clean

        let tsFmt = DateFormatter()
        tsFmt.dateFormat = "HH:mm:ss"
        let tsStr = tsFmt.string(from: Date())

        let measuredTtfaMs: Double
        if let fa = firstAudioAt {
            measuredTtfaMs = (fa - turnStartedAt) * 1000.0
        } else if let ft = firstTokenAt {
            measuredTtfaMs = (ft - turnStartedAt) * 1000.0
        } else {
            measuredTtfaMs = ans.firstPrefillMs
        }

        refreshCachedTelemetryUnderComputeLock()

        stateLock.lock()
        activeReplyPartial = ""
        if !wasInterrupted && self.activeEpoch == turnEpoch {
            if source == "vpio_bargein" && emittedPcmBytes > 0 && externalSpeakerPlaying {
                currentStatus = "SPEAKING"
                pendingObservationAfterPlayback = true
                playbackFallbackDeadline = Date().addingTimeInterval(min(25.0, Double(emittedPcmBytes) / 48000.0 + 1.0))
                followupDeadline = playbackFallbackDeadline.addingTimeInterval(config.observationWindowSec)
            } else {
                pendingObservationAfterPlayback = false
                speakerRmsNorm = 0.0
                currentStatus = micMuted ? "STANDBY" : "OBSERVING"
                followupDeadline = Date().addingTimeInterval(config.observationWindowSec)
            }
        } else {
            pendingObservationAfterPlayback = false
            speakerRmsNorm = 0.0
            if currentStatus == "THINKING" || currentStatus == "SPEAKING" {
                currentStatus = micMuted ? "STANDBY" : "OBSERVING"
            }
        }
        lastTranscript = effectiveQuery
        lastReply = displayReply
        lastAction = ans.executedAction
        lastRoutedCapsule = ans.capsule
        lastRoutedSlots = ans.routedSlotCount
        lastTtfaMs = measuredTtfaMs
        lastTokPerSec = ans.decodeTokensPerSec
        if !didForgetDialogue {
            pushSessionTurnLocked(user: effectiveQuery, assistant: displayReply, wasInterrupted: wasInterrupted)
            let item = JarvisHistoryItem(
                tsLocal: tsStr,
                source: source,
                syncedGen: syncedGen,
                learnedGen: learnedGen,
                ttfaMs: (measuredTtfaMs * 10.0).rounded() / 10.0,
                transcript: effectiveQuery,
                reply: wasInterrupted && !displayReply.isEmpty ? "\(displayReply)（已打断）" : displayReply,
                action: ans.executedAction
            )
            history.insert(item, at: 0)
            if history.count > 24 {
                history.removeLast(history.count - 24)
            }
        }
        stateLock.unlock()

        if !wasInterrupted && !didForgetDialogue {
            schedulePassiveDialogueLearningIfEligible(
                query: effectiveQuery,
                reply: displayReply,
                priorTopicHint: priorUserHint,
                source: source,
                alreadyLearnedExplicitly: learnDeclarativeUpdate || (learnedGen > 0)
            )
        }

        return JarvisTurnReport(
            query: effectiveQuery,
            rawAnswer: ans.rawText,
            cleanAnswer: displayReply,
            capsule: ans.capsule,
            routedSlotCount: ans.routedSlotCount,
            zeroGateActive: ans.zeroGateActive,
            splitPrefillUsed: ans.splitPrefillUsed,
            planeDegraded: ans.planeDegraded,
            dualHiddenCallCount: ans.dualHiddenCallCount,
            decodeTokensPerSec: ans.decodeTokensPerSec,
            totalMs: (CFAbsoluteTimeGetCurrent() - turnStartedAt) * 1000.0,
            wakeGated: false,
            executedAction: ans.executedAction,
            observationSteps: ans.observationStepsCount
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
        refreshObservationExpiryLocked()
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
        refreshObservationExpiryLocked()

        let remFollowup = max(0.0, followupDeadline.timeIntervalSinceNow)
        let hideText = (disclosureMode == "METRICS_ONLY") || privateSession
        let sessionTurnCount = sessionTurns.count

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
            "自省与回放：自省同步 \(selfInteroceptionUpdates) 次 · 闲时回放巩固 \(idleReplayRuns) 次（重解释旧经历 \(reinterpretedColdTotal) 条 · 归并记忆 \(consolidatedSlotsTotal) 条）",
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
            "observing": (currentStatus == "OBSERVING"),
            "observation_remaining_s": (remFollowup * 10.0).rounded() / 10.0,
            "followup_remaining_s": (remFollowup * 10.0).rounded() / 10.0,
            "session_turns": sessionTurnCount,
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
            "active_tools": 5 + customActionTools.count,
            "last_asr_ms": (lastAsrMs * 10.0).rounded() / 10.0,
            "last_ttfa_ms": (lastTtfaMs * 10.0).rounded() / 10.0,
            "last_tok_per_s": (lastTokPerSec * 10.0).rounded() / 10.0,
            "last_routed_slots": lastRoutedSlots,
            "last_routed_tool": lastRoutedSlots > 0 ? "manifold_format3" : "zero_gate",
            "last_routed_capsule": (disclosureMode == "LAB_SHOWCASE" && !privateSession) ? lastRoutedCapsule : "",
            "last_transcript": hideText ? "" : lastTranscript,
            "last_reply": hideText ? "" : lastReply,
            "last_action": hideText ? "" : lastAction,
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
            "idle_replay": [
                "runs": idleReplayRuns,
                "last_phase": lastReplayPhase,
                "reinterpreted_cold_total": reinterpretedColdTotal,
                "consolidated_slots_total": consolidatedSlotsTotal,
                "self_interoception_updates": selfInteroceptionUpdates,
            ],
            "history": histObjs,
        ]
    }

    public func applyConfigPatch(_ obj: [String: Any]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let m = obj["mic_muted"] as? Bool {
            micMuted = m
            if m && currentStatus == "OBSERVING" {
                currentStatus = "STANDBY"
            }
        }
        if let w = obj["require_wake_word"] as? Bool {
            requireWakeWord = w
            if w {
                followupDeadline = .distantPast
                if currentStatus == "OBSERVING" {
                    currentStatus = "STANDBY"
                }
            }
        }
        if let p = obj["private_session"] as? Bool {
            if privateSession != p {
                sessionTurns.removeAll()
            }
            privateSession = p
        }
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
        let now = Date()
        if let mr = (obj["mic_rms"] as? NSNumber)?.doubleValue, mr.isFinite {
            micRmsNorm = min(1.0, max(0.0, mr / 32768.0))
        }
        if let sr = (obj["speaker_rms"] as? NSNumber)?.doubleValue, sr.isFinite {
            speakerRmsNorm = min(1.0, max(0.0, sr / 32768.0))
        }
        if let bg = (obj["bg_rms"] as? NSNumber)?.doubleValue, bg.isFinite, bg >= 0.0 {
            bgRms = bg
        }
        if let spk = obj["speaking"] as? Bool {
            if spk {
                externalSpeakerPlaying = true
                if currentStatus == "OBSERVING" || currentStatus == "STANDBY" {
                    if pendingObservationAfterPlayback {
                        currentStatus = "SPEAKING"
                    }
                }
            } else {
                let wasPlaying = externalSpeakerPlaying || pendingObservationAfterPlayback
                externalSpeakerPlaying = false
                if wasPlaying {
                    pendingObservationAfterPlayback = false
                    speakerRmsNorm = 0.0
                    if currentStatus == "SPEAKING" || currentStatus == "STANDBY" || currentStatus == "OBSERVING" {
                        if !micMuted {
                            currentStatus = "OBSERVING"
                            followupDeadline = now.addingTimeInterval(config.observationWindowSec)
                        } else {
                            currentStatus = "STANDBY"
                        }
                    }
                }
            }
        }
        if let rec = obj["recording"] as? Bool {
            if rec {
                lastInteractionAt = now
            }
            if rec && (currentStatus == "STANDBY" || currentStatus == "OBSERVING") {
                pendingObservationAfterPlayback = false
                currentStatus = "LISTENING"
            } else if !rec && currentStatus == "LISTENING" {
                if !micMuted && now < followupDeadline {
                    currentStatus = "OBSERVING"
                } else {
                    currentStatus = "STANDBY"
                }
            }
        }
        refreshObservationExpiryLocked(now: now)
        let remFollowup = max(0.0, followupDeadline.timeIntervalSince(now))
        return [
            "ok": true,
            "mic_muted": micMuted,
            "observing": (currentStatus == "OBSERVING"),
            "wake_gated": requireWakeWord && remFollowup <= 0.1,
        ]
    }
}
