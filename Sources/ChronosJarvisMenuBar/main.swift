import AVFoundation
import Cocoa
import Carbon
import Foundation
import QuartzCore

final class PttCaptureCoordinator {
    enum ReleaseOutcome { case ignored, shortTap, submitted([Float]), engagedTooShort }
    private var activePressID: UInt64 = 0
    private var nextPressID: UInt64 = UInt64(max(1.0, (Date().timeIntervalSince1970 - 1_700_000_000.0) * 1000.0)) * 64
    private(set) var isEngaged = false
    private let minSubmitSamples: Int
    private let onStartCapture: () -> Bool, onStopCapture: () -> [Float]

    init(minSubmitSamples: Int = 2400, onStartCapture: @escaping () -> Bool, onStopCapture: @escaping () -> [Float]) {
        self.minSubmitSamples = minSubmitSamples; self.onStartCapture = onStartCapture; self.onStopCapture = onStopCapture
    }
    @discardableResult
    func beginPress() -> UInt64? {
        guard activePressID == 0 else { return nil }
        nextPressID &+= 1; activePressID = nextPressID; isEngaged = false; return activePressID
    }
    func engageIfCurrent(pressID: UInt64) -> Bool {
        guard activePressID == pressID, !isEngaged else { return false }
        guard onStartCapture() else { activePressID = 0; return false }
        isEngaged = true; return true
    }
    func endRelease() -> ReleaseOutcome {
        guard activePressID != 0 else { return .ignored }
        activePressID = 0
        guard isEngaged else { return .shortTap }
        isEngaged = false
        let pcm = onStopCapture()
        return pcm.count >= minSubmitSamples ? .submitted(pcm) : .engagedTooShort
    }
}

final class NativeMacPttRecorder {
    private let lock = NSLock()
    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var meterTicks: Int = 0
    private var tempURL: URL?
    var onRmsUpdate: ((Double) -> Void)?
    var onHoldHeartbeat: (() -> Void)?

    static func readCafFloat32Samples(url: URL, maxFrames: Int = 16000 * 30) -> [Float] {
        guard let af = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { return [] }
        let target = min(Int(af.length), maxFrames)
        guard target > 0, let buf = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: 4096) else { return [] }
        var out: [Float] = []; out.reserveCapacity(target)
        while out.count < target {
            let rem = AVAudioFrameCount(min(4096, target - out.count))
            guard (try? af.read(into: buf, frameCount: rem)) != nil, buf.frameLength > 0, let ch0 = buf.floatChannelData?[0] else { break }
            out.append(contentsOf: UnsafeBufferPointer(start: ch0, count: Int(buf.frameLength)))
        }
        return out
    }

    func start() -> Bool {
        lock.lock()
        if recorder != nil { lock.unlock(); return true }
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("v9_ptt_\(ProcessInfo.processInfo.processIdentifier)_\(UUID().uuidString).caf")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        guard let rec = try? AVAudioRecorder(url: url, settings: settings), rec.prepareToRecord(), rec.record(forDuration: 30.0) else {
            try? FileManager.default.removeItem(at: url); lock.unlock(); return false
        }
        rec.isMeteringEnabled = true; self.recorder = rec; self.tempURL = url; self.meterTicks = 0
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.meterTimer?.invalidate()
            self?.meterTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.lock.lock()
                guard let r = self.recorder, r.isRecording else { self.lock.unlock(); return }
                r.updateMeters()
                let db = Double(r.averagePower(forChannel: 0))
                self.meterTicks += 1
                let needHb = (self.meterTicks % 60 == 0)
                self.lock.unlock()
                self.onRmsUpdate?(db > -80.0 ? pow(10.0, db / 20.0) : 0.0)
                if needHb { self.onHoldHeartbeat?() }
            }
        }
        return true
    }

    func stopAndDrain() -> [Float] {
        lock.lock()
        let rec = recorder; recorder = nil; let url = tempURL; tempURL = nil
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.meterTimer?.invalidate(); self?.meterTimer = nil }
        rec?.stop()
        guard let url = url else { return [] }
        defer { try? FileManager.default.removeItem(at: url) }
        return Self.readCafFloat32Samples(url: url)
    }
}

final class NativePcm24kStreamPlayer {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000.0, channels: 1, interleaved: false)!
    private var attached = false

    func enqueueInt16LE(_ pcmData: Data) {
        let sampleCount = pcmData.count / 2
        guard sampleCount > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(sampleCount)
        pcmData.withUnsafeBytes { rawBuf in
            guard let src = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<sampleCount {
                let lo = UInt16(src[i * 2])
                let hi = UInt16(src[i * 2 + 1]) << 8
                let s16 = Int16(bitPattern: lo | hi)
                dst[i] = Float(s16) / 32768.0
            }
        }
        lock.lock()
        defer { lock.unlock() }
        if !attached {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            attached = true
        }
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.scheduleBuffer(buf, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    func stopImmediately() {
        lock.lock()
        defer { lock.unlock() }
        if attached && playerNode.isPlaying {
            playerNode.stop()
        }
    }
}

final class MenuBarSSEStreamTask: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var sseBuffer = ""
    private let onEvent: ([String: Any]) -> Void
    private let onFinish: () -> Void

    init(request: URLRequest, onEvent: @escaping ([String: Any]) -> Void, onFinish: @escaping () -> Void) {
        self.onEvent = onEvent
        self.onFinish = onFinish
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 45.0
        cfg.timeoutIntervalForResource = 120.0
        let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = sess
        let task = sess.dataTask(with: request)
        self.dataTask = task
        task.resume()
    }

    func cancel() {
        dataTask?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        sseBuffer += chunk
        while let sep = sseBuffer.range(of: "\n\n") {
            let block = String(sseBuffer[..<sep.lowerBound])
            sseBuffer.removeSubrange(..<sep.upperBound)
            for line in block.split(separator: "\n") {
                guard line.hasPrefix("data:") else { continue }
                let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if let d = jsonText.data(using: .utf8),
                   let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    onEvent(obj)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        onFinish()
    }
}

private enum V9Palette {
    static let cyan   = NSColor(srgbRed: 0x3B/255.0, green: 0xC9/255.0, blue: 0xF0/255.0, alpha: 1.0)
    static let purple = NSColor(srgbRed: 0x9B/255.0, green: 0x8C/255.0, blue: 0xFF/255.0, alpha: 1.0)
    static let warm   = NSColor(srgbRed: 0xFF/255.0, green: 0xD9/255.0, blue: 0xA8/255.0, alpha: 1.0)
    static let amber  = NSColor(srgbRed: 0xF5/255.0, green: 0xA5/255.0, blue: 0x24/255.0, alpha: 1.0)
    static let red    = NSColor(srgbRed: 0xF2/255.0, green: 0x54/255.0, blue: 0x5B/255.0, alpha: 1.0)
    static let slate  = NSColor(srgbRed: 0x94/255.0, green: 0xA3/255.0, blue: 0xB8/255.0, alpha: 1.0)
}

private func rmsToNormDB(_ rms: Double) -> CGFloat {
    CGFloat(min(max((20.0 * log10(max(rms, 1e-4)) + 55.0) / 45.0, 0.0), 1.0))
}

private func stepEnvelope(current: CGFloat, target: CGFloat, dt: CGFloat, attack: CGFloat, release: CGFloat) -> CGFloat {
    let tau = (target > current) ? max(attack, 0.005) : max(release, 0.005)
    let alpha = 1.0 - exp(-min(max(dt, 0.001), 0.25) / tau)
    return min(max(current + (target - current) * alpha, 0.0), 1.0)
}

final class JarvisCompanionPanel: NSPanel {
    var allowKeyInput: Bool = false
    override var canBecomeKey: Bool { allowKeyInput }
    override var canBecomeMain: Bool { false }
}

final class SonicOrbView: NSView {
    private let glowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private var currentColor: NSColor = V9Palette.cyan
    private var currentScale: CGFloat = 1.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        glowLayer.fillColor = V9Palette.cyan.withAlphaComponent(0.24).cgColor
        coreLayer.fillColor = V9Palette.cyan.cgColor
        layer?.addSublayer(glowLayer)
        layer?.addSublayer(coreLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(color: NSColor, scale: CGFloat) {
        currentColor = color
        currentScale = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cx = bounds.midX, cy = bounds.midY
        let rCore = 13.0 * scale, rGlow = rCore + 6.0
        glowLayer.path = CGPath(ellipseIn: CGRect(x: cx - rGlow, y: cy - rGlow, width: rGlow * 2, height: rGlow * 2), transform: nil)
        coreLayer.path = CGPath(ellipseIn: CGRect(x: cx - rCore, y: cy - rCore, width: rCore * 2, height: rCore * 2), transform: nil)
        glowLayer.fillColor = color.withAlphaComponent(0.24).cgColor
        coreLayer.fillColor = color.withAlphaComponent(0.95).cgColor
        CATransaction.commit()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cx = bounds.midX, cy = bounds.midY
        let rCore = 13.0 * currentScale, rGlow = rCore + 6.0
        ctx.setFillColor(currentColor.withAlphaComponent(0.26).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - rGlow, y: cy - rGlow, width: rGlow * 2, height: rGlow * 2))
        ctx.setFillColor(currentColor.withAlphaComponent(0.95).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - rCore, y: cy - rCore, width: rCore * 2, height: rCore * 2))
    }
}

final class ScreenEdgeGlowController {
    private let window: NSWindow
    private let glowShadowLayer = CAShapeLayer()
    private let staticBorderLayer = CAShapeLayer()
    private let conicContainer = CALayer()
    private let conicLayer = CAGradientLayer()
    private let conicMaskLayer = CAShapeLayer()
    private var lastStaticKey: String = ""
    private var lastGeomKey: String = ""

    init() {
        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = NSWindow(contentRect: screenFrame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let root = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))
        root.wantsLayer = true

        glowShadowLayer.fillColor = nil
        glowShadowLayer.strokeColor = nil
        glowShadowLayer.shadowOffset = .zero

        staticBorderLayer.fillColor = nil
        staticBorderLayer.lineJoin = .round

        conicLayer.type = .conic
        conicLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        conicLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        let cCyan    = NSColor(srgbRed: 0x3B/255.0, green: 0xC9/255.0, blue: 0xF0/255.0, alpha: 1.0).cgColor
        let cBlue    = NSColor(srgbRed: 0x4B/255.0, green: 0x7B/255.0, blue: 0xFF/255.0, alpha: 1.0).cgColor
        let cPurple  = NSColor(srgbRed: 0x9B/255.0, green: 0x6B/255.0, blue: 0xFF/255.0, alpha: 1.0).cgColor
        let cMagenta = NSColor(srgbRed: 0xF4/255.0, green: 0x54/255.0, blue: 0xB8/255.0, alpha: 1.0).cgColor
        let cGold    = NSColor(srgbRed: 0xFF/255.0, green: 0xB8/255.0, blue: 0x6C/255.0, alpha: 1.0).cgColor
        conicLayer.colors = [cCyan, cBlue, cPurple, cMagenta, cGold, cCyan]
        conicLayer.locations = [0.0, 0.20, 0.42, 0.65, 0.84, 1.0]

        conicMaskLayer.fillColor = nil
        conicMaskLayer.strokeColor = NSColor.white.cgColor
        conicMaskLayer.lineJoin = .round
        conicContainer.addSublayer(conicLayer)
        conicContainer.mask = conicMaskLayer
        conicContainer.isHidden = true

        root.layer?.addSublayer(glowShadowLayer)
        root.layer?.addSublayer(staticBorderLayer)
        root.layer?.addSublayer(conicContainer)
        window.contentView = root
    }

    func hide() { window.orderOut(nil); lastStaticKey = ""; lastGeomKey = "" }

    func update(online: Bool, lifecycle: String, status: String, muted: Bool, secret: Bool,
                requireWake: Bool, followupRem: Double, elapsedMs: Int,
                envMic: CGFloat, envSpk: CGFloat, phaseRad: CGFloat) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if !online || lifecycle == "FAILED" || highContrast || ProcessInfo.processInfo.isLowPowerModeEnabled {
            hide(); return
        }
        let mouseLoc = NSEvent.mouseLocation
        guard let scr = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main else { return }
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            let opts = NSApp.currentSystemPresentationOptions
            if opts.contains(.fullScreen) || opts.contains(.autoHideMenuBar) { hide(); return }
        }

        let voicePulse = !secret && !muted && lifecycle != "BOOTING" && (status == "STANDBY" && envMic >= 0.06)
        let isDynamic = !secret && !reduceMotion &&
            (status == "LISTENING" || status == "THINKING" || status == "SPEAKING" || voicePulse)
        var lineWidth: CGFloat = 1.5, color = V9Palette.slate, alpha: CGFloat = 0.14, staticTag = "IDLE_OPEN"
        if secret {
            staticTag = "SECRET"; color = V9Palette.amber; lineWidth = 2.0; alpha = 0.42
        } else if lifecycle == "BOOTING" {
            staticTag = "BOOTING"; color = V9Palette.slate; lineWidth = 1.5; alpha = 0.10
        } else if muted {
            staticTag = "MUTED"; color = V9Palette.slate; lineWidth = 1.0; alpha = 0.08
        } else if status == "LISTENING" || voicePulse {
            staticTag = "DYN_LISTEN"; color = V9Palette.cyan
            lineWidth = 2.6 + (reduceMotion ? 0.8 : 7.4 * envMic)
            alpha = reduceMotion ? 0.34 : (0.40 + 0.54 * envMic)
        } else if status == "THINKING" {
            staticTag = "DYN_THINK"; color = V9Palette.purple
            let calm: CGFloat = (elapsedMs > 5000) ? 0.45 : 1.0
            lineWidth = reduceMotion ? 2.2 : (3.2 + 1.2 * (0.5 + 0.5 * sin(phaseRad * 2.0)))
            alpha = (reduceMotion ? 0.42 : (0.48 + 0.24 * sin(phaseRad))) * calm
        } else if status == "SPEAKING" {
            staticTag = "DYN_SPEAK"; color = V9Palette.warm
            lineWidth = 2.6 + (reduceMotion ? 0.6 : 5.2 * envSpk)
            alpha = reduceMotion ? 0.32 : (0.36 + 0.48 * envSpk)
        } else if status == "OBSERVING" || (requireWake && followupRem > 0.2) {
            staticTag = "OBSERVING"; color = V9Palette.cyan; lineWidth = 2.2; alpha = 0.28
        } else if requireWake {
            staticTag = "WAKE_GATED"; color = V9Palette.slate; lineWidth = 1.5; alpha = 0.12
        }

        let fullKey = "\(Int(scr.frame.origin.x)),\(Int(scr.frame.origin.y)),\(Int(scr.frame.width)),\(Int(scr.frame.height)):\(staticTag)"
        if !isDynamic && window.isVisible && fullKey == lastStaticKey { return }
        lastStaticKey = isDynamic ? "" : fullKey
        if window.frame != scr.frame {
            window.setFrame(scr.frame, display: false)
            window.contentView?.frame = NSRect(origin: .zero, size: scr.frame.size)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = scr.frame.width, h = scr.frame.height
        let boundsRect = NSRect(origin: .zero, size: scr.frame.size)
        let lwQuant = CGFloat(Int((lineWidth * 2.0).rounded())) * 0.5
        let geomKey = "\(Int(w))x\(Int(h)):\(lwQuant):\(isDynamic ? 1 : 0)"
        if geomKey != lastGeomKey {
            lastGeomKey = geomKey
            let inset = max(lwQuant * 0.5, 1.0)
            let rect = boundsRect.insetBy(dx: inset, dy: inset)
            let rPath = CGPath(roundedRect: rect, cornerWidth: 10.0, cornerHeight: 10.0, transform: nil)
            glowShadowLayer.frame = boundsRect
            // Explicit stroked-ring shadowPath eliminates full-screen offscreen Gaussian blur on Retina displays!
            glowShadowLayer.shadowPath = rPath.copy(
                strokingWithWidth: lwQuant + (isDynamic ? 5.0 : 1.5),
                lineCap: .round, lineJoin: .round, miterLimit: 4.0
            )
            staticBorderLayer.frame = boundsRect
            staticBorderLayer.path = rPath
            staticBorderLayer.lineWidth = lwQuant
            conicContainer.frame = boundsRect
            conicMaskLayer.frame = boundsRect
            conicMaskLayer.path = rPath
            conicMaskLayer.lineWidth = lwQuant
            let diag = hypot(w, h) + 32.0
            conicLayer.bounds = CGRect(x: 0, y: 0, width: diag, height: diag)
            conicLayer.position = CGPoint(x: w * 0.5, y: h * 0.5)
        }

        if isDynamic {
            staticBorderLayer.isHidden = true
            conicContainer.isHidden = false
            conicContainer.opacity = Float(min(max(alpha, 0.05), 1.0))
            conicLayer.setAffineTransform(CGAffineTransform(rotationAngle: phaseRad))
            glowShadowLayer.shadowColor = color.cgColor
            glowShadowLayer.shadowRadius = 7.0
            glowShadowLayer.shadowOpacity = Float(min(alpha * 0.85, 0.72))
        } else {
            conicContainer.isHidden = true
            staticBorderLayer.isHidden = false
            staticBorderLayer.strokeColor = color.withAlphaComponent(alpha).cgColor
            glowShadowLayer.shadowColor = color.cgColor
            glowShadowLayer.shadowRadius = 2.0
            glowShadowLayer.shadowOpacity = Float(min(alpha * 0.90, 0.55))
        }
        CATransaction.commit()
        if !window.isVisible { window.orderFrontRegardless() }
    }
}

