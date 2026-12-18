import AppKit
import Combine

/// Renders Dock icon variants matching `scripts/make-icon.swift`.
enum DockIconRenderer {
    private static let pointSize = NSSize(width: 512, height: 512)
    private static let tileRect = NSRect(x: 94, y: 94, width: 836, height: 836)
    private static let tileCornerRadius: CGFloat = 190
    private static let tileFillColor = NSColor(white: 0.98, alpha: 1)
    private static let tileStrokeColor = NSColor(white: 0.85, alpha: 1)
    private static let tileStrokeWidth: CGFloat = 2
    private static let barColor = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.22, alpha: 1)

    private static let recordingCenter = CGPoint(x: 774, y: 774)
    private static let recordingHaloRadius: CGFloat = 82
    private static let recordingDotRadius: CGFloat = 54
    private static let recordingPulseLineWidth: CGFloat = 16
    private static let recordingHaloColor = NSColor(srgbRed: 0.839, green: 0.161, blue: 0.161, alpha: 0.14)
    private static let recordingDotColor = NSColor(srgbRed: 0.839, green: 0.161, blue: 0.161, alpha: 1.0)

    private static let transcribingBarOffsetY: CGFloat = 36
    private static let trackRect = NSRect(x: 212, y: 162, width: 600, height: 44)
    private static let trackCornerRadius: CGFloat = 22
    private static let trackColor = NSColor(srgbRed: 0.835, green: 0.867, blue: 0.902, alpha: 1.0)
    private static let fillColor = NSColor(srgbRed: 0.204, green: 0.659, blue: 0.204, alpha: 1.0)

    /// Loads the static `PisaPlain.icns` artwork from the app bundle when available.
    static func defaultIdleImage() -> NSImage? {
        Bundle.main.url(forResource: "PisaPlain", withExtension: "icns")
            .flatMap(NSImage.init(contentsOf:))
    }

    /// Returns a Retina-ready `NSImage` for the given render key.
    static func image(
        for key: DockIconRenderKey,
        bars: [[Double]] = BrandMark.bars,
        baseIdleImage: NSImage? = defaultIdleImage(),
        pixelSize: Int = 1024
    ) -> NSImage {
        if key == .idle, let baseIdleImage {
            return baseIdleImage
        }
        let bitmap = renderBitmap(for: key, bars: bars, pixelSize: pixelSize)
        let image = NSImage(size: pointSize)
        image.addRepresentation(bitmap)
        return image
    }

    /// Renders a bitmap representation scaled from the 1024x1024 artwork coordinate space.
    static func renderBitmap(
        for key: DockIconRenderKey,
        bars: [[Double]] = BrandMark.bars,
        pixelSize: Int = 1024
    ) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.current = context
            let scale = CGFloat(pixelSize) / 1024
            context.cgContext.scaleBy(x: scale, y: scale)
            draw(key: key, bars: bars)
        }
        NSGraphicsContext.restoreGraphicsState()

        bitmap.size = pointSize
        return bitmap
    }

    private static func draw(key: DockIconRenderKey, bars: [[Double]]) {
        tileFillColor.setFill()
        let tile = NSBezierPath(
            roundedRect: tileRect,
            xRadius: tileCornerRadius,
            yRadius: tileCornerRadius
        )
        tile.fill()
        tileStrokeColor.setStroke()
        tile.lineWidth = tileStrokeWidth
        tile.stroke()

        let barOffsetY: CGFloat
        if case .transcribing = key {
            barOffsetY = transcribingBarOffsetY
        } else {
            barOffsetY = 0
        }

        barColor.setFill()
        for bar in bars where bar.count == 4 {
            let rect = NSRect(x: bar[0], y: bar[1] + barOffsetY, width: bar[2], height: bar[3])
            NSBezierPath(roundedRect: rect, xRadius: bar[2] / 2, yRadius: bar[2] / 2).fill()
        }

        switch key {
        case .idle:
            break
        case .recording(let pulseFrame):
            recordingHaloColor.setFill()
            NSBezierPath(ovalIn: circleRect(center: recordingCenter, radius: recordingHaloRadius)).fill()

            if let frame = pulseFrame, let ring = DockIconRecordingPulse.ringStyle(forFrame: frame) {
                NSGraphicsContext.saveGraphicsState()
                tile.addClip()
                let ringPath = NSBezierPath(ovalIn: circleRect(center: recordingCenter, radius: ring.radius))
                ringPath.lineWidth = recordingPulseLineWidth
                NSColor(srgbRed: 0.839, green: 0.161, blue: 0.161, alpha: ring.alpha).setStroke()
                ringPath.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }

            recordingDotColor.setFill()
            NSBezierPath(ovalIn: circleRect(center: recordingCenter, radius: recordingDotRadius)).fill()
        case .transcribing(let step):
            trackColor.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: trackCornerRadius, yRadius: trackCornerRadius).fill()

            let fraction = DockIconState.fillFraction(forStep: step)
            let fillWidth = max(44, (trackRect.width * fraction).rounded())
            let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
            fillColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: trackCornerRadius, yRadius: trackCornerRadius).fill()
        }
    }

    private static func circleRect(center: CGPoint, radius: CGFloat) -> NSRect {
        NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
    }
}

/// Automatically updates the macOS Dock icon for idle, recording, and transcription progress states.
@MainActor
final class DockIconController {
    private static let pulsePixelSize = 512

