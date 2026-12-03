import AppKit
import Combine
import Foundation

private enum ProbePaths {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static var brandMarkURL: URL {
        if let path = ProcessInfo.processInfo.environment["PISA_BRAND_MARK_JSON"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return repoRoot.appendingPathComponent("Resources/BrandMark.json")
    }

    static var plainIcnsURL: URL {
        if let path = ProcessInfo.processInfo.environment["PISA_PLAIN_ICNS"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return repoRoot.appendingPathComponent("Resources/PisaPlain.icns")
    }
}

enum BrandMark {
    static let bars: [[Double]] = {
        guard let data = try? Data(contentsOf: ProbePaths.brandMarkURL),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: [[Double]]],
              let bars = value["bars"], bars.count == 5, bars.allSatisfy({ $0.count == 4 }) else {
            fputs("FAIL: unable to load BrandMark.json from \(ProbePaths.brandMarkURL.path)\n", stderr)
            exit(1)
        }
        return bars
    }()
}

struct Meeting: Identifiable {
    let id: UUID
    init(id: UUID = UUID()) {
        self.id = id
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var recording = false
    @Published var processingID: UUID?
    @Published var progress: Double = 0
    @Published var phase = ""
    @Published var liveStatus = ""
    @Published var liveAudioDuration: Double?
    @Published var liveWindowCommitted: Double?
    @Published var meetings: [Meeting] = []
    var simulatedLiveProgressByID: [UUID: Double] = [:]

    func liveAudioProgress(for meeting: Meeting) -> Double? {
        simulatedLiveProgressByID[meeting.id]
    }
}

@main
enum DockIconProbe {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let baseIdleImage = NSImage(contentsOf: ProbePaths.plainIcnsURL)
        guard baseIdleImage != nil else {
            fputs("FAIL: unable to load PisaPlain.icns from \(ProbePaths.plainIcnsURL.path)\n", stderr)
            exit(1)
        }

        let state = AppState()
        var appliedImages: [NSImage] = []
        let controller = DockIconController(
            state: state,
            bars: BrandMark.bars,
            baseIdleImage: baseIdleImage,
            reduceMotionProvider: { false },
            enablePulseTimer: false,
            applyIcon: { image in
                appliedImages.append(image)
            }
        )

        func settleMainQueue() {
            var drained = false
            DispatchQueue.main.async { drained = true }
            let deadline = Date().addingTimeInterval(1.0)
            while !drained, Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
            guard drained else {
                fputs("FAIL: timed out draining main queue\n", stderr)
                exit(1)
            }
        }

        func assertCondition(_ condition: Bool, _ message: String) {
            if !condition {
                fputs("FAIL: \(message)\n", stderr)
                exit(1)
            }
        }