final class JarvisCompanionViewController: NSViewController, NSTextFieldDelegate {
    enum Mode { case capsuleL1a, panelL1b }

    let agentDisplayName: String
    let portNumber: Int
    private(set) var mode: Mode = .panelL1b
    var isPinned: Bool = false

    private let capsuleContainer = NSView()
    let capsuleOrb = SonicOrbView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
    let capsuleHeadline = NSTextField(labelWithString: "在听")
    let capsuleSubtitle = NSTextField(labelWithString: "单击展开迷你面板")
    let capsuleInterruptBtn = NSButton(title: "打断", target: nil, action: nil)

    private let panelStack = NSStackView()
    let showcaseBanner = NSStackView()
    let showcaseLabel = NSTextField(labelWithString: "")
    let fallbackBanner = NSTextField(labelWithString: "芯片加速暂不可用，已切换为普通模式")
    let titleLabel: NSTextField
    let discBtn = NSButton(title: "仅统计", target: nil, action: nil)
    let pinBtn = NSButton(title: "", target: nil, action: nil)
    let panelOrb = SonicOrbView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
    let statusBadge = NSTextField(labelWithString: "正在启动本地助手…")
    let subStatusLabel = NSTextField(labelWithString: "数据不离开本机")
    let qaBox = NSBox()
    let userQLabel = NSTextField(wrappingLabelWithString: "对话内容不在界面显示")
    let replyALabel: NSTextField
    let askField = NSTextField(string: "")
    let sendOrStopBtn = NSButton(title: "发送", target: nil, action: nil)
    let muteBtn = NSButton(title: "监听", target: nil, action: nil)
    let wakeGateBtn = NSButton(title: "唤醒词", target: nil, action: nil)
    let privBtn = NSButton(title: "私密会话", target: nil, action: nil)
    let voicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let metricsLabel = NSTextField(labelWithString: "近期记忆 -- 条 · 历史记录 -- 条")

    var isBusyTurn: Bool = false
    var onExpandToL1b: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onToggleDisclosure: (() -> Void)?
    var onExitShowcaseNow: (() -> Void)?
    var onToggleMute: (() -> Void)?
    var onToggleWakeGate: (() -> Void)?
    var onTogglePrivate: (() -> Void)?
    var onInterrupt: (() -> Void)?
    var onSelectVoice: ((String) -> Void)?
    var onAskText: ((String) -> Void)?
    var onOpenHUD: (() -> Void)?
    var onQuit: (() -> Void)?

    init(agentName: String, port: Int) {
        self.agentDisplayName = agentName
        self.portNumber = port
        self.titleLabel = NSTextField(labelWithString: "\(agentName) · 本地智能体")
        self.replyALabel = NSTextField(wrappingLabelWithString: "只显示统计 · 点右上角按钮可显示对话")
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func addFullRow(_ views: [NSView], spacing: CGFloat = 8, dist: NSStackView.Distribution? = nil, into target: NSStackView? = nil) {
        let row = target ?? NSStackView()
        row.orientation = .horizontal
        row.spacing = spacing
        if let d = dist { row.distribution = d }
        for v in views { row.addArrangedSubview(v) }
        panelStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: panelStack.widthAnchor).isActive = true
    }

