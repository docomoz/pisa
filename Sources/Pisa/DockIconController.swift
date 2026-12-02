import AppKit
import Combine

/// Renders 1024x1024 Dock icon variants matching `scripts/make-icon.swift`.
enum DockIconRenderer {
    private static let pixelSize = 1024
    private static let pointSize = NSSize(width: 512, height: 512)
    private static let tileRect = NSRect(x: 94, y: 94, width: 836, height: 836)
    private static let tileCornerRadius: CGFloat = 190
    private static let tileFillColor = NSColor(white: 0.98, alpha: 1)
    private static let tileStrokeColor = NSColor(white: 0.85, alpha: 1)
    private static let tileStrokeWidth: CGFloat = 2
    private static let barColor = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.22, alpha: 1)

    private static let recordingCenter = CGPoint(x: 774, y: 774)
    private static let recordingHaloRadius: CGFloat = 88
    private static let recordingDotRadius: CGFloat = 54
    private static let recordingHaloColor = NSColor(srgbRed: 0.839, green: 0.161, blue: 0.161, alpha: 0.16)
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
        baseIdleImage: NSImage? = defaultIdleImage()
    ) -> NSImage {
        if key == .idle, let baseIdleImage {
            return baseIdleImage
        }
        let bitmap = renderBitmap(for: key, bars: bars)
        let image = NSImage(size: pointSize)
        image.addRepresentation(bitmap)
        return image
    }

    /// Renders a 1024x1024 `@2x` bitmap representation in bottom-left AppKit coordinates.
    static func renderBitmap(for key: DockIconRenderKey, bars: [[Double]] = BrandMark.bars) -> NSBitmapImageRep {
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
        case .recording:
            recordingHaloColor.setFill()
            NSBezierPath(ovalIn: circleRect(center: recordingCenter, radius: recordingHaloRadius)).fill()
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
    private let state: AppState
    private let bars: [[Double]]
    private let baseIdleImage: NSImage?
    private let applyIcon: @MainActor (NSImage) -> Void
    private var subscriptions = Set<AnyCancellable>()
    private(set) var currentKey: DockIconRenderKey?
    private lazy var cachedIdleImage: NSImage = DockIconRenderer.image(
        for: .idle,
        bars: bars,
        baseIdleImage: baseIdleImage
    )
    private lazy var cachedRecordingImage: NSImage = DockIconRenderer.image(
        for: .recording,
        bars: bars,
        baseIdleImage: baseIdleImage
    )

    init(
        state: AppState,
        bars: [[Double]] = BrandMark.bars,
        baseIdleImage: NSImage? = DockIconRenderer.defaultIdleImage(),
        applyIcon: (@MainActor (NSImage) -> Void)? = nil
    ) {
        self.state = state
        self.bars = bars
        self.baseIdleImage = baseIdleImage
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

        refresh()
    }

    /// Re-evaluates the current state and updates the Dock icon if the render key changed.
    func refresh() {
        let resolved = resolvedState()
        let key = resolved.renderKey
        guard key != currentKey else { return }
        currentKey = key

        let image: NSImage
        switch key {
        case .idle:
            image = cachedIdleImage
        case .recording:
            image = cachedRecordingImage
        case .transcribing:
            image = DockIconRenderer.image(for: key, bars: bars, baseIdleImage: baseIdleImage)
        }
        applyIcon(image)
    }

    /// Cancels Combine observations and clears the tracked render key.
    func invalidate() {
        subscriptions.removeAll()
        currentKey = nil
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
                if state.liveStatus == "Собираю расшифровку" {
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