    private let state: AppState
    private let bars: [[Double]]
    private let baseIdleImage: NSImage?
    private let reduceMotionProvider: @MainActor () -> Bool
    private let enablePulseTimer: Bool
    private let applyIcon: @MainActor (NSImage) -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var pulseTimer: Timer?
    private var pulseTick = 0
    private var isPulsing = false
    private var isInvalidated = false
    private var pulseFrameCache: [Int: NSImage] = [:]
    private(set) var currentKey: DockIconRenderKey?
    private lazy var cachedIdleImage: NSImage = DockIconRenderer.image(
        for: .idle,
        bars: bars,
        baseIdleImage: baseIdleImage
    )
    private lazy var cachedRecordingImage: NSImage = DockIconRenderer.image(
        for: .recording(pulseFrame: nil),
        bars: bars,
        baseIdleImage: baseIdleImage
    )

    init(
        state: AppState,
        bars: [[Double]] = BrandMark.bars,
        baseIdleImage: NSImage? = DockIconRenderer.defaultIdleImage(),
        reduceMotionProvider: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        enablePulseTimer: Bool = true,
        applyIcon: (@MainActor (NSImage) -> Void)? = nil
    ) {
        self.state = state
        self.bars = bars
        self.baseIdleImage = baseIdleImage
        self.reduceMotionProvider = reduceMotionProvider
        self.enablePulseTimer = enablePulseTimer
        self.applyIcon = applyIcon ?? { image in
            NSApp.applicationIconImage = image
            NSApp.dockTile.display()
        }

        Publishers.MergeMany([
            state.$recording.map { _ in () }.eraseToAnyPublisher(),
            state.$processingID.map { _ in () }.eraseToAnyPublisher(),
            state.$progress.map { _ in () }.eraseToAnyPublisher(),
            state.$phase.map { _ in () }.eraseToAnyPublisher(),
            state.$liveStatus.map { _ in () }.eraseToAnyPublisher(),
            state.$liveAudioDuration.map { _ in () }.eraseToAnyPublisher(),
            state.$liveWindowCommitted.map { _ in () }.eraseToAnyPublisher(),
            state.$meetings.map { _ in () }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.refresh() }
        .store(in: &subscriptions)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)

        refresh()
    }

    /// Re-evaluates the current state and updates the Dock icon if the render key changed.
    func refresh() {
        guard !isInvalidated else { return }
        let resolved = resolvedState()
        let key: DockIconRenderKey
        if case .recording = resolved {
            if reduceMotionProvider() {
                stopPulse()
                key = .recording(pulseFrame: nil)
            } else {
                if !isPulsing {
                    isPulsing = true
                    pulseTick = 0
                    startPulseTimerIfNeeded()
                }
                key = .recording(pulseFrame: DockIconRecordingPulse.frameIndex(forTick: pulseTick))
            }
        } else {
            stopPulse()
            key = resolved.renderKey
        }
        apply(key: key)
    }

    /// Advances the recording pulse animation by one discrete tick.
    func advancePulseTick() {
        guard !isInvalidated, resolvedState() == .recording, !reduceMotionProvider() else {
            stopPulse()
            if !isInvalidated, resolvedState() == .recording {
                apply(key: .recording(pulseFrame: nil))
            }
            return
        }
        if !isPulsing {
            isPulsing = true
            startPulseTimerIfNeeded()
        }
        pulseTick = (pulseTick + 1) % DockIconRecordingPulse.totalSteps
        let key = DockIconRenderKey.recording(pulseFrame: DockIconRecordingPulse.frameIndex(forTick: pulseTick))
        apply(key: key)
    }

    /// Cancels Combine observations, stops any active pulse timer, and clears cached pulse frames.
    func invalidate() {
        isInvalidated = true
        subscriptions.removeAll()
        stopPulse()
        currentKey = nil
    }

    private func apply(key: DockIconRenderKey) {
        guard key != currentKey else { return }
        currentKey = key
        applyIcon(image(for: key))
    }

    private func image(for key: DockIconRenderKey) -> NSImage {
        switch key {
        case .idle:
            return cachedIdleImage
        case .recording(let pulseFrame):
            guard let pulseFrame else {
                return cachedRecordingImage
            }
            if let cached = pulseFrameCache[pulseFrame] {
                return cached
            }
            let rendered = DockIconRenderer.image(
                for: key,
                bars: bars,
                baseIdleImage: baseIdleImage,
                pixelSize: Self.pulsePixelSize
            )
            pulseFrameCache[pulseFrame] = rendered
            return rendered
        case .transcribing:
            return DockIconRenderer.image(for: key, bars: bars, baseIdleImage: baseIdleImage)
        }
    }

    private func startPulseTimerIfNeeded() {
        guard enablePulseTimer, pulseTimer == nil else { return }
        let timer = Timer(
            timeInterval: DockIconRecordingPulse.stepInterval,
            repeats: true
        ) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.advancePulseTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pulseTimer = timer
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        pulseTick = 0
        isPulsing = false
        pulseFrameCache.removeAll()
    }

    private func resolvedState() -> DockIconState {
        let isRecording = state.recording
        let processingID = state.processingID
        let isTranscribing = !isRecording && processingID != nil
        let progress: Double?
        if isTranscribing, let id = processingID {
            if !state.liveStatus.isEmpty {
                let meeting = state.meetings.first { $0.id == id }
                let audioProgress = meeting.flatMap { state.liveAudioProgress(for: $0) }
                if state.liveStatus == L("Собираю расшифровку") || state.liveStatus == "Собираю расшифровку" {
                    progress = audioProgress ?? 1.0
                } else {
                    progress = audioProgress
                }
            } else {
                progress = state.phase.isEmpty ? nil : state.progress
            }
        } else {
            progress = nil
        }
        return DockIconState.resolve(
            isRecording: isRecording,
            isTranscribing: isTranscribing,
            progress: progress
        )
    }
}