        func bitmap(from image: NSImage) -> NSBitmapImageRep {
            if let existing = image.representations.compactMap({ $0 as? NSBitmapImageRep })
                .first(where: { $0.pixelsWide == 1024 && $0.pixelsHigh == 1024 }) {
                return existing
            }
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 1024,
                pixelsHigh: 1024,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = context
                image.draw(
                    in: NSRect(x: 0, y: 0, width: 1024, height: 1024),
                    from: .zero,
                    operation: .copy,
                    fraction: 1.0
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func srgbPixel(in rep: NSBitmapImageRep, bottomLeftX x: Int, y: Int) -> NSColor {
            // NSBitmapImageRep.colorAt(x:y:) uses top-left origin; artwork coordinates are bottom-left.
            guard let color = rep.colorAt(x: x, y: rep.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB) else {
                fputs("FAIL: missing pixel at (\(x), \(y))\n", stderr)
                exit(1)
            }
            return color
        }

        // 1. Start in .idle
        assertCondition(appliedImages.count == 1, "expected initial applyIcon call in .idle, got \(appliedImages.count)")
        assertCondition(controller.currentKey == .idle, "expected initial key .idle")
        let idleRep = bitmap(from: appliedImages.last!)
        let idleDot = srgbPixel(in: idleRep, bottomLeftX: 774, y: 774)
        let idleTrack = srgbPixel(in: idleRep, bottomLeftX: 260, y: 184)
        assertCondition(idleDot.redComponent > 0.9 && idleDot.greenComponent > 0.9 && idleDot.blueComponent > 0.9,
                        "idle pixel (774,774) must be light, got \(idleDot)")
        assertCondition(idleTrack.redComponent > 0.9 && idleTrack.greenComponent > 0.9 && idleTrack.blueComponent > 0.9,
                        "idle pixel (260,184) must be light, got \(idleTrack)")

        // 2. recording = true takes priority even during active live transcription
        let meetingID = UUID()
        state.meetings = [Meeting(id: meetingID)]
        state.processingID = meetingID
        state.liveStatus = "Готовлю черновик"
        state.recording = true
        settleMainQueue()
        assertCondition(
            controller.currentKey == .recording(pulseFrame: 0),
            "recording must take priority over live transcription and start on pulse frame 0"
        )
        assertCondition(appliedImages.count == 2, "expected applyIcon count 2 for .recording, got \(appliedImages.count)")
        let recRep = bitmap(from: appliedImages.last!)
        let recDot = srgbPixel(in: recRep, bottomLeftX: 774, y: 774)
        assertCondition(recDot.redComponent > 0.75 && recDot.greenComponent < 0.25 && recDot.blueComponent < 0.25,
                        "recording pixel (774,774) must be red, got \(recDot)")

        // 3. recording = false + batch branch (progress = 0.5 -> step 25)
        state.recording = false
        state.liveStatus = ""
        state.phase = "Распознаю"
        state.progress = 0.5
        settleMainQueue()
        assertCondition(controller.currentKey == .transcribing(step: 25), "expected .transcribing(step: 25)")
        assertCondition(appliedImages.count == 3, "expected applyIcon count 3 for batch 0.5, got \(appliedImages.count)")
        let batch50Rep = bitmap(from: appliedImages.last!)
        let batch50Fill = srgbPixel(in: batch50Rep, bottomLeftX: 260, y: 184)
        let batch50Track = srgbPixel(in: batch50Rep, bottomLeftX: 760, y: 184)
        assertCondition(batch50Fill.greenComponent > 0.55 && batch50Fill.redComponent < 0.35,
                        "batch 0.5 pixel (260,184) must be green, got \(batch50Fill)")
        assertCondition(batch50Track.redComponent > 0.75 && batch50Track.greenComponent > 0.75 && batch50Track.blueComponent > 0.8,
                        "batch 0.5 pixel (760,184) must be gray track, got \(batch50Track)")

        // 4. Minor progress update inside the same 2% step must not re-apply the icon
        state.progress = 0.502
        settleMainQueue()
        assertCondition(controller.currentKey == .transcribing(step: 25), "expected deduplicated step 25")
        assertCondition(appliedImages.count == 3, "minor progress 0.502 must not call applyIcon")

        // 5. Meaningful progress update to 0.95 fills the right end of the bar
        state.progress = 0.95
        settleMainQueue()
        assertCondition(controller.currentKey == .transcribing(step: 48), "expected .transcribing(step: 48)")
        assertCondition(appliedImages.count == 4, "expected applyIcon count 4 for 0.95, got \(appliedImages.count)")
        let batch95Rep = bitmap(from: appliedImages.last!)
        let batch95Fill = srgbPixel(in: batch95Rep, bottomLeftX: 760, y: 184)
        assertCondition(batch95Fill.greenComponent > 0.55 && batch95Fill.redComponent < 0.35,
                        "batch 0.95 pixel (760,184) must be green, got \(batch95Fill)")

        // 6. Live branch (liveStatus + liveAudioProgress = 0.7 -> step 35)
        state.simulatedLiveProgressByID[meetingID] = 0.7
        state.liveStatus = "Завершаю расшифровку"
        settleMainQueue()
        assertCondition(controller.currentKey == .transcribing(step: 35), "expected .transcribing(step: 35)")
        assertCondition(appliedImages.count == 5, "expected applyIcon count 5 for live 0.7, got \(appliedImages.count)")

        // 7. Live finish ("Собираю расшифровку" with nil audio progress -> step 50)
        state.simulatedLiveProgressByID.removeValue(forKey: meetingID)
        state.liveStatus = "Собираю расшифровку"
        settleMainQueue()
        assertCondition(controller.currentKey == .transcribing(step: 50), "expected .transcribing(step: 50)")
        assertCondition(appliedImages.count == 6, "expected applyIcon count 6 for live finish, got \(appliedImages.count)")

        // 8. Clear processingID -> return to .idle
        state.processingID = nil
        state.liveStatus = ""
        state.phase = ""
        settleMainQueue()
        assertCondition(controller.currentKey == .idle, "expected return to .idle")
        assertCondition(appliedImages.count == 7, "expected applyIcon count 7 on return to .idle, got \(appliedImages.count)")

        // 9. After invalidate(), state mutations must not call applyIcon
        controller.invalidate()
        state.recording = true
        state.processingID = meetingID
        state.progress = 0.4
        settleMainQueue()
        assertCondition(appliedImages.count == 7, "invalidate() must stop future applyIcon calls")

        // 10. Deterministic pulse cycle, pause deduplication, Reduce Motion, and stop/invalidate guards
        let pulseState = AppState()
        var reduceMotion = false
        var pulseImages: [NSImage] = []
        let pulseController = DockIconController(
            state: pulseState,
            bars: BrandMark.bars,
            baseIdleImage: baseIdleImage,
            reduceMotionProvider: { reduceMotion },
            enablePulseTimer: false,
            applyIcon: { image in
                pulseImages.append(image)
            }
        )
        assertCondition(pulseController.currentKey == .idle, "pulse probe must start in .idle")
        assertCondition(pulseImages.count == 1, "expected 1 applyIcon call in initial .idle")

        pulseState.recording = true
        settleMainQueue()
        assertCondition(pulseController.currentKey == .recording(pulseFrame: 0), "expected initial pulse frame 0")
        assertCondition(pulseImages.count == 2, "expected applyIcon count 2 on recording start")

        for expectedTick in 1...8 {
            pulseController.advancePulseTick()
            assertCondition(
                pulseController.currentKey == .recording(pulseFrame: expectedTick),
                "expected pulse frame \(expectedTick), got \(String(describing: pulseController.currentKey))"
            )
        }
        assertCondition(pulseImages.count == 10, "expected 10 applyIcon calls at tick 8, got \(pulseImages.count)")

        let frame8Ring = DockIconRecordingPulse.ringStyle(forFrame: 8)!
        let ringSampleX = Int((774.0 - frame8Ring.radius).rounded())
        let frame8Rep = bitmap(from: pulseImages.last!)
        let frame8RingPixel = srgbPixel(in: frame8Rep, bottomLeftX: ringSampleX, y: 774)
        assertCondition(
            frame8RingPixel.redComponent > 0.85 && (frame8RingPixel.redComponent - frame8RingPixel.blueComponent) > 0.12,
            "pulse frame 8 pixel (\(ringSampleX),774) must show red ring tint over light tile, got \(frame8RingPixel)"
        )

        for expectedTick in 9...17 {
            pulseController.advancePulseTick()
            assertCondition(
                pulseController.currentKey == .recording(pulseFrame: expectedTick),
                "expected pulse frame \(expectedTick)"
            )
        }
        // Tick 18 enters pause (pulseFrame: nil)
        pulseController.advancePulseTick()
        assertCondition(pulseController.currentKey == .recording(pulseFrame: nil), "tick 18 must enter pause (nil)")
        let countAtPause = pulseImages.count
        let pauseRep = bitmap(from: pulseImages.last!)
        let pauseRingPixel = srgbPixel(in: pauseRep, bottomLeftX: ringSampleX, y: 774)
        assertCondition(
            pauseRingPixel.redComponent > 0.95 && abs(pauseRingPixel.redComponent - pauseRingPixel.blueComponent) < 0.02,
            "pause pixel (\(ringSampleX),774) must be neutral light tile, got \(pauseRingPixel)"
        )

        // Ticks 19..24 stay in pause and must NOT invoke applyIcon
        for _ in 19...24 {
            pulseController.advancePulseTick()
            assertCondition(pulseController.currentKey == .recording(pulseFrame: nil), "pause ticks must keep nil frame")
            assertCondition(pulseImages.count == countAtPause, "pause ticks must deduplicate applyIcon calls")
        }

        // Tick 25 wraps into a new cycle at frame 0
        pulseController.advancePulseTick()
        assertCondition(pulseController.currentKey == .recording(pulseFrame: 0), "tick 25 must wrap to pulse frame 0")
        assertCondition(pulseImages.count == countAtPause + 1, "tick 25 must apply frame 0")

        // Reduce Motion disables pulsing immediately and ignores advancePulseTick()
        reduceMotion = true
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        settleMainQueue()
        assertCondition(
            pulseController.currentKey == .recording(pulseFrame: nil),
            "Reduce Motion must switch recording to static pulseFrame: nil"
        )
        let countAtReduceMotion = pulseImages.count
        pulseController.advancePulseTick()
        pulseController.advancePulseTick()
        assertCondition(
            pulseController.currentKey == .recording(pulseFrame: nil),
            "advancePulseTick() must not change frame under Reduce Motion"
        )
        assertCondition(
            pulseImages.count == countAtReduceMotion,
            "advancePulseTick() must not call applyIcon under Reduce Motion"
        )

        // Leaving recording stops pulsing
        reduceMotion = false
        pulseState.recording = false
        settleMainQueue()
        assertCondition(pulseController.currentKey == .idle, "stopping recording must return to .idle")
        let countAtIdle = pulseImages.count
        pulseController.advancePulseTick()
        assertCondition(pulseController.currentKey == .idle, "advancePulseTick() outside recording must stay .idle")
        assertCondition(pulseImages.count == countAtIdle, "advancePulseTick() outside recording must not call applyIcon")

        // Also check starting recording with Reduce Motion already enabled
        reduceMotion = true
        pulseState.recording = true
        settleMainQueue()
        assertCondition(
            pulseController.currentKey == .recording(pulseFrame: nil),
            "recording with Reduce Motion enabled must stay at pulseFrame: nil"
        )
        let countWhileReduced = pulseImages.count
        pulseController.advancePulseTick()
        assertCondition(pulseImages.count == countWhileReduced, "Reduce Motion must block ticks from start")

        // invalidate() stops pulse and future updates
        reduceMotion = false
        pulseController.invalidate()
        pulseController.advancePulseTick()
        pulseState.recording = false
        settleMainQueue()
        assertCondition(pulseImages.count == countWhileReduced, "invalidate() must stop all pulse and state updates")

        if let index = CommandLine.arguments.firstIndex(of: "--render") {
            guard CommandLine.arguments.indices.contains(index + 1) else {
                fputs("FAIL: --render requires an output directory argument\n", stderr)
                exit(1)
            }
            let outputDir = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
            renderPreviews(to: outputDir, baseIdleImage: baseIdleImage!, bitmapFrom: bitmap(from:))
        }

        print("DOCK_ICON_PROBE_OK idle recording pulse transcribing_dedup live_branch invalidate")
    }

    @MainActor
    private static func renderPreviews(
        to outputDir: URL,
        baseIdleImage: NSImage,
        bitmapFrom: (NSImage) -> NSBitmapImageRep
    ) {
        try! FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        func writePNG(_ rep: NSBitmapImageRep, name: String) {
            let url = outputDir.appendingPathComponent(name)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                fputs("FAIL: unable to encode PNG for \(name)\n", stderr)
                exit(1)
            }
            try! data.write(to: url)
            print("RENDERED \(url.path)")
        }

        let idleImage = DockIconRenderer.image(for: .idle, bars: BrandMark.bars, baseIdleImage: baseIdleImage)
        let recordingImage = DockIconRenderer.image(
            for: .recording(pulseFrame: nil),
            bars: BrandMark.bars,
            baseIdleImage: baseIdleImage
        )
        let key25 = DockIconState.transcribing(progress: 0.25).renderKey
        let key65 = DockIconState.transcribing(progress: 0.65).renderKey
        let key70 = DockIconState.transcribing(progress: 0.70).renderKey
        let key100 = DockIconState.transcribing(progress: 1.0).renderKey

        let image25 = DockIconRenderer.image(for: key25, bars: BrandMark.bars, baseIdleImage: baseIdleImage)
        let image65 = DockIconRenderer.image(for: key65, bars: BrandMark.bars, baseIdleImage: baseIdleImage)
        let image70 = DockIconRenderer.image(for: key70, bars: BrandMark.bars, baseIdleImage: baseIdleImage)
        let image100 = DockIconRenderer.image(for: key100, bars: BrandMark.bars, baseIdleImage: baseIdleImage)

        writePNG(bitmapFrom(idleImage), name: "idle.png")
        writePNG(bitmapFrom(recordingImage), name: "recording.png")
        writePNG(bitmapFrom(image25), name: "transcribing-25.png")
        writePNG(bitmapFrom(image65), name: "transcribing-65.png")
        writePNG(bitmapFrom(image100), name: "transcribing-100.png")

        let sheetRep = renderPreviewSheet(items: [
            ("Покой", idleImage),
            ("Запись D1", recordingImage),
            ("Расшифровка 25%", image25),
            ("Расшифровка 70%", image70),
        ])
        writePNG(sheetRep, name: "sheet.png")

        let pulseSpecs: [(String, Int?)] = [
            ("Кадр 0", 0),
            ("Кадр 4", 4),
            ("Кадр 9", 9),
            ("Кадр 14", 14),
            ("Пауза", nil),
        ]
        let pulseFrames = pulseSpecs.map { label, frame in
            (
                label,
                DockIconRenderer.image(
                    for: .recording(pulseFrame: frame),
                    bars: BrandMark.bars,
                    baseIdleImage: baseIdleImage,
                    pixelSize: 512
                )
            )
        }
        let pulseSheetRep = renderPreviewSheet(
            items: pulseFrames,
            largeSize: 160,
            largeSpacing: 32,
            largeY: 280
        )
        writePNG(pulseSheetRep, name: "pulse-sheet.png")
    }