    override func loadView() {
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 446))
        root.material = .popover; root.blendingMode = .behindWindow; root.state = .active
        root.wantsLayer = true; root.layer?.cornerRadius = 12.0; root.layer?.masksToBounds = true

        for v: NSView in [capsuleContainer, capsuleOrb, capsuleHeadline, capsuleSubtitle, capsuleInterruptBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        root.addSubview(capsuleContainer)
        capsuleHeadline.font = .systemFont(ofSize: 13.0, weight: .semibold); capsuleHeadline.textColor = .labelColor
        capsuleSubtitle.font = .systemFont(ofSize: 11.5); capsuleSubtitle.textColor = .secondaryLabelColor
        capsuleSubtitle.lineBreakMode = .byTruncatingTail
        capsuleInterruptBtn.bezelStyle = .rounded; capsuleInterruptBtn.target = self; capsuleInterruptBtn.action = #selector(tapInterrupt)
        for v in [capsuleOrb, capsuleHeadline, capsuleSubtitle, capsuleInterruptBtn] { capsuleContainer.addSubview(v) }
        NSLayoutConstraint.activate([
            capsuleContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            capsuleContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            capsuleContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            capsuleContainer.heightAnchor.constraint(equalToConstant: 56),
            capsuleOrb.leadingAnchor.constraint(equalTo: capsuleContainer.leadingAnchor, constant: 4),
            capsuleOrb.centerYAnchor.constraint(equalTo: capsuleContainer.centerYAnchor),
            capsuleOrb.widthAnchor.constraint(equalToConstant: 42),
            capsuleOrb.heightAnchor.constraint(equalToConstant: 42),
            capsuleHeadline.leadingAnchor.constraint(equalTo: capsuleOrb.trailingAnchor, constant: 10),
            capsuleHeadline.trailingAnchor.constraint(lessThanOrEqualTo: capsuleInterruptBtn.leadingAnchor, constant: -8),
            capsuleHeadline.topAnchor.constraint(equalTo: capsuleContainer.topAnchor, constant: 6),
            capsuleSubtitle.leadingAnchor.constraint(equalTo: capsuleOrb.trailingAnchor, constant: 10),
            capsuleSubtitle.trailingAnchor.constraint(lessThanOrEqualTo: capsuleInterruptBtn.leadingAnchor, constant: -8),
            capsuleSubtitle.topAnchor.constraint(equalTo: capsuleHeadline.bottomAnchor, constant: 3),
            capsuleInterruptBtn.trailingAnchor.constraint(equalTo: capsuleContainer.trailingAnchor),
            capsuleInterruptBtn.centerYAnchor.constraint(equalTo: capsuleContainer.centerYAnchor),
        ])
        capsuleContainer.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tapCapsuleExpand)))

        panelStack.orientation = .vertical; panelStack.alignment = .leading; panelStack.spacing = 12
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panelStack)
        NSLayoutConstraint.activate([
            panelStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            panelStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            panelStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
        ])

        showcaseLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        showcaseLabel.textColor = V9Palette.amber
        let exitShowBtn = NSButton(title: "立即退出", target: self, action: #selector(tapExitShowcase))
        exitShowBtn.bezelStyle = .rounded; exitShowBtn.controlSize = .small
        addFullRow([showcaseLabel, NSView(), exitShowBtn], into: showcaseBanner)
        showcaseBanner.isHidden = true

        fallbackBanner.font = .systemFont(ofSize: 11.5, weight: .regular); fallbackBanner.textColor = V9Palette.slate
        fallbackBanner.isHidden = true; panelStack.addArrangedSubview(fallbackBanner)

        titleLabel.font = .systemFont(ofSize: 15.0, weight: .semibold)
        discBtn.bezelStyle = .rounded; discBtn.controlSize = .small; discBtn.imagePosition = .imageLeading
        discBtn.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "仅统计")
        discBtn.target = self; discBtn.action = #selector(tapDisclosure)
        pinBtn.bezelStyle = .rounded; pinBtn.controlSize = .small; pinBtn.imagePosition = .imageOnly
        pinBtn.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "固定面板")
        pinBtn.toolTip = "固定面板"; pinBtn.target = self; pinBtn.action = #selector(tapPin)
        addFullRow([titleLabel, NSView(), discBtn, pinBtn])

        panelOrb.translatesAutoresizingMaskIntoConstraints = false
        panelOrb.widthAnchor.constraint(equalToConstant: 40).isActive = true
        panelOrb.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let stCol = NSStackView(views: [statusBadge, subStatusLabel])
        stCol.orientation = .vertical; stCol.alignment = .leading; stCol.spacing = 3
        statusBadge.font = .monospacedDigitSystemFont(ofSize: 13.0, weight: .medium); statusBadge.textColor = V9Palette.cyan
        subStatusLabel.font = .systemFont(ofSize: 11.5, weight: .regular); subStatusLabel.textColor = .secondaryLabelColor
        let orbRow = NSStackView(views: [panelOrb, stCol]); orbRow.orientation = .horizontal; orbRow.spacing = 10
        panelStack.addArrangedSubview(orbRow)

        qaBox.boxType = .custom; qaBox.cornerRadius = 8.0; qaBox.borderWidth = 1.0
        qaBox.borderColor = .separatorColor; qaBox.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.45)
        let qaStack = NSStackView(views: [userQLabel, replyALabel])
        qaStack.orientation = .vertical; qaStack.alignment = .leading; qaStack.spacing = 6
        qaStack.translatesAutoresizingMaskIntoConstraints = false
        userQLabel.font = .systemFont(ofSize: 11.5, weight: .regular); userQLabel.maximumNumberOfLines = 2; userQLabel.preferredMaxLayoutWidth = 296
        replyALabel.font = .systemFont(ofSize: 13.0, weight: .regular); replyALabel.maximumNumberOfLines = 5; replyALabel.preferredMaxLayoutWidth = 296
        qaBox.contentView = qaStack
        NSLayoutConstraint.activate([
            qaStack.leadingAnchor.constraint(equalTo: qaBox.leadingAnchor, constant: 16),
            qaStack.trailingAnchor.constraint(equalTo: qaBox.trailingAnchor, constant: -16),
            qaStack.topAnchor.constraint(equalTo: qaBox.topAnchor, constant: 12),
            qaStack.bottomAnchor.constraint(equalTo: qaBox.bottomAnchor, constant: -12),
        ])
        panelStack.addArrangedSubview(qaBox); qaBox.widthAnchor.constraint(equalTo: panelStack.widthAnchor).isActive = true

        askField.placeholderString = "问点什么…"; askField.font = .systemFont(ofSize: 13.0, weight: .regular)
        askField.target = self; askField.action = #selector(tapSendOrStop)
        sendOrStopBtn.bezelStyle = .rounded; sendOrStopBtn.font = .systemFont(ofSize: 12.0, weight: .regular)
        sendOrStopBtn.keyEquivalent = "\r"; sendOrStopBtn.target = self; sendOrStopBtn.action = #selector(tapSendOrStop)
        addFullRow([askField, sendOrStopBtn])

        for (b, sel) in [(muteBtn, #selector(tapMute)), (wakeGateBtn, #selector(tapWakeGate)), (privBtn, #selector(tapPrivate))] {
            b.bezelStyle = .rounded; b.imagePosition = .imageLeading
            b.font = .systemFont(ofSize: 12.0, weight: .regular); b.target = self; b.action = sel
        }
        addFullRow([muteBtn, wakeGateBtn, privBtn], dist: .fillEqually)

        let vLbl = NSTextField(labelWithString: "音色"); vLbl.font = .systemFont(ofSize: 11.5, weight: .regular)
        voicePopup.controlSize = .small; voicePopup.addItems(withTitles: ["serena", "vivian", "eric", "ryan"])
        voicePopup.target = self; voicePopup.action = #selector(tapVoice)
        metricsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular); metricsLabel.textColor = .secondaryLabelColor
        addFullRow([vLbl, voicePopup, NSView(), metricsLabel])

        let hudBtn = NSButton(title: "完整面板 ↗", target: self, action: #selector(tapHUD))
        hudBtn.bezelStyle = .rounded; hudBtn.controlSize = .small
        let quitBtn = NSButton(title: "退出 \(agentDisplayName)", target: self, action: #selector(tapQuit))
        quitBtn.bezelStyle = .rounded; quitBtn.controlSize = .small
        addFullRow([hudBtn, NSView(), quitBtn])

        self.view = root
        setMode(.panelL1b)
    }

    func setMode(_ next: Mode) {
        mode = next
        capsuleContainer.isHidden = (next != .capsuleL1a)
        panelStack.isHidden = (next != .panelL1b)
    }

    @objc private func tapCapsuleExpand() { onExpandToL1b?() }
    @objc private func tapPin() { onTogglePin?() }
    @objc private func tapDisclosure() { onToggleDisclosure?() }
    @objc private func tapExitShowcase() { onExitShowcaseNow?() }
    @objc private func tapMute() { onToggleMute?() }
    @objc private func tapWakeGate() { onToggleWakeGate?() }
    @objc private func tapPrivate() { onTogglePrivate?() }
    @objc private func tapInterrupt() { onInterrupt?() }
    @objc private func tapSendOrStop() {
        if isBusyTurn { onInterrupt?(); return }
        let q = askField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        askField.stringValue = ""; onAskText?(q)
    }
    @objc private func tapVoice() { if let v = voicePopup.selectedItem?.title { onSelectVoice?(v) } }
    @objc private func tapHUD() { onOpenHUD?() }
    @objc private func tapQuit() { onQuit?() }
}

private var gHotKeyDelegateRef: UnsafeMutableRawPointer?

private func carbonHotKeyHandler(nextHandler: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event = event, let userData = userData else { return OSStatus(eventNotHandledErr) }
    let delegate = Unmanaged<JarvisAppDelegate>.fromOpaque(userData).takeUnretainedValue()
    let kind = GetEventKind(event)
    if kind == UInt32(kEventHotKeyPressed) { DispatchQueue.main.async { delegate.handleHotKeyDown() }; return noErr }
    if kind == UInt32(kEventHotKeyReleased) { DispatchQueue.main.async { delegate.handleHotKeyUp() }; return noErr }
    return OSStatus(eventNotHandledErr)
}

