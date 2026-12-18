// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosLearnKit
import Darwin
import Foundation

/// Lightweight local-loopback (`127.0.0.1` only) HTTP server for `ChronosJarvisDaemon`.
/// Exposes endpoints consumed by `JarvisMenuBar`, `jarvis_hud.html`, and `jarvis_bargein_daemon`.
public final class JarvisLocalHTTPServer: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let hudHtmlPath: String?
    public let engine: JarvisAgentEngine

    private var listenFd: Int32 = -1
    private var stopFlag = false
    private let stateLock = NSLock()
    private var acceptThread: Thread?

    public init(
        engine: JarvisAgentEngine,
        host: String = "127.0.0.1",
        port: UInt16 = 8098,
        hudHtmlPath: String? = nil
    ) {
        self.engine = engine
        self.host = host
        self.port = port
        self.hudHtmlPath = hudHtmlPath
    }

    deinit {
        stop()
    }

    public func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "ChronosJarvis.HTTP", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ptonRc = host.withCString { Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }
        guard ptonRc == 1 else {
            Darwin.close(fd)
            throw NSError(domain: "ChronosJarvis.HTTP", code: -22, userInfo: [NSLocalizedDescriptionKey: "Invalid IPv4 host \(host)"])
        }

        let bindRc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRc == 0 else {
            let errCode = Int(errno)
            Darwin.close(fd)
            throw NSError(domain: "ChronosJarvis.HTTP", code: errCode, userInfo: [NSLocalizedDescriptionKey: "bind(\(host):\(port)) failed (errno=\(errCode))"])
        }
        guard Darwin.listen(fd, 64) == 0 else {
            let errCode = Int(errno)
            Darwin.close(fd)
            throw NSError(domain: "ChronosJarvis.HTTP", code: errCode, userInfo: [NSLocalizedDescriptionKey: "listen() failed (errno=\(errCode))"])
        }

        stateLock.lock()
        self.listenFd = fd
        self.stopFlag = false
        stateLock.unlock()

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "com.atomgradient.chronos-jarvis.http"
        self.acceptThread = thread
        thread.start()
    }

    public func stop() {
        stateLock.lock()
        stopFlag = true
        let fd = listenFd
        listenFd = -1
        stateLock.unlock()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopFlag
    }

    private func acceptLoop() {
        while !isStopped() {
            stateLock.lock()
            let lfd = listenFd
            stateLock.unlock()
            if lfd < 0 { break }

            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(lfd, $0, &addrLen)
                }
            }
            if cfd < 0 {
                if errno == EINTR { continue }
                if isStopped() { break }
                usleep(10_000)
                continue
            }
            var one: Int32 = 1
            _ = Darwin.setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = Darwin.setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: cfd)
            }
        }
    }

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static func readHTTPRequest(fd: Int32) -> ParsedHTTPRequest? {
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        var headerEndIndex: Int? = nil
        var contentLength = 0
        var method = "GET"
        var path = "/"
        var headers: [String: String] = [:]
        let separator = Data([13, 10, 13, 10]) // \r\n\r\n

        while buffer.count < 32 * 1024 * 1024 {
            if let hEnd = headerEndIndex {
                if buffer.count >= hEnd + contentLength {
                    break
                }
            }
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                break
            }
            buffer.append(chunk, count: n)

            if headerEndIndex == nil, let range = buffer.range(of: separator) {
                headerEndIndex = range.upperBound
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                guard let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
                let lines = headerStr.components(separatedBy: "\r\n")
                guard let reqLine = lines.first else { return nil }
                let parts = reqLine.split(separator: " ")
                guard parts.count >= 2 else { return nil }
                method = String(parts[0]).uppercased()
                let rawTarget = String(parts[1])
                path = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget

                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
                if let clStr = headers["content-length"], let cl = Int(clStr), cl >= 0 {
                    contentLength = cl
                }
            }
        }

        guard let hEnd = headerEndIndex else { return nil }
        let endIdx = min(buffer.count, hEnd + contentLength)
        let body = (endIdx > hEnd) ? buffer.subdata(in: hEnd..<endIdx) : Data()
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private static func sendAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    private static func writeHTTPResponse(
        fd: Int32,
        status: Int,
        statusText: String = "OK",
        contentType: String = "application/json; charset=utf-8",
        body: Data
    ) {
        let hdr = "HTTP/1.1 \(status) \(statusText)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Access-Control-Allow-Origin: *\r\n"
            + "Connection: close\r\n\r\n"
        if let hdrData = hdr.data(using: .utf8) {
            _ = sendAll(fd: fd, data: hdrData)
            if !body.isEmpty {
                _ = sendAll(fd: fd, data: body)
            }
        }
    }

    private static func writeJSON(fd: Int32, status: Int = 200, object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        writeHTTPResponse(fd: fd, status: status, statusText: status == 200 ? "OK" : "Error", body: data)
    }

    private static func writeSSEEvent(fd: Int32, object: [String: Any]) -> Bool {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: object),
              let jsonStr = String(data: jsonData, encoding: .utf8),
              let packet = "data: \(jsonStr)\n\n".data(using: .utf8) else {
            return false
        }
        return sendAll(fd: fd, data: packet)
    }

    private static func writeHTTPChunk(fd: Int32, payload: Data) -> Bool {
        if payload.isEmpty { return true }
        guard let pre = String(format: "%x\r\n", payload.count).data(using: .utf8),
              let post = "\r\n".data(using: .utf8) else {
            return false
        }
        return sendAll(fd: fd, data: pre)
            && sendAll(fd: fd, data: payload)
            && sendAll(fd: fd, data: post)
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        guard let req = Self.readHTTPRequest(fd: fd) else { return }

        if req.method == "OPTIONS" {
            Self.writeHTTPResponse(fd: fd, status: 204, statusText: "No Content", body: Data())
            return
        }

        switch (req.method, req.path) {
        case ("GET", "/health"):
            Self.writeJSON(fd: fd, object: engine.healthJSONObject())

        case ("GET", "/"):
            if let path = hudHtmlPath, let htmlData = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                Self.writeHTTPResponse(fd: fd, status: 200, contentType: "text/html; charset=utf-8", body: htmlData)
            } else {
                let fallback = Data("<html><body><h2>Chronos Jarvis v0.6.17 Running</h2><p>GET /api/status</p></body></html>".utf8)
                Self.writeHTTPResponse(fd: fd, status: 200, contentType: "text/html; charset=utf-8", body: fallback)
            }

        case ("GET", "/api/status"):
            Self.writeJSON(fd: fd, object: engine.statusJSONObject())

        case ("GET", "/api/introspect"):
            do {
                let rawJson = try engine.introspectMemory(includeCold: true, limit: 32)
                if let d = rawJson.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: d) {
                    Self.writeJSON(fd: fd, object: ["ok": true, "introspection": parsed])
                } else {
                    Self.writeJSON(fd: fd, object: ["ok": true, "introspection_raw": rawJson])
                }
            } catch {
                Self.writeJSON(fd: fd, status: 500, object: ["ok": false, "error": error.localizedDescription])
            }

        case ("GET", "/api/levels"):
            Self.writeJSON(fd: fd, object: engine.levelsJSONObject())

        case ("POST", "/api/config"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            engine.applyConfigPatch(obj)
            Self.writeJSON(fd: fd, object: engine.statusJSONObject())

        case ("POST", "/api/audio_meter"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            Self.writeJSON(fd: fd, object: engine.updateAudioMeter(obj))

        case ("POST", "/v1/audio/interrupt"), ("POST", "/api/interrupt"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let reqEp = (obj["epoch"] as? NSNumber)?.uint64Value
            let newEp = engine.interruptAudio(requestedEpoch: reqEp)
            Self.writeJSON(fd: fd, object: ["ok": true, "epoch": newEp])

        case ("POST", "/learn"), ("POST", "/api/remember"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            guard let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["ok": false, "error": "Missing non-empty 'text'"])
                return
            }
            let topic = (obj["topic"] as? String) ?? "general"
            let sourceKind = JarvisAgentEngine.parseLearnSourceKind(from: obj)
            let defaultSource = (sourceKind == .externalUntrusted) ? "external_untrusted" : "owner"
            let source = (obj["source"] as? String) ?? defaultSource
            do {
                let rep = try engine.remember(text, topic: topic, source: source, sourceKind: sourceKind)
                Self.writeJSON(fd: fd, object: [
                    "ok": true,
                    "origin_event_id": rep.originEventId,
                    "relation_to_prior": rep.relationToPrior,
                    "active_slot_count": rep.activeSlotCount,
                    "cold_record_count": rep.coldRecordCount,
                    "synced_gen": rep.syncedGenerationId,
                    "source_kind": rep.sourceKind,
                    "dual_hidden_call_count": rep.dualHiddenCallCount,
                    "tier1_fast_kernel_invocations": rep.tier1FastKernelInvocations,
                    "tier2_latent_arbiter_invocations": rep.tier2LatentArbiterInvocations,
                    "tier2_generated_text_tokens": rep.tier2GeneratedTextTokens,
                    "partial_span_supersede_edges": rep.partialSpanSupersedeEdges,
                    "external_untrusted_tier2_sync_triggers": rep.externalUntrustedTier2SyncTriggers,
                    "external_untrusted_overwrite_leaks": rep.externalUntrustedOverwriteLeaks,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 500, object: ["ok": false, "error": error.localizedDescription])
            }

        case ("POST", "/api/remember_visual"), ("POST", "/v1/vision/observe"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            guard let imagePath = obj["image_path"] as? String, !imagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["ok": false, "error": "Missing non-empty 'image_path'"])
                return
            }
            let decodeText = (obj["decode_text"] as? Bool) ?? false
            let topic = (obj["topic"] as? String) ?? "visual_observation"
            let spatialLocus = obj["spatial_locus"] as? String
            do {
                let out = try engine.rememberVisual(
                    imagePath: (imagePath as NSString).expandingTildeInPath,
                    decodeText: decodeText,
                    spatialLocus: spatialLocus,
                    topic: topic
                )
                Self.writeJSON(fd: fd, object: [
                    "ok": true,
                    "origin_event_id": out.originEventId,
                    "relation_to_prior": out.relationToPrior,
                    "active_slot_count": out.activeSlotCount,
                    "cold_record_count": out.coldRecordCount,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 503, object: ["ok": false, "error": error.localizedDescription])
            }

        case ("POST", "/api/ask"), ("POST", "/api/ask_text"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            guard let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["ok": false, "error": "Missing non-empty 'text'"])
                return
            }
            let bypassWake = (obj["bypass_wake"] as? Bool) ?? true
            let source = (obj["source"] as? String) ?? "api_ask"
            let learnFlag = (obj["remember"] as? Bool) ?? false
            let maxTok = (obj["max_tokens"] as? NSNumber)?.int32Value
            do {
                let turn = try engine.ask(
                    text,
                    bypassWake: bypassWake,
                    source: source,
                    learnDeclarativeUpdate: learnFlag,
                    maxNewTokens: maxTok
                )
                Self.writeJSON(fd: fd, object: [
                    "ok": true,
                    "query": turn.query,
                    "answer": turn.cleanAnswer,
                    "raw_answer": turn.rawAnswer,
                    "action": turn.executedAction,
                    "observation_steps": turn.observationSteps,
                    "routed_slot_count": turn.routedSlotCount,
                    "zero_gate_active": turn.zeroGateActive,
                    "split_prefill_used": turn.splitPrefillUsed,
                    "plane_degraded": turn.planeDegraded,
                    "dual_hidden_call_count": turn.dualHiddenCallCount,
                    "decode_tokens_per_sec": turn.decodeTokensPerSec,
                    "total_ms": turn.totalMs,
                    "wake_gated": turn.wakeGated,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 500, object: ["ok": false, "error": error.localizedDescription])
            }

        case ("POST", "/v1/ask_stream"), ("POST", "/api/ask_stream"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            guard let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["ok": false, "error": "Missing non-empty 'text'"])
                return
            }
            let bypassWake = (obj["bypass_wake"] as? Bool) ?? true
            let source = (obj["source"] as? String) ?? "ask_stream"
            let learnFlag = (obj["remember"] as? Bool) ?? false
            let streamAudio = ((obj["stream_audio"] as? Bool) ?? ((obj["speak"] as? Bool) ?? false)) && (engine.tts != nil)
            let voice = obj["voice"] as? String
            let maxTok = (obj["max_tokens"] as? NSNumber)?.int32Value

            let sseHdr = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: text/event-stream; charset=utf-8\r\n"
                + "Cache-Control: no-cache\r\n"
                + "X-Accel-Buffering: no\r\n"
                + "Access-Control-Allow-Origin: *\r\n"
                + "Connection: close\r\n\r\n"
            guard let hdrData = sseHdr.data(using: .utf8), Self.sendAll(fd: fd, data: hdrData) else { return }

            var partialText = ""
            do {
                let turn: JarvisTurnReport
                if streamAudio {
                    turn = try engine.askStreamingSpeech(
                        text,
                        bypassWake: bypassWake,
                        source: source,
                        learnDeclarativeUpdate: learnFlag,
                        maxNewTokens: maxTok,
                        voice: voice,
                        onTextToken: { piece in
                            partialText += piece
                            let cleanPartial = JarvisWakeParser.cleanSpokenReply(partialText)
                            if cleanPartial.isEmpty { return true }
                            return Self.writeSSEEvent(fd: fd, object: [
                                "type": "delta",
                                "delta": piece,
                                "partial": cleanPartial,
                            ])
                        },
                        onSpeechStart: { true },
                        onAudioChunkInt16: { pcmChunk in
                            if pcmChunk.isEmpty { return true }
                            return Self.writeSSEEvent(fd: fd, object: [
                                "type": "audio",
                                "sample_rate": 24000,
                                "pcm_s16le_b64": pcmChunk.base64EncodedString(),
                            ])
                        }
                    )
                } else {
                    let effectiveTok = maxTok ?? engine.config.maxNewTokens
                    turn = try engine.ask(
                        text,
                        bypassWake: bypassWake,
                        source: source,
                        learnDeclarativeUpdate: learnFlag,
                        maxNewTokens: effectiveTok,
                        onToken: { piece in
                            partialText += piece
                            let cleanPartial = JarvisWakeParser.cleanSpokenReply(partialText)
                            if cleanPartial.isEmpty { return true }
                            return Self.writeSSEEvent(fd: fd, object: [
                                "type": "delta",
                                "delta": piece,
                                "partial": cleanPartial,
                            ])
                        }
                    )
                }
                _ = Self.writeSSEEvent(fd: fd, object: [
                    "type": "done",
                    "ok": true,
                    "query": turn.query,
                    "answer": turn.cleanAnswer,
                    "action": turn.executedAction,
                    "observation_steps": turn.observationSteps,
                    "routed_slot_count": turn.routedSlotCount,
                    "zero_gate_active": turn.zeroGateActive,
                    "wake_gated": turn.wakeGated,
                    "decode_tokens_per_sec": turn.decodeTokensPerSec,
                    "total_ms": turn.totalMs,
                ])
            } catch {
                _ = Self.writeSSEEvent(fd: fd, object: [
                    "type": "error",
                    "ok": false,
                    "error": error.localizedDescription,
                ])
            }

        case ("POST", "/v1/chat/completions"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let msgs = (obj["messages"] as? [[String: Any]]) ?? []
            let lastUser = msgs.last(where: { ($0["role"] as? String) == "user" })?["content"] as? String ?? ""
            guard !lastUser.isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["error": "No user message found"])
                return
            }
            let maxTok = (obj["max_tokens"] as? NSNumber)?.int32Value
            do {
                let turn = try engine.ask(lastUser, bypassWake: false, source: "openai_chat", maxNewTokens: maxTok)
                if turn.wakeGated {
                    Self.writeJSON(fd: fd, object: ["wake_gated": true, "choices": []])
                    return
                }
                Self.writeJSON(fd: fd, object: [
                    "id": "chatcmpl-\(UUID().uuidString.prefix(8))",
                    "object": "chat.completion",
                    "choices": [
                        [
                            "index": 0,
                            "message": ["role": "assistant", "content": turn.cleanAnswer],
                            "finish_reason": "stop",
                        ]
                    ],
                    "chronos_meta": [
                        "routed_slot_count": turn.routedSlotCount,
                        "zero_gate_active": turn.zeroGateActive,
                        "dual_hidden_call_count": turn.dualHiddenCallCount,
                    ],
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 500, object: ["error": error.localizedDescription])
            }

        case ("POST", "/v1/audio/transcriptions"):
            let samples = JarvisAgentEngine.decodeWavToMono16kFloat32(req.body)
            guard !samples.isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["error": "Empty or malformed RIFF/WAVE audio"])
                return
            }
            do {
                let out = try engine.transcribePCM16k(samples)
                Self.writeJSON(fd: fd, object: [
                    "text": out.text,
                    "language": out.detectedLanguage,
                    "elapsed_ms": out.elapsedMs,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 503, object: ["error": error.localizedDescription])
            }

        case ("POST", "/api/ask_audio"):
            let samples = JarvisAgentEngine.decodeRawFloat32LE(req.body)
            guard !samples.isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["ok": false, "error": "Empty or misaligned float32 PCM payload"])
                return
            }
            do {
                let asrOut = try engine.transcribePCM16k(samples)
                let cleanedText = asrOut.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanedText.isEmpty else {
                    Self.writeJSON(fd: fd, object: [
                        "ok": true,
                        "transcript": "",
                        "answer": "",
                        "routed_slot_count": 0,
                    ])
                    return
                }
                let turn = try engine.ask(cleanedText, bypassWake: true, source: "ptt_audio")
                Self.writeJSON(fd: fd, object: [
                    "ok": true,
                    "transcript": cleanedText,
                    "answer": turn.cleanAnswer,
                    "routed_slot_count": turn.routedSlotCount,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 503, object: ["ok": false, "error": error.localizedDescription])
            }

        case ("POST", "/v1/audio/speech"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let input = (obj["input"] as? String) ?? ""
            let voice = obj["voice"] as? String
            guard !input.isEmpty else {
                Self.writeJSON(fd: fd, status: 400, object: ["error": "Missing 'input'"])
                return
            }
            guard engine.tts != nil else {
                Self.writeJSON(fd: fd, status: 503, object: ["error": "TTS model not loaded"])
                return
            }
            let chunkHdr = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: application/octet-stream\r\n"
                + "Transfer-Encoding: chunked\r\n"
                + "Access-Control-Allow-Origin: *\r\n"
                + "Connection: close\r\n\r\n"
            guard let hdrData = chunkHdr.data(using: .utf8), Self.sendAll(fd: fd, data: hdrData) else { return }
            let turnEpoch = engine.currentEpoch()
            do {
                _ = try engine.synthesizePCM24kInt16(text: input, voice: voice) { pcmChunk in
                    if self.engine.currentEpoch() != turnEpoch { return false }
                    return Self.writeHTTPChunk(fd: fd, payload: pcmChunk)
                }
            } catch {
                fputs("[ChronosJarvisDaemon] /v1/audio/speech stream error: \(error.localizedDescription)\n", stderr)
            }
            if let eof = "0\r\n\r\n".data(using: .utf8) {
                _ = Self.sendAll(fd: fd, data: eof)
            }

        case ("POST", "/v1/voice/turn_stream"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let transcript = (obj["transcript"] as? String) ?? ""
            let maxTok = (obj["max_tokens"] as? NSNumber)?.int32Value
            guard !transcript.isEmpty, engine.tts != nil else {
                Self.writeHTTPResponse(fd: fd, status: 204, statusText: "No Content", body: Data())
                return
            }
            var headersSent = false
            let sendChunkHeadersOnce: () -> Bool = {
                if headersSent { return true }
                let chunkHdr = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                guard let hdrData = chunkHdr.data(using: .utf8), Self.sendAll(fd: fd, data: hdrData) else {
                    return false
                }
                headersSent = true
                return true
            }
            do {
                let turn = try engine.askStreamingSpeech(
                    transcript,
                    bypassWake: false,
                    source: "vpio_bargein",
                    maxNewTokens: maxTok,
                    onSpeechStart: sendChunkHeadersOnce,
                    onAudioChunkInt16: { pcmChunk in
                        if !headersSent && !sendChunkHeadersOnce() { return false }
                        return Self.writeHTTPChunk(fd: fd, payload: pcmChunk)
                    }
                )
                if headersSent {
                    if let eof = "0\r\n\r\n".data(using: .utf8) {
                        _ = Self.sendAll(fd: fd, data: eof)
                    }
                } else if turn.wakeGated || turn.cleanAnswer.isEmpty {
                    Self.writeHTTPResponse(fd: fd, status: 204, statusText: "No Content", body: Data())
                } else {
                    Self.writeHTTPResponse(fd: fd, status: 204, statusText: "No Content", body: Data())
                }
            } catch {
                if headersSent {
                    if let eof = "0\r\n\r\n".data(using: .utf8) {
                        _ = Self.sendAll(fd: fd, data: eof)
                    }
                } else {
                    Self.writeHTTPResponse(fd: fd, status: 500, statusText: "Internal Server Error", body: Data())
                }
            }

        case ("POST", "/api/session/clear"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let clearHist = (obj["clear_history"] as? Bool) ?? true
            engine.clearSessionDialogue(clearUIHistory: clearHist)
            Self.writeJSON(fd: fd, object: ["ok": true])

        case ("POST", "/idle_consolidate"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            let phase = (obj["phase"] as? NSNumber)?.int32Value ?? 2
            do {
                let out = try engine.idleConsolidate(phaseLevel: phase)
                Self.writeJSON(fd: fd, object: [
                    "ok": true,
                    "phase_level": out.phaseLevel,
                    "reinterpreted_cold_count": out.reinterpretedColdCount,
                    "consolidated_slot_count": out.consolidatedSlotCount,
                    "synced_gen": engine.syncedGen,
                ])
            } catch {
                Self.writeJSON(fd: fd, status: 500, object: ["ok": false, "error": error.localizedDescription])
            }

        default:
            Self.writeJSON(fd: fd, status: 404, object: ["ok": false, "error": "Not found: \(req.method) \(req.path)"])
        }
    }
}