    private static func renderPreviewSheet(
        items: [(String, NSImage)],
        largeSize: CGFloat = 192,
        largeSpacing: CGFloat = 44,
        largeY: CGFloat = 264
    ) -> NSBitmapImageRep {
        let widthPt: CGFloat = 1040
        let heightPt: CGFloat = 520
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(widthPt * scale),
            pixelsHigh: Int(heightPt * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: scale, y: scale)

            NSColor(srgbRed: 0.961, green: 0.969, blue: 0.980, alpha: 1.0).setFill()
            NSRect(x: 0, y: 0, width: widthPt, height: heightPt).fill()

            let totalLargeWidth = CGFloat(items.count) * largeSize + CGFloat(items.count - 1) * largeSpacing
            let startX = (widthPt - totalLargeWidth) / 2

            let labelStyle = NSMutableParagraphStyle()
            labelStyle.alignment = .center
            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(srgbRed: 0.192, green: 0.212, blue: 0.235, alpha: 1.0),
                .paragraphStyle: labelStyle,
            ]

            for (index, item) in items.enumerated() {
                let x = startX + CGFloat(index) * (largeSize + largeSpacing)
                item.1.draw(
                    in: NSRect(x: x, y: largeY, width: largeSize, height: largeSize),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )
                let labelRect = NSRect(x: x - 12, y: largeY - 28, width: largeSize + 24, height: 20)
                (item.0 as NSString).draw(in: labelRect, withAttributes: labelAttributes)
            }