final class JarvisAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private let panel: JarvisCompanionPanel
    private let vc: JarvisCompanionViewController
    private let edgeGlow = ScreenEdgeGlowController()

    private let agentName: String
    private let agentHome: String
    private let stateDirPath: String
    private let modelPath: String
    private let vlmModelPath: String
    private let ttsModelPath: String
    private let asrModelPath: String
    private let cacheDirPath: String
    private let speaker: String
    private let toolCallFormat: String
    private let nativeBinPath: String
    private let preferPythonVoice: Bool
    private let pythonBin: String
    private let hubURL: String
    private let initialDisclosureMode: String
    private let port: Int

    private var brainProc: Process?
    private var bargeinProc: Process?
    private var statusTimer: Timer?
    private var animTimer: Timer?
    private var supTimer: Timer?
    private var hotKeyHoldTimer: Timer?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?

    private var isMuted = false, requireWakeWord = false, privateSession = false
    private var disclosureMode = "METRICS_ONLY", currentStatus = "STANDBY", currentLifecycle = "BOOTING"
    private var lastSecretRedacted = 0, activeElapsedMs = 0
    private var followupRem = 0.0, rawMicRms = 0.0, rawSpkRms = 0.0
    private var envMic: CGFloat = 0.0, envSpk: CGFloat = 0.0, phaseRad: CGFloat = 0.0
    private var brainOnline = false, shuttingDown = false, hotKeyPttEngaged = false, activePttSeq = 0
    private let pttOwnerID = "macos_menubar-\(UUID().uuidString.prefix(8).lowercased())"
    private var lastIconSym = ""
    private var lastIconUpd: TimeInterval = 0, lastLevelsReqAt: TimeInterval = 0
    private var l1aStandbySince: Date?
    private let pcmPlayer = NativePcm24kStreamPlayer()
    private var activeSSETask: MenuBarSSEStreamTask?
    private var isMenuStreamingTurn = false
    private var streamedQuestionText = ""
    private var streamedReplyPartial = ""
    private let pttRecorder = NativeMacPttRecorder()
    private lazy var pttCoord = PttCaptureCoordinator(
        minSubmitSamples: 2400,
        onStartCapture: { [weak self] in self?.pttRecorder.start() ?? false },
        onStopCapture: { [weak self] in self?.pttRecorder.stopAndDrain() ?? [] }
    )

    static func remapNonTccModelPath(_ rawPath: String, home: String, pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String {
        let expanded = rawPath.replacingOccurrences(of: "~", with: home)
        if expanded.hasPrefix("\(home)/Documents/mlx-community/") {
            let nonTcc = "\(home)/.chronos_models/\(expanded.dropFirst("\(home)/Documents/mlx-community/".count))"
            return pathExists(nonTcc) ? nonTcc : expanded
        }
        return expanded
    }

    static func parseStrictToolCallFormat(envVal: String?, infoVal: Any?) -> String {
        let raw = envVal ?? (infoVal as? String) ?? ""
        switch raw {
        case "json", "action_json", "xml", "native_xml":
            return raw
        default:
            return ""
        }
    }

    static func buildNativeAgentLaunchArgs(
        port: Int, agentName: String, modelPath: String, disclosureMode: String,
        agentHome: String, hubURL: String, mirrorURL: String,
        ttsModelPath: String, asrModelPath: String, speaker: String,
        toolCallFormat: String, cacheDirPath: String = "", vlmModelPath: String = "",
        stateDirPath: String = ""
    ) -> [String] {
        let resolvedStateDir = stateDirPath.isEmpty ? "\(agentHome)/state_sync" : stateDirPath
        var args = ["--daemon", "--port", "\(port)", "--agent-name", agentName, "--model", modelPath,
                    "--disclosure-mode", disclosureMode,
                    "--state-dir", resolvedStateDir, "--hud-html", "\(agentHome)/jarvis_hud.html"]
        if !cacheDirPath.isEmpty { args += ["--cache-dir", cacheDirPath] }
        if !vlmModelPath.isEmpty { args += ["--vlm-model", vlmModelPath] }
        if !ttsModelPath.isEmpty { args += ["--tts-model", ttsModelPath] }
        if !asrModelPath.isEmpty { args += ["--asr-model", asrModelPath] }
        if !speaker.isEmpty { args += ["--speaker", speaker] }
        if !toolCallFormat.isEmpty { args += ["--tool-call-format", toolCallFormat] }
        if !hubURL.isEmpty { args += ["--hub-url", hubURL] }
        if !mirrorURL.isEmpty { args += ["--hc-mirror-url", mirrorURL] }
        return args
    }

    private let captureSnapshotPath: String?

    override init() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--capture-mini-panel-png"), idx + 1 < args.count {
            self.captureSnapshotPath = args[idx + 1]
        } else {
            self.captureSnapshotPath = nil
        }
        let env = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary ?? [:]
        let home = NSHomeDirectory()
        self.agentName = env["V9_AGENT_NAME"] ?? (info["V9AgentName"] as? String) ?? "贾维斯"
        let rawCwd = FileManager.default.currentDirectoryPath
        let defHome = (rawCwd == "/" || rawCwd.isEmpty)
            ? "\(home)/Library/Application Support/ChronosJarvis"
            : rawCwd
        self.agentHome = env["JARVIS_AGENT_HOME"]
            ?? (info["V9AgentHome"] as? String)?.replacingOccurrences(of: "~", with: home) ?? defHome
        let rawStateDir = env["JARVIS_STATE_DIR"] ?? env["V9_STATE_DIR"] ?? (info["V9StateDir"] as? String) ?? ""
        self.stateDirPath = rawStateDir.isEmpty ? "" : rawStateDir.replacingOccurrences(of: "~", with: home)
        let rawModel = env["JARVIS_MODEL"]
            ?? env["V9_MODEL_PATH"]
            ?? (info["V9ModelPath"] as? String)
            ?? "AtomGradient/Qwen3.5-Chronos-0.8B-4bit"
        self.modelPath = Self.remapNonTccModelPath(rawModel, home: home)
        let rawVlm = env["JARVIS_VLM_MODEL"] ?? env["V9_VLM_MODEL_PATH"] ?? (info["V9VlmModelPath"] as? String) ?? ""
        self.vlmModelPath = rawVlm.isEmpty ? "" : Self.remapNonTccModelPath(rawVlm, home: home)
        let rawTts = env["JARVIS_TTS_MODEL"] ?? env["V9_TTS_MODEL_PATH"] ?? (info["V9TtsModelPath"] as? String) ?? ""
        self.ttsModelPath = rawTts.isEmpty ? "" : Self.remapNonTccModelPath(rawTts, home: home)
        let rawAsr = env["JARVIS_ASR_MODEL"] ?? env["V9_ASR_MODEL_PATH"] ?? (info["V9AsrModelPath"] as? String) ?? ""
        self.asrModelPath = rawAsr.isEmpty ? "" : Self.remapNonTccModelPath(rawAsr, home: home)
        let rawCache = env["JARVIS_CACHE_DIR"] ?? (info["V9CacheDir"] as? String) ?? ""
        self.cacheDirPath = rawCache.isEmpty ? "" : rawCache.replacingOccurrences(of: "~", with: home)
        self.speaker = env["JARVIS_SPEAKER"] ?? env["V9_SPEAKER"] ?? (info["V9Speaker"] as? String) ?? "serena"
        self.toolCallFormat = Self.parseStrictToolCallFormat(envVal: env["V9_TOOL_CALL_FORMAT"], infoVal: info["V9ToolCallFormat"])
        self.nativeBinPath = env["JARVIS_DAEMON_BIN"]
            ?? env["V9_NATIVE_BIN"]
            ?? (info["V9NativeBin"] as? String)?.replacingOccurrences(of: "~", with: home)
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/chronos-jarvis-daemon").path
        self.preferPythonVoice = (env["JARVIS_PREFER_PYTHON"] ?? env["V9_PREFER_PYTHON_VOICE"] ?? (info["V9PreferPythonVoice"] as? String) ?? "0") == "1"
        self.pythonBin = env["JARVIS_PYTHON_BIN"] ?? "/usr/bin/env"
        self.hubURL = env["JARVIS_HUB_URL"] ?? (info["V9HubURL"] as? String) ?? ""
        self.initialDisclosureMode = env["V9_TELEMETRY_DISCLOSURE"] ?? (info["V9DisclosureMode"] as? String) ?? "METRICS_ONLY"
        self.port = Int(env["V9_PORT"] ?? (info["V9Port"] as? String) ?? "") ?? 8098

        self.vc = JarvisCompanionViewController(agentName: self.agentName, port: self.port)
        self.panel = JarvisCompanionPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 446),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.panel.isOpaque = false; self.panel.backgroundColor = .clear; self.panel.hasShadow = true
        self.panel.level = .popUpMenu
        self.panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.panel.contentViewController = self.vc
        super.init()
        self.panel.delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(force: true)
        if let btn = statusItem.button {
            btn.target = self; btn.action = #selector(onStatusItemClick(_:)); btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        vc.onExpandToL1b = { [weak self] in self?.showPanel(mode: .panelL1b, focusInput: true) }
        vc.onTogglePin = { [weak self] in
            guard let self = self else { return }
            self.vc.isPinned.toggle()
            self.vc.pinBtn.image = NSImage(systemSymbolName: self.vc.isPinned ? "pin.fill" : "pin", accessibilityDescription: "固定面板")
            self.vc.pinBtn.contentTintColor = self.vc.isPinned ? V9Palette.cyan : .secondaryLabelColor
        }
        vc.onToggleDisclosure = { [weak self] in
            guard let self = self else { return }
            let next: String = (self.disclosureMode == "METRICS_ONLY")
                ? "PUBLIC_TEXT_PRIVATE_BADGE"
                : ((self.disclosureMode == "PUBLIC_TEXT_PRIVATE_BADGE") ? "LAB_SHOWCASE" : "METRICS_ONLY")
            self.postJSON(path: "/api/config", body: ["disclosure_mode": next, "disclosure_ttl_s": 1800])
        }
        vc.onExitShowcaseNow = { [weak self] in self?.postJSON(path: "/api/config", body: ["disclosure_mode": "METRICS_ONLY"]) }
        vc.onAskText = { [weak self] q in self?.startStreamingAsk(queryText: q, speak: true, source: "menubar_text") }
        vc.onToggleMute = { [weak self] in guard let s = self else { return }; s.postJSON(path: "/api/config", body: ["mic_muted": !s.isMuted]) }
        vc.onToggleWakeGate = { [weak self] in guard let s = self else { return }; s.postJSON(path: "/api/config", body: ["require_wake_word": !s.requireWakeWord]) }
        vc.onTogglePrivate = { [weak self] in guard let s = self else { return }; s.postJSON(path: "/api/config", body: ["private_session": !s.privateSession]) }
        vc.onInterrupt = { [weak self] in self?.interruptActiveTurn() }
        vc.onSelectVoice = { [weak self] spk in self?.postJSON(path: "/api/config", body: ["speaker": spk]) }
        vc.onOpenHUD = { [weak self] in
            guard let self = self else { return }
            if !self.vc.isPinned { self.panel.orderOut(nil) }
            if let u = URL(string: "http://127.0.0.1:\(self.port)/") { NSWorkspace.shared.open(u) }
        }
        vc.onQuit = { [weak self] in self?.shuttingDown = true; NSApp.terminate(nil) }
        pttRecorder.onRmsUpdate = { [weak self] rms in DispatchQueue.main.async { self?.rawMicRms = rms } }
        pttRecorder.onHoldHeartbeat = { [weak self] in
            guard let self = self, self.hotKeyPttEngaged, self.activePttSeq > 0 else { return }
            self.postJSON(path: "/api/audio_meter", body: ["owner": self.pttOwnerID, "session_seq": self.activePttSeq, "ptt_hold": true, "recording": true])
        }

        if let snapPath = captureSnapshotPath {
            panel.appearance = NSAppearance(named: .darkAqua)
            vc.isPinned = true
            vc.pinBtn.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "固定面板")
            vc.pinBtn.contentTintColor = V9Palette.cyan
            showPanel(mode: .panelL1b, focusInput: false)
            pollBrainStatus()
            statusTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.pollBrainStatus() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self = self else { exit(1) }
                let ok = self.exportMiniPanelSnapshotPNG(to: snapPath)
                exit(ok ? 0 : 2)
            }
            return
        }

        registerCarbonGlobalHotKey()
        let micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
        if micAuth == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.superviseChildren() }
            }
        } else {
            superviseChildren()
        }
        pollBrainStatus()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in self?.pollBrainStatus() }
        supTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in self?.superviseChildren() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        shuttingDown = true
        hotKeyHoldTimer?.invalidate(); _ = pttRecorder.stopAndDrain()
        statusTimer?.invalidate(); animTimer?.invalidate(); supTimer?.invalidate()
        if let hk = hotKeyRef { UnregisterEventHotKey(hk) }
        if let hh = hotKeyHandlerRef { RemoveEventHandler(hh) }
        if let p = bargeinProc, p.isRunning { p.terminate() }
        if let p = brainProc, p.isRunning { p.terminate() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible && vc.mode == .panelL1b && !vc.isPinned { panel.orderOut(nil); syncAnimTimer() }
    }

    private func registerCarbonGlobalHotKey() {
        gHotKeyDelegateRef = Unmanaged.passUnretained(self).toOpaque()
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let hStatus = InstallEventHandler(GetApplicationEventTarget(), carbonHotKeyHandler, 2, &specs, gHotKeyDelegateRef, &hotKeyHandlerRef)
        if hStatus != noErr {
            fputs("[JarvisMenuBar] InstallEventHandler failed: \(hStatus)\n", stderr)
            return
        }
        let hkID = EventHotKeyID(signature: OSType(0x5639484B), id: 1)
        let rStatus = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), hkID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if rStatus != noErr {
            fputs("[JarvisMenuBar] RegisterEventHotKey failed: \(rStatus)\n", stderr)
        }
    }

    func handleHotKeyDown() {
        guard !isMuted, let pressID = pttCoord.beginPress() else { return }
        hotKeyHoldTimer?.invalidate()
        hotKeyHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self = self, self.pttCoord.engageIfCurrent(pressID: pressID) else { return }
            self.hotKeyPttEngaged = true; self.activePttSeq = Int(pressID)
            self.interruptActiveTurn()
            self.postJSON(path: "/api/audio_meter", body: ["owner": self.pttOwnerID, "session_seq": self.activePttSeq, "ptt_hold": true, "recording": true])
            self.showPanel(mode: .capsuleL1a, focusInput: false)
        }
    }

    func handleHotKeyUp() {
        hotKeyHoldTimer?.invalidate(); hotKeyHoldTimer = nil
        switch pttCoord.endRelease() {
        case .ignored:
            return
        case .submitted(let pcm):
            let seq = activePttSeq; hotKeyPttEngaged = false; activePttSeq = 0
            postJSON(path: "/api/audio_meter", body: ["owner": pttOwnerID, "session_seq": seq, "ptt_hold": false, "recording": false, "release": true])
            submitPttAudio16k(pcm)
            return
        case .engagedTooShort:
            let seq = activePttSeq; hotKeyPttEngaged = false; activePttSeq = 0
            postJSON(path: "/api/audio_meter", body: ["owner": pttOwnerID, "session_seq": seq, "ptt_hold": false, "recording": false, "release": true])
            return
        case .shortTap:
            hotKeyPttEngaged = false
            if isMenuStreamingTurn || currentStatus == "THINKING" || currentStatus == "SPEAKING" { interruptActiveTurn() }
            else if panel.isVisible && vc.mode == .panelL1b { panel.orderOut(nil); syncAnimTimer() }
            else { showPanel(mode: .panelL1b, focusInput: true) }
        }
    }

    private func interruptActiveTurn() {
        activeSSETask?.cancel()
        activeSSETask = nil
        isMenuStreamingTurn = false
        streamedReplyPartial = ""
        pcmPlayer.stopImmediately()
        postJSON(path: "/v1/audio/interrupt", body: [:])
    }

    private func startStreamingAsk(queryText: String, speak: Bool, source: String) {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let u = URL(string: "http://127.0.0.1:\(port)/v1/ask_stream") else { return }
        activeSSETask?.cancel()
        pcmPlayer.stopImmediately()

        isMenuStreamingTurn = true
        streamedQuestionText = trimmed
        streamedReplyPartial = ""
        if disclosureMode != "METRICS_ONLY" && !privateSession && lastSecretRedacted == 0 {
            vc.userQLabel.isHidden = false
            vc.userQLabel.stringValue = "问：\(trimmed)"
            vc.userQLabel.textColor = .secondaryLabelColor
            vc.replyALabel.stringValue = "…"
            vc.replyALabel.textColor = .labelColor
            vc.capsuleSubtitle.stringValue = "正在思考…"
        }
        vc.isBusyTurn = true
        vc.sendOrStopBtn.title = "打断"
        vc.capsuleInterruptBtn.isHidden = false

        let body: [String: Any] = [
            "text": trimmed,
            "speak": speak,
            "stream_audio": speak,
            "bypass_wake": true,
            "max_tokens": 220,
            "source": source,
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload

        var taskBox: MenuBarSSEStreamTask? = nil
        let streamTask = MenuBarSSEStreamTask(
            request: req,
            onEvent: { [weak self] ev in
                guard let self = self else { return }
                let evType = (ev["type"] as? String) ?? ""
                if evType == "audio",
                   let b64 = ev["pcm_s16le_b64"] as? String,
                   let pcmData = Data(base64Encoded: b64) {
                    self.pcmPlayer.enqueueInt16LE(pcmData)
                } else if evType == "delta" || evType == "done" {
                    let nextText = (ev["partial"] as? String) ?? (ev["answer"] as? String) ?? ""
                    DispatchQueue.main.async {
                        guard self.isMenuStreamingTurn else { return }
                        if !nextText.isEmpty {
                            self.streamedReplyPartial = nextText
                            if self.disclosureMode != "METRICS_ONLY" && !self.privateSession && self.lastSecretRedacted == 0 {
                                self.vc.userQLabel.isHidden = false
                                self.vc.userQLabel.stringValue = "问：\(self.streamedQuestionText)"
                                self.vc.replyALabel.stringValue = "答：\(nextText)"
                                self.vc.replyALabel.textColor = .labelColor
                                self.vc.capsuleSubtitle.stringValue = nextText
                            }
                        }
                    }
                }
            },
            onFinish: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.activeSSETask === taskBox {
                        self.activeSSETask = nil
                        self.isMenuStreamingTurn = false
                    }
                    self.pollBrainStatus()
                }
            }
        )
        taskBox = streamTask
        activeSSETask = streamTask
    }

    private static func encodeMono16kWav(_ samples: [Float]) -> Data {
        var wav = Data(capacity: 44 + samples.count * 2)
        let dataBytes = UInt32(samples.count * 2)
        let riffBytes = UInt32(36) + dataBytes
        func putASCII(_ s: String) { wav.append(contentsOf: s.utf8) }
        func putU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }
        func putU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }
        putASCII("RIFF"); putU32(riffBytes); putASCII("WAVEfmt ")
        putU32(16); putU16(1); putU16(1); putU32(16000); putU32(32000); putU16(2); putU16(16)
        putASCII("data"); putU32(dataBytes)
        for f in samples {
            let clamped = max(-1.0, min(1.0, f.isFinite ? f : 0.0))
            var s16 = Int16((clamped * 32767.0).rounded()).littleEndian
            withUnsafeBytes(of: &s16) { wav.append(contentsOf: $0) }
        }
        return wav
    }

    private func submitPttAudio16k(_ samples: [Float]) {
        guard !samples.isEmpty, let u = URL(string: "http://127.0.0.1:\(port)/v1/audio/transcriptions") else { return }
        var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 20.0
        req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.encodeMono16kWav(samples)
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            if let err = err {
                fputs("[JarvisMenuBar] POST /v1/audio/transcriptions error: \(err.localizedDescription)\n", stderr)
                return
            }
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                DispatchQueue.main.async { self.pollBrainStatus() }
                return
            }
            DispatchQueue.main.async {
                self.startStreamingAsk(queryText: text, speak: true, source: "ptt_audio")
            }
        }.resume()
    }

    @objc private func onStatusItemClick(_ sender: AnyObject?) {
        if let ev = NSApp.currentEvent, ev.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "打开迷你面板 (⌃⌥Space)", action: #selector(menuOpenL1b), keyEquivalent: "")
            menu.addItem(withTitle: "打开完整控制面板", action: #selector(menuOpenL2), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: isMuted ? "恢复麦克风监听" : "暂停麦克风监听", action: #selector(menuToggleMute), keyEquivalent: "")
            let stepTitle = (disclosureMode == "METRICS_ONLY")
                ? "对话显示方式 → 显示对话"
                : ((disclosureMode == "PUBLIC_TEXT_PRIVATE_BADGE") ? "对话显示方式 → 完整显示（30 分钟）" : "对话显示方式 → 只显示统计")
            menu.addItem(withTitle: stepTitle, action: #selector(menuToggleShow), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 \(agentName)", action: #selector(menuQuit), keyEquivalent: "q")
            statusItem.menu = menu; statusItem.button?.performClick(nil); statusItem.menu = nil
            return
        }
        if panel.isVisible && vc.mode == .panelL1b { panel.orderOut(nil); syncAnimTimer() }
        else { showPanel(mode: .panelL1b, focusInput: true) }
    }

    @objc private func menuOpenL1b() { showPanel(mode: .panelL1b, focusInput: true) }
    @objc private func menuOpenL2() { if let u = URL(string: "http://127.0.0.1:\(port)/") { NSWorkspace.shared.open(u) } }
    @objc private func menuToggleMute() { postJSON(path: "/api/config", body: ["mic_muted": !isMuted]) }
    @objc private func menuToggleShow() {
        let next = (disclosureMode == "METRICS_ONLY")
            ? "PUBLIC_TEXT_PRIVATE_BADGE"
            : ((disclosureMode == "PUBLIC_TEXT_PRIVATE_BADGE") ? "LAB_SHOWCASE" : "METRICS_ONLY")
        postJSON(path: "/api/config", body: ["disclosure_mode": next, "disclosure_ttl_s": 1800])
    }
    @objc private func menuQuit() { shuttingDown = true; NSApp.terminate(nil) }

    private func showPanel(mode: JarvisCompanionViewController.Mode, focusInput: Bool) {
        vc.setMode(mode)
        let sz = (mode == .capsuleL1a) ? NSSize(width: 360, height: 76) : NSSize(width: 360, height: 446)
        var origin = NSPoint(x: 100, y: 600)
        if let btn = statusItem.button, let bWin = btn.window {
            let r = bWin.convertToScreen(btn.convert(btn.bounds, to: nil))
            let vis = (bWin.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            origin = NSPoint(x: min(max(r.midX - sz.width * 0.5, vis.minX + 8), vis.maxX - sz.width - 8), y: r.minY - sz.height - 6)
        }
        panel.setFrame(NSRect(origin: origin, size: sz), display: true)
        if mode == .capsuleL1a {
            panel.allowKeyInput = false; l1aStandbySince = nil; panel.orderFrontRegardless()
        } else {
            panel.allowKeyInput = true; panel.makeKeyAndOrderFront(nil)
            if focusInput { panel.makeFirstResponder(vc.askField) }
        }
        syncAnimTimer()
    }

    private static let kAnimFps: CGFloat = 18.0

    private func syncAnimTimer() {
        let activeDyn = brainOnline && lastSecretRedacted == 0 &&
            (isMenuStreamingTurn || currentStatus == "LISTENING" || currentStatus == "THINKING" || currentStatus == "SPEAKING" ||
             (!isMuted && rawMicRms >= 0.008))
        let needAnim = activeDyn
        if needAnim && animTimer == nil {
            animTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(1.0 / Self.kAnimFps), repeats: true) { [weak self] _ in
                self?.stepAnimationFrame()
            }
        } else if !needAnim, let t = animTimer {
            t.invalidate(); animTimer = nil
            stepAnimationFrame()
        }
    }

    private func stepAnimationFrame() {
        let fps = Self.kAnimFps
        let dt: CGFloat = 1.0 / fps
        if panel.isVisible && !isMuted && currentLifecycle == "READY" { pollFastLevelsIfNeeded() }
        let micActive = !isMuted && (currentStatus == "LISTENING" || ((currentStatus == "STANDBY" || currentStatus == "OBSERVING") && rawMicRms >= 0.008))
        envMic = stepEnvelope(current: envMic, target: micActive ? rmsToNormDB(rawMicRms) : 0.0, dt: dt, attack: 0.05, release: 0.18)
        envSpk = stepEnvelope(current: envSpk, target: (currentStatus == "SPEAKING") ? rmsToNormDB(rawSpkRms) : 0.0, dt: dt, attack: 0.05, release: 0.25)
        let period: CGFloat = (currentStatus == "THINKING" && activeElapsedMs <= 5000) ? 2.4 : 3.2
        phaseRad = (phaseRad + (2.0 * .pi) / (fps * period)).truncatingRemainder(dividingBy: 2.0 * .pi)

        var orbColor = V9Palette.cyan, env: CGFloat = 0.0
        if lastSecretRedacted != 0 || privateSession { orbColor = V9Palette.amber }
        else if !brainOnline { orbColor = V9Palette.red }
        else if currentLifecycle == "BOOTING" || isMuted { orbColor = V9Palette.slate }
        else if currentStatus == "LISTENING" || micActive { orbColor = V9Palette.cyan; env = envMic }
        else if currentStatus == "THINKING" { orbColor = V9Palette.purple; env = 0.35 + 0.25 * sin(phaseRad) }
        else if currentStatus == "SPEAKING" { orbColor = V9Palette.warm; env = envSpk }

        let scale: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.0 : (1.0 + 0.18 * env)
        vc.capsuleOrb.update(color: orbColor, scale: scale)
        vc.panelOrb.update(color: orbColor, scale: scale)

        if panel.isVisible && vc.mode == .capsuleL1a {
            if currentStatus == "STANDBY" && followupRem <= 0.2 {
                if l1aStandbySince == nil { l1aStandbySince = Date() }
                else if let t0 = l1aStandbySince, Date().timeIntervalSince(t0) >= 4.0 { panel.orderOut(nil); syncAnimTimer() }
            } else { l1aStandbySince = nil }
        }
        edgeGlow.update(online: brainOnline, lifecycle: currentLifecycle, status: currentStatus, muted: isMuted,
                        secret: (lastSecretRedacted != 0 || privateSession), requireWake: requireWakeWord,
                        followupRem: followupRem, elapsedMs: activeElapsedMs,
                        envMic: envMic, envSpk: envSpk, phaseRad: phaseRad)
    }

    private func pollFastLevelsIfNeeded() {
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastLevelsReqAt >= 0.12, let u = URL(string: "http://127.0.0.1:\(port)/api/levels") else { return }
        lastLevelsReqAt = now
        var req = URLRequest(url: u); req.timeoutInterval = 0.3
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self, err == nil, (resp as? HTTPURLResponse)?.statusCode == 200,
                  let data = data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            DispatchQueue.main.async {
                self.rawMicRms = (obj["mic_rms"] as? Double) ?? self.rawMicRms
                self.rawSpkRms = (obj["speaker_rms"] as? Double) ?? self.rawSpkRms
            }
        }.resume()
    }

    private func updateStatusIcon(force: Bool = false) {
        guard let btn = statusItem.button else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if !force && (now - lastIconUpd) < 0.10 { return }
        let sym: String
        if !brainOnline || currentLifecycle == "FAILED" { sym = "exclamationmark.circle" }
        else if lastSecretRedacted != 0 || privateSession { sym = "lock.circle.fill" }
        else if isMuted { sym = "mic.slash.circle" }
        else if currentLifecycle == "BOOTING" { sym = "hourglass.circle" }
        else if currentStatus == "LISTENING" { sym = "waveform.circle.fill" }
        else if currentStatus == "THINKING" { sym = "sparkles" }
        else if currentStatus == "SPEAKING" { sym = "speaker.wave.2.circle.fill" }
        else if currentStatus == "OBSERVING" { sym = "waveform.badge.magnifyingglass" }
        else if requireWakeWord && followupRem <= 0.2 { sym = "circle.dashed" }
        else { sym = "waveform.circle" }
        guard force || sym != lastIconSym else { return }
        lastIconSym = sym; lastIconUpd = now
        if let img = NSImage(systemSymbolName: sym, accessibilityDescription: agentName)
            ?? NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: agentName) {
            img.isTemplate = true; btn.image = img; btn.title = ""
        }
    }

    func exportMiniPanelSnapshotPNG(to outputPath: String) -> Bool {
        guard let contentView = panel.contentView else { return false }
        panel.appearance = NSAppearance(named: .darkAqua)
        contentView.appearance = NSAppearance(named: .darkAqua)
        stepAnimationFrame()
        contentView.layoutSubtreeIfNeeded()
        let panelSize = contentView.bounds.size
        guard panelSize.width > 0, panelSize.height > 0 else { return false }

        let scale: CGFloat = 2.0
        let pad: CGFloat = 24.0
        let totalW = Int((panelSize.width + pad * 2.0) * scale)
        let totalH = Int((panelSize.height + pad * 2.0) * scale)
        let panelPxW = Int(panelSize.width * scale)
        let panelPxH = Int(panelSize.height * scale)

        guard let panelRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: panelPxW,
            pixelsHigh: panelPxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return false }
        panelRep.size = panelSize
        contentView.cacheDisplay(in: contentView.bounds, to: panelRep)

        guard let outRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: totalW,
            pixelsHigh: totalH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return false }
        outRep.size = NSSize(width: panelSize.width + pad * 2.0, height: panelSize.height + pad * 2.0)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: outRep)
        let canvasRect = NSRect(x: 0, y: 0, width: outRep.size.width, height: outRep.size.height)
        NSColor(srgbRed: 0x0B / 255.0, green: 0x0F / 255.0, blue: 0x19 / 255.0, alpha: 1.0).setFill()
        canvasRect.fill()

        let cardRect = NSRect(x: pad, y: pad, width: panelSize.width, height: panelSize.height)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 12.0, yRadius: 12.0)
        NSColor(srgbRed: 0x15 / 255.0, green: 0x1B / 255.0, blue: 0x28 / 255.0, alpha: 1.0).setFill()
        cardPath.fill()

        NSGraphicsContext.saveGraphicsState()
        cardPath.addClip()
        let panelImg = NSImage(size: panelSize)
        panelImg.addRepresentation(panelRep)
        panelImg.draw(in: cardRect, from: NSRect(origin: .zero, size: panelSize), operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        NSColor(srgbRed: 0x2D / 255.0, green: 0x3A / 255.0, blue: 0x52 / 255.0, alpha: 0.9).setStroke()
        cardPath.lineWidth = 1.0
        cardPath.stroke()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = outRep.representation(using: .png, properties: [:]) else { return false }
        do {
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func superviseChildren() {
        if shuttingDown { return }
        checkHealth { [weak self] brainUp in
            guard let self = self, !self.shuttingDown else { return }
            if !brainUp { if self.brainProc == nil || !(self.brainProc?.isRunning ?? false) { self.spawnBrainServer() } }
            else if self.bargeinProc == nil || !(self.bargeinProc?.isRunning ?? false) { self.spawnBargeinDaemon() }
        }
    }

    private func resolveNativeBinary() -> String? {
        let cands = [
            nativeBinPath,
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/chronos-jarvis-daemon").path,
            "\(agentHome)/.build/release/chronos-jarvis-daemon",
            "\(agentHome)/.build/debug/chronos-jarvis-daemon",
            "\(agentHome)/chronos-jarvis-daemon",
        ]
        return cands.first(where: { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func attachLog(_ p: Process, file: String) {
        let logPath = "\(agentHome)/\(file)"
        if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
        if let fh = FileHandle(forWritingAtPath: logPath) { fh.seekToEndOfFile(); p.standardOutput = fh; p.standardError = fh }
    }

    private func spawnBrainServer() {
        do {
            try FileManager.default.createDirectory(atPath: agentHome, withIntermediateDirectories: true)
        } catch {
            fputs("[JarvisMenuBar] createDirectory(\(agentHome)) failed: \(error.localizedDescription)\n", stderr)
            return
        }
        let p = Process(); p.currentDirectoryURL = URL(fileURLWithPath: agentHome)
        let discMode = initialDisclosureMode
        let mirrorURL = ProcessInfo.processInfo.environment["V9_HC_MIRROR_URL"] ?? ""
        if !preferPythonVoice {
            guard let nativeBin = resolveNativeBinary() else { return }
            let bundledHudPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/jarvis_hud.html").path
            let agentHudPath = "\(agentHome)/jarvis_hud.html"
            if FileManager.default.fileExists(atPath: bundledHudPath) {
                try? FileManager.default.removeItem(atPath: agentHudPath)
                try? FileManager.default.copyItem(atPath: bundledHudPath, toPath: agentHudPath)
            }
            p.executableURL = URL(fileURLWithPath: nativeBin)
            p.arguments = Self.buildNativeAgentLaunchArgs(
                port: port, agentName: agentName, modelPath: modelPath, disclosureMode: discMode,
                agentHome: agentHome, hubURL: hubURL, mirrorURL: mirrorURL,
                ttsModelPath: ttsModelPath, asrModelPath: asrModelPath, speaker: speaker,
                toolCallFormat: toolCallFormat, cacheDirPath: cacheDirPath, vlmModelPath: vlmModelPath,
                stateDirPath: stateDirPath
            )
        } else {
            guard FileManager.default.isExecutableFile(atPath: pythonBin) else { return }
            let bundleRepoRoot = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().path
            let pyScriptCands = [
                "\(agentHome)/python/jarvis_py_agent.py",
                "\(bundleRepoRoot)/python/jarvis_py_agent.py",
            ]
            guard let pyScript = pyScriptCands.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
            let bundledHud = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/jarvis_hud.html").path
            let hudCands = [
                "\(agentHome)/Web/jarvis_hud.html",
                bundledHud,
                "\(bundleRepoRoot)/Web/jarvis_hud.html",
            ]
            p.executableURL = URL(fileURLWithPath: pythonBin)
            let resolvedStateDir = stateDirPath.isEmpty ? "\(agentHome)/state_sync" : stateDirPath
            var pyArgs = ["python3", "-u", pyScript,
                          "--daemon", "--model", modelPath,
                          "--disclosure-mode", discMode, "--port", "\(port)",
                          "--state-dir", resolvedStateDir, "--speaker", speaker]
            if let resolvedHud = hudCands.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                pyArgs += ["--hud-html", resolvedHud]
            }
            if !cacheDirPath.isEmpty { pyArgs += ["--cache-dir", cacheDirPath] }
            if !vlmModelPath.isEmpty { pyArgs += ["--vlm-model", vlmModelPath] }
            if !ttsModelPath.isEmpty { pyArgs += ["--tts-model", ttsModelPath] }
            if !asrModelPath.isEmpty { pyArgs += ["--asr-model", asrModelPath] }
            p.arguments = pyArgs
        }
        attachLog(p, file: "native_daemon.log")
        do {
            try p.run()
            self.brainProc = p
        } catch {
            fputs("[JarvisMenuBar] spawnBrainServer run() failed: \(error.localizedDescription)\n", stderr)
        }
    }

    private func spawnBargeinDaemon() {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/jarvis_bargein_daemon").path
        let binPath = FileManager.default.isExecutableFile(atPath: bundled) ? bundled : "\(agentHome)/jarvis_bargein_daemon"
        guard FileManager.default.isExecutableFile(atPath: binPath) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binPath); p.currentDirectoryURL = URL(fileURLWithPath: agentHome)
        p.arguments = ["--server-url", "http://127.0.0.1:\(port)"]
        attachLog(p, file: "bargein_daemon.log")
        do {
            try p.run()
            self.bargeinProc = p
        } catch {
            fputs("[JarvisMenuBar] spawnBargeinDaemon run() failed: \(error.localizedDescription)\n", stderr)
        }
    }

    private func checkHealth(completion: @escaping (Bool) -> Void) {
        guard let u = URL(string: "http://127.0.0.1:\(port)/health") else { completion(false); return }
        var req = URLRequest(url: u); req.timeoutInterval = 1.2
        URLSession.shared.dataTask(with: req) { _, resp, err in
            DispatchQueue.main.async { completion((err == nil) && ((resp as? HTTPURLResponse)?.statusCode == 200)) }
        }.resume()
    }

    private func postJSON(path: String, body: [String: Any], timeout: TimeInterval = 4.0) {
        guard let u = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
        let payloadData: Data
        do {
            payloadData = try JSONSerialization.data(withJSONObject: body)
        } catch {
            fputs("[JarvisMenuBar] JSONSerialization failed for \(path): \(error.localizedDescription)\n", stderr)
            return
        }
        var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payloadData
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
            if let err = err {
                fputs("[JarvisMenuBar] POST \(path) error: \(err.localizedDescription)\n", stderr)
            } else if let code = (resp as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) {
                fputs("[JarvisMenuBar] POST \(path) status=\(code)\n", stderr)
            }
            DispatchQueue.main.async { self?.pollBrainStatus() }
        }.resume()
    }

    private func pollBrainStatus() {
        guard let u = URL(string: "http://127.0.0.1:\(port)/api/status") else { return }
        var req = URLRequest(url: u); req.timeoutInterval = 1.2
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            guard err == nil, (resp as? HTTPURLResponse)?.statusCode == 200,
                  let data = data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                DispatchQueue.main.async {
                    self.brainOnline = false; self.currentLifecycle = "OFFLINE"; self.updateStatusIcon()
                    self.vc.statusBadge.stringValue = "暂时离线 · 正在重新连接…"; self.vc.statusBadge.textColor = V9Palette.red
                    self.edgeGlow.hide()
                }
                return
            }
            DispatchQueue.main.async {
                self.brainOnline = true
                let lc = (obj["lifecycle"] as? String) ?? "READY"
                let bootStage = (obj["boot_stage"] as? String) ?? "READY"
                let st = (obj["status"] as? String) ?? "STANDBY"
                let muted = (obj["mic_muted"] as? Bool) ?? false
                let reqWake = (obj["require_wake_word"] as? Bool) ?? false
                let priv = (obj["private_session"] as? Bool) ?? false
                let secRed = (obj["last_secret_redacted"] as? Int) ?? 0
                let disc = (obj["disclosure_mode"] as? String) ?? "METRICS_ONLY"
                let discRem = (obj["disclosure_remaining_s"] as? Int) ?? 0
                let discPend = (obj["disclosure_pending_mode"] as? String) ?? ""
                let spk = (obj["speaker"] as? String) ?? "serena"
                let wakeWord = (obj["wake_word"] as? String) ?? self.agentName
                let wakeShown = wakeWord.split(separator: ",").first.map(String.init) ?? wakeWord
                let gen = (obj["synced_gen"] as? Int) ?? 0, hot = (obj["active_hot_slots"] as? Int) ?? 0, cold = (obj["cold_total"] as? Int) ?? 0
                let ttfa = (obj["last_ttfa_ms"] as? Double) ?? 0.0, tps = (obj["last_tok_per_s"] as? Double) ?? 0.0, fu = (obj["followup_remaining_s"] as? Double) ?? 0.0
                let actSlots = (obj["active_turn_routed_slots"] as? Int) ?? 0, actElapsed = (obj["active_turn_elapsed_ms"] as? Int) ?? 0, actUnderruns = (obj["active_turn_tts_underruns"] as? Int) ?? 0
                let partialA = (obj["active_reply_partial"] as? String) ?? "", lastQ = (obj["last_transcript"] as? String) ?? "", lastA = (obj["last_reply"] as? String) ?? ""
                let lastOverheard = (obj["last_overheard_transcript"] as? String) ?? ""

                let prevStatus = self.currentStatus
                self.currentLifecycle = lc; self.currentStatus = st; self.isMuted = muted
                if !self.panel.isVisible && !muted && (prevStatus == "STANDBY" || prevStatus == "OBSERVING" || prevStatus == "MUTED") && (st == "LISTENING" || st == "THINKING") {
                    self.showPanel(mode: .capsuleL1a, focusInput: false)
                }
                self.requireWakeWord = reqWake; self.privateSession = priv; self.lastSecretRedacted = secRed
                self.disclosureMode = disc; self.followupRem = fu; self.activeElapsedMs = actElapsed
                self.rawMicRms = (obj["mic_rms"] as? Double) ?? 0.0; self.rawSpkRms = (obj["speaker_rms"] as? Double) ?? 0.0

                let headline: String; var headCol = V9Palette.cyan
                if lc == "BOOTING" { headline = "正在启动本地助手…"; _ = bootStage; headCol = V9Palette.slate }
                else if secRed != 0 || priv { headline = "隐私保护中"; headCol = V9Palette.amber }
                else if muted { headline = "已暂停监听"; headCol = V9Palette.slate }
                else if st == "LISTENING" { headline = "正在听您说话…"; headCol = V9Palette.cyan }
                else if st == "THINKING" {
                    headCol = V9Palette.purple
                    if actElapsed < 1500 { headline = "想一下…" }
                    else if actElapsed < 5000 { headline = actSlots > 0 ? "正在查找 \(actSlots) 条相关记录…" : "正在思考…" }
                    else { let s = actElapsed / 1000; headline = actSlots > 0 ? "正在查找 \(actSlots) 条相关记录 · 已 \(s) 秒" : "还在想，长问题需要多一点时间 · 已 \(s) 秒" }
                } else if st == "SPEAKING" { headline = "正在回答"; headCol = V9Palette.warm }
                else if st == "OBSERVING" { headline = String(format: "观察中 · 还有其他需要请直接说 (%.0fs)", ceil(max(1.0, fu))); headCol = V9Palette.cyan }
                else if reqWake && fu > 0.2 { headline = String(format: "可以直接接着说 · %.0f 秒", ceil(fu)); headCol = V9Palette.cyan }
                else if reqWake { headline = "待命中 · 喊「\(wakeShown)」叫我"; headCol = V9Palette.slate }
                else { headline = "在听"; headCol = V9Palette.cyan }

                self.vc.statusBadge.stringValue = headline; self.vc.statusBadge.textColor = headCol
                self.vc.capsuleHeadline.stringValue = headline
                self.vc.isBusyTurn = self.isMenuStreamingTurn || (st == "THINKING" || st == "SPEAKING")
                self.vc.sendOrStopBtn.title = self.vc.isBusyTurn ? "打断" : "发送"
                self.vc.capsuleInterruptBtn.isHidden = !self.vc.isBusyTurn

                if actUnderruns > 0 { self.vc.subStatusLabel.stringValue = "播报有轻微卡顿，文字已显示"; self.vc.subStatusLabel.textColor = V9Palette.amber }
                else if !discPend.isEmpty { self.vc.subStatusLabel.stringValue = "显示方式将于下一轮生效"; self.vc.subStatusLabel.textColor = .secondaryLabelColor }
                else if !lastOverheard.isEmpty && disc != "METRICS_ONLY" && secRed == 0 && !priv {
                    self.vc.subStatusLabel.stringValue = "没有喊「\(wakeShown)」，我先安静待命"
                    self.vc.subStatusLabel.textColor = V9Palette.cyan
                } else if self.isMenuStreamingTurn {
                    let qLive = self.streamedQuestionText
                    let aLive = !self.streamedReplyPartial.isEmpty ? self.streamedReplyPartial : partialA
                    self.vc.userQLabel.isHidden = false
                    self.vc.userQLabel.stringValue = "问：\(qLive)"
                    self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = aLive.isEmpty ? "…" : "答：\(aLive)"
                    self.vc.replyALabel.textColor = .labelColor
                    self.vc.capsuleSubtitle.stringValue = aLive.isEmpty ? "正在思考…" : aLive
                } else { self.vc.subStatusLabel.stringValue = ttfa > 0.5 ? String(format: "数据不离开本机 · 响应耗时 %.0f 毫秒", ttfa) : "数据不离开本机"; self.vc.subStatusLabel.textColor = .secondaryLabelColor }

                if disc == "LAB_SHOWCASE" {
                    self.vc.showcaseBanner.isHidden = false
                    self.vc.showcaseLabel.stringValue = String(format: "演示模式 · %02d:%02d 后自动恢复", discRem / 60, discRem % 60)
                    self.vc.discBtn.title = "演示中"; self.vc.discBtn.image = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: "演示中")
                    self.vc.discBtn.contentTintColor = V9Palette.amber
                } else if disc == "PUBLIC_TEXT_PRIVATE_BADGE" {
                    self.vc.showcaseBanner.isHidden = true; self.vc.discBtn.title = "显示对话"
                    self.vc.discBtn.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示对话"); self.vc.discBtn.contentTintColor = .labelColor
                } else if self.isMenuStreamingTurn {
                    let qLive = self.streamedQuestionText
                    let aLive = !self.streamedReplyPartial.isEmpty ? self.streamedReplyPartial : partialA
                    self.vc.userQLabel.isHidden = false
                    self.vc.userQLabel.stringValue = "问：\(qLive)"
                    self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = aLive.isEmpty ? "…" : "答：\(aLive)"
                    self.vc.replyALabel.textColor = .labelColor
                    self.vc.capsuleSubtitle.stringValue = aLive.isEmpty ? "正在思考…" : aLive
                } else {
                    self.vc.showcaseBanner.isHidden = true; self.vc.discBtn.title = "仅统计"
                    self.vc.discBtn.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "仅统计"); self.vc.discBtn.contentTintColor = .secondaryLabelColor
                }

                var llmFallback = false
                if let pl = obj["placement"] as? [String: Any], let llmPl = pl["llm"] as? [String: Any] {
                    llmFallback = (((llmPl["matches"] as? Int) ?? 1) == 0) || !(((llmPl["fallback_reason"] as? String) ?? "").isEmpty)
                }
                self.vc.fallbackBanner.isHidden = !llmFallback

                if secRed != 0 || priv {
                    self.vc.userQLabel.isHidden = false; self.vc.userQLabel.stringValue = "本轮涉及隐私，内容已隐藏"; self.vc.userQLabel.textColor = V9Palette.amber
                    self.vc.replyALabel.stringValue = "隐私保护已开启，不显示对话内容。"; self.vc.replyALabel.textColor = V9Palette.amber
                    self.vc.capsuleSubtitle.stringValue = "本轮涉及隐私，内容已隐藏"
                } else if disc == "METRICS_ONLY" {
                    self.vc.userQLabel.isHidden = false; self.vc.userQLabel.stringValue = "对话内容不在界面显示"; self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = "只显示统计 · 点右上角按钮可显示对话"; self.vc.replyALabel.textColor = .secondaryLabelColor
                    self.vc.capsuleSubtitle.stringValue = "单击展开迷你面板"
                } else if self.isMenuStreamingTurn {
                    let qLive = self.streamedQuestionText
                    let aLive = !self.streamedReplyPartial.isEmpty ? self.streamedReplyPartial : partialA
                    self.vc.userQLabel.isHidden = false
                    self.vc.userQLabel.stringValue = "问：\(qLive)"
                    self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = aLive.isEmpty ? "…" : "答：\(aLive)"
                    self.vc.replyALabel.textColor = .labelColor
                    self.vc.capsuleSubtitle.stringValue = aLive.isEmpty ? "正在思考…" : aLive
                } else {
                    let ans = !partialA.isEmpty ? partialA : lastA
                    if !lastOverheard.isEmpty && partialA.isEmpty {
                        self.vc.userQLabel.isHidden = false
                        self.vc.userQLabel.stringValue = "听到：\(lastOverheard)（没有喊我名字，未回应）"
                        self.vc.userQLabel.textColor = V9Palette.cyan
                        if ans.isEmpty {
                            self.vc.replyALabel.stringValue = "没有喊「\(wakeShown)」，我先不回应"
                            self.vc.replyALabel.textColor = .secondaryLabelColor
                        } else if self.isMenuStreamingTurn {
                    let qLive = self.streamedQuestionText
                    let aLive = !self.streamedReplyPartial.isEmpty ? self.streamedReplyPartial : partialA
                    self.vc.userQLabel.isHidden = false
                    self.vc.userQLabel.stringValue = "问：\(qLive)"
                    self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = aLive.isEmpty ? "…" : "答：\(aLive)"
                    self.vc.replyALabel.textColor = .labelColor
                    self.vc.capsuleSubtitle.stringValue = aLive.isEmpty ? "正在思考…" : aLive
                } else {
                            self.vc.replyALabel.stringValue = "答：\(ans)"
                            self.vc.replyALabel.textColor = .labelColor
                        }
                        self.vc.capsuleSubtitle.stringValue = "听到：\(lastOverheard)（没有喊我名字，未回应）"
                    } else if lastQ.isEmpty && partialA.isEmpty {
                        self.vc.userQLabel.isHidden = true
                        self.vc.replyALabel.stringValue = "还没有对话 · 输入问题，或按住 ⌃⌥Space 说话"; self.vc.replyALabel.textColor = .secondaryLabelColor
                        self.vc.capsuleSubtitle.stringValue = "单击展开迷你面板"
                    } else if self.isMenuStreamingTurn {
                    let qLive = self.streamedQuestionText
                    let aLive = !self.streamedReplyPartial.isEmpty ? self.streamedReplyPartial : partialA
                    self.vc.userQLabel.isHidden = false
                    self.vc.userQLabel.stringValue = "问：\(qLive)"
                    self.vc.userQLabel.textColor = .secondaryLabelColor
                    self.vc.replyALabel.stringValue = aLive.isEmpty ? "…" : "答：\(aLive)"
                    self.vc.replyALabel.textColor = .labelColor
                    self.vc.capsuleSubtitle.stringValue = aLive.isEmpty ? "正在思考…" : aLive
                } else {
                        self.vc.userQLabel.isHidden = false; self.vc.userQLabel.stringValue = lastQ.isEmpty ? "正在回答…" : "问：\(lastQ)"
                        self.vc.userQLabel.textColor = .secondaryLabelColor
                        self.vc.replyALabel.stringValue = ans.isEmpty ? "…" : "答：\(ans)"; self.vc.replyALabel.textColor = .labelColor
                        self.vc.capsuleSubtitle.stringValue = ans.isEmpty ? "单击展开迷你面板" : ans
                    }
                }

                self.vc.muteBtn.title = "监听"; self.vc.muteBtn.image = NSImage(systemSymbolName: muted ? "mic.slash" : "mic.fill", accessibilityDescription: "监听")
                self.vc.muteBtn.contentTintColor = muted ? .secondaryLabelColor : V9Palette.cyan
                self.vc.wakeGateBtn.title = "唤醒词"; self.vc.wakeGateBtn.image = NSImage(systemSymbolName: reqWake ? "bell.fill" : "bell", accessibilityDescription: "唤醒词")
                self.vc.wakeGateBtn.contentTintColor = reqWake ? V9Palette.cyan : .secondaryLabelColor
                self.vc.privBtn.title = "私密会话"; self.vc.privBtn.image = NSImage(systemSymbolName: priv ? "lock.fill" : "shield", accessibilityDescription: "私密会话")
                self.vc.privBtn.contentTintColor = priv ? V9Palette.amber : .secondaryLabelColor

                _ = (tps, gen)
                self.vc.metricsLabel.stringValue = String(format: "近期记忆 %d 条 · 历史记录 %d 条", hot, cold)
                if let voices = obj["tts_voices"] as? [String], !voices.isEmpty, self.vc.voicePopup.itemTitles != voices {
                    self.vc.voicePopup.removeAllItems(); self.vc.voicePopup.addItems(withTitles: voices)
                }
                if self.vc.voicePopup.selectedItem?.title != spk { self.vc.voicePopup.selectItem(withTitle: spk) }

                self.updateStatusIcon(); self.syncAnimTimer()
                if self.animTimer == nil { self.stepAnimationFrame() }
            }
        }.resume()
    }
}

if CommandLine.arguments.contains("--self-test-ptt") {
    var startCount = 0, stopCount = 0, mockBuf: [Float] = [], submitted: [[Float]] = []
    let coord = PttCaptureCoordinator(
        minSubmitSamples: 2400,
        onStartCapture: { startCount += 1; mockBuf.removeAll(); return true },
        onStopCapture: { stopCount += 1; let out = mockBuf; mockBuf.removeAll(); return out }
    )
    guard let pShort = coord.beginPress(), case .shortTap = coord.endRelease(), !coord.engageIfCurrent(pressID: pShort),
          startCount == 0 && stopCount == 0 && submitted.isEmpty else { exit(1) }
    guard let pHold = coord.beginPress(), coord.beginPress() == nil,
          coord.engageIfCurrent(pressID: pHold), !coord.engageIfCurrent(pressID: pHold) else { exit(1) }
    mockBuf.append(contentsOf: [Float](repeating: 0.12, count: 3200))
    if case .submitted(let seg) = coord.endRelease() { submitted.append(seg) } else { exit(1) }
    guard case .ignored = coord.endRelease(), startCount == 1 && stopCount == 1 && submitted.count == 1 && submitted[0].count == 3200 else { exit(1) }

    // Verify chunked CAF reader preserves all 16,000 frames including tail marker (no 15,360 truncation)
    let cafURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("v9_selftest_\(UUID().uuidString).caf")
    defer { try? FileManager.default.removeItem(at: cafURL) }
    guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
          let pcmBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 16000),
          let outFile = try? AVAudioFile(forWriting: cafURL, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { exit(1) }
    pcmBuf.frameLength = 16000
    for i in 0..<15999 { pcmBuf.floatChannelData![0][i] = 0.05 }
    pcmBuf.floatChannelData![0][15999] = 0.73125
    try! outFile.write(from: pcmBuf)
    let readBack = NativeMacPttRecorder.readCafFloat32Samples(url: cafURL)
    let rawBytes = readBack.withUnsafeBufferPointer { Data(buffer: $0) }
    guard readBack.count == 16000, abs(readBack[15999] - 0.73125) < 1e-6, rawBytes.count == 64000, rawBytes.count % 4 == 0 else { exit(1) }
    print("MACOS_PTT_COORDINATOR_SELF_TEST_PASSED")
    exit(0)
}