            let dockIconSize: CGFloat = 48
            let dockIconSpacing: CGFloat = 12
            let dockPadX: CGFloat = 18
            let dockPadY: CGFloat = 14
            let pillWidth = dockPadX * 2 + CGFloat(items.count) * dockIconSize + CGFloat(items.count - 1) * dockIconSpacing
            let pillHeight = dockPadY * 2 + dockIconSize
            let pillGap: CGFloat = 40
            let pillsStartX = (widthPt - (pillWidth * 2 + pillGap)) / 2
            let pillY: CGFloat = 86

            let docks: [(title: String, x: CGFloat, fill: NSColor, stroke: NSColor)] = [
                (
                    "Светлый Dock (48×48 pt @2x)",
                    pillsStartX,
                    NSColor(white: 0.93, alpha: 0.95),
                    NSColor(white: 0.80, alpha: 0.95)
                ),
                (
                    "Тёмный Dock (48×48 pt @2x)",
                    pillsStartX + pillWidth + pillGap,
                    NSColor(srgbRed: 0.137, green: 0.149, blue: 0.173, alpha: 0.96),
                    NSColor(white: 1.0, alpha: 0.16)
                ),
            ]

            for dock in docks {
                let pillRect = NSRect(x: dock.x, y: pillY, width: pillWidth, height: pillHeight)
                let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 18, yRadius: 18)
                dock.fill.setFill()
                pillPath.fill()
                dock.stroke.setStroke()
                pillPath.lineWidth = 1
                pillPath.stroke()

                for (index, item) in items.enumerated() {
                    let iconX = dock.x + dockPadX + CGFloat(index) * (dockIconSize + dockIconSpacing)
                    let iconY = pillY + dockPadY
                    item.1.draw(
                        in: NSRect(x: iconX, y: iconY, width: dockIconSize, height: dockIconSize),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0
                    )
                }

                let captionRect = NSRect(x: dock.x, y: pillY - 28, width: pillWidth, height: 18)
                (dock.title as NSString).draw(in: captionRect, withAttributes: labelAttributes)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        rep.size = NSSize(width: widthPt, height: heightPt)
        return rep
    }
}