if CommandLine.arguments.contains("--self-test-launch-args") {
    let baseArgs = JarvisAppDelegate.buildNativeAgentLaunchArgs(
        port: 8098, agentName: "望舒", modelPath: "/models/llm", disclosureMode: "METRICS_ONLY",
        agentHome: "/var/tmp/v9_agent", hubURL: "", mirrorURL: "",
        ttsModelPath: "", asrModelPath: "", speaker: "",
        toolCallFormat: ""
    )
    guard !baseArgs.contains("--tts-model"), !baseArgs.contains("--asr-model"),
          !baseArgs.contains("--speaker"), !baseArgs.contains("--enable-dialogue-focus"),
          !baseArgs.contains("--tool-call-format") else { exit(1) }

    let fullArgs = JarvisAppDelegate.buildNativeAgentLaunchArgs(
        port: 8098, agentName: "望舒", modelPath: "/models/llm", disclosureMode: "PUBLIC_TEXT_PRIVATE_BADGE",
        agentHome: "/var/tmp/v9_agent", hubURL: "", mirrorURL: "",
        ttsModelPath: "/models/tts-q4", asrModelPath: "/models/asr-8bit", speaker: "serena",
        toolCallFormat: JarvisAppDelegate.parseStrictToolCallFormat(envVal: nil, infoVal: "xml"),
        stateDirPath: "/var/tmp/v9_agent/state_v0617"
    )
    guard let ti = fullArgs.firstIndex(of: "--tts-model"), fullArgs[ti + 1] == "/models/tts-q4",
          let ai = fullArgs.firstIndex(of: "--asr-model"), fullArgs[ai + 1] == "/models/asr-8bit",
          let si = fullArgs.firstIndex(of: "--speaker"), fullArgs[si + 1] == "serena",
          let sdi = fullArgs.firstIndex(of: "--state-dir"), fullArgs[sdi + 1] == "/var/tmp/v9_agent/state_v0617",
          !fullArgs.contains("--enable-dialogue-focus"),
          let fi = fullArgs.firstIndex(of: "--tool-call-format"), fullArgs[fi + 1] == "xml" else { exit(1) }

    // Env overrides plist cleanly; 3-class destructive counterexamples fail closed
    guard JarvisAppDelegate.parseStrictToolCallFormat(envVal: "json", infoVal: "xml") == "json" else { exit(1) }
    for bad in ["", " ", "B125", "-21.5", "021.5", "21.", "XML", "true1", "json2"] {
        guard JarvisAppDelegate.parseStrictToolCallFormat(envVal: bad, infoVal: "xml").isEmpty,
              JarvisAppDelegate.parseStrictToolCallFormat(envVal: nil, infoVal: bad).isEmpty else { exit(1) }
    }
    print("MACOS_LAUNCH_ARGS_SELF_TEST_PASSED")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = JarvisAppDelegate()
app.delegate = delegate
app.run()
