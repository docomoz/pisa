import AVFoundation
import Combine
import SwiftUI

struct SavedAudioPlayer: View {
    private struct PrepareKey: Equatable {
        let meetingID: UUID
        let sources: [RecordingAudioSource]
    }

    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let meetingID: UUID
    let sources: [RecordingAudioSource]
    var isInline = false

    @State private var item: AVPlayerItem?
    @State private var duration: TimeInterval = 0
    @State private var position: TimeInterval = 0
    @State private var isPlaying = false
    @State private var playbackSpeed: PlaybackSpeed = .normal
    @State private var playbackReported = false
    @State private var peaks: [Float]? // nil while loading, empty if samples could not be read
    @State private var playbackUnavailable = false
    @State private var pendingGlobalPlayback = false
    @State private var timeObserver: Any?
    @GestureState private var dragPosition: TimeInterval?

    private var player: AVPlayer { state.savedAudioPlayer }
    private var shownPosition: TimeInterval { dragPosition ?? position }
    private var displayedPeaks: [Float]? {
        peaks ?? state.cachedWaveform(for: meetingID, sources: sources)?.peaks
    }

    var body: some View {
        VStack(spacing: PisaDesign.Spacing.none) {
            if !playbackUnavailable {
                VStack(spacing: PisaDesign.Spacing.inline) {
                    timeline
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        HStack(spacing: PisaDesign.Spacing.section) {
                            HStack(spacing: PisaDesign.Spacing.inline) {
                                let playLabel = isPlaying ? "Пауза" : "Воспроизвести"
                                Button(action: togglePlayback) {
                                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                        .textStyle(PisaDesign.Typography.detailMedium)
                                        .frame(width: PisaDesign.Metrics.labelIconWidth)
                                }
                                .actionButton(size: .small)
                                .accessibilityLabel(playLabel)
                                .screenHelp(playLabel)
                                skipButton("Назад на 15 секунд", icon: "gobackward.15", seconds: -15)
                                skipButton("Вперёд на 15 секунд", icon: "goforward.15", seconds: 15)
                            }
                            speedSelector
                        }
                        Spacer(minLength: PisaDesign.Spacing.inline)
                        HStack(spacing: PisaDesign.Spacing.compact) {
                            screenText(verbatim: recordingTimecode(shownPosition)).foregroundStyle(Color.ink)
                            screenText("/")
                            screenText(verbatim: recordingTimecode(duration))
                        }
                        .textStyle(PisaDesign.Typography.code)
                        .foregroundStyle(Color.mutedInk)
                        .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, isInline ? PisaDesign.Spacing.none : PisaDesign.Spacing.related)
                .disabled(item == nil || state.recording || state.starting)
                if !isInline { Divider() }
            }
        }
        .task(id: PrepareKey(meetingID: meetingID, sources: sources)) { await prepare() }
        .onAppear {
            if state.pendingAutoPlayMeetingID == meetingID {
                pendingGlobalPlayback = true
                state.pendingAutoPlayMeetingID = nil
            }
        }
        .onChange(of: state.savedAudioPlaybackTrigger) { _, _ in
            guard meetingID == state.selected?.id else { return }
            if let item, player.currentItem === item { togglePlayback() }
            else { pendingGlobalPlayback = true }
        }
        .onDisappear { reset() }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { status in
            isPlaying = item != nil && player.currentItem === item && status != .paused
            if status == .playing, isPlaying, !playbackReported {
                playbackReported = true
                Analytics.feature(.recordingPlayed)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main)) { notification in
            if let item, notification.object as? AVPlayerItem === item { position = duration }
        }
    }

    private var speedSelector: some View {
        HStack(spacing: PisaDesign.Spacing.none) {
            ForEach(PlaybackSpeed.allCases, id: \.self) { speed in
                Button {
                    guard speed != playbackSpeed else { return }
                    playbackSpeed = speed
                    Analytics.playbackSpeedChanged(speed)
                    if player.currentItem === item && player.timeControlStatus != .paused {
                        player.rate = speed.rate
                    }
                } label: {
                    screenText(verbatim: speed.rawValue)
                        .textStyle(PisaDesign.Typography.detailMedium)
                        .padding(.horizontal, PisaDesign.Spacing.inline)
                        .frame(minHeight: PisaDesign.Metrics.smallHeight)
                        .background(playbackSpeed == speed ? PisaDesign.Colors.secondaryAction : .clear,
                                    in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                }
                .shapeAwarePlainButton()
                .accessibilityLabel("Скорость воспроизведения \(speed.rawValue)")
                .accessibilityAddTraits(playbackSpeed == speed ? .isSelected : [])
            }
        }
    }

    private var timeline: some View {
        let fraction = duration > 0 ? shownPosition / duration : 0
        let activePeaks = displayedPeaks
        return GeometryReader { geometry in
            ZStack {
                if let activePeaks {
                    Canvas { context, size in
                        Self.drawWaveform(context, size: size, peaks: activePeaks, fraction: fraction, showsPlayhead: false)
                    }
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                } else {
                    LoadingWaveform()
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                Canvas { context, size in
                    Self.drawPlayhead(context, size: size, x: Self.playheadPosition(width: size.width, fraction: fraction))
                }
                .zIndex(1)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: activePeaks != nil)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragPosition) { value, position, _ in
                    position = time(at: value.location.x, width: geometry.size.width)
                }
                .onEnded { seek(to: time(at: $0.location.x, width: geometry.size.width)) })
        }
        .frame(height: 56)
        .measuredForInterfaceTest(.waveform)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { seek(to: position - 5); return .handled }
        .onKeyPress(.rightArrow) { seek(to: position + 5); return .handled }
        .pointingHandCursor()
        .accessibilityRepresentation {
            if duration > 0 {
                Slider(value: Binding(get: { shownPosition }, set: seek(to:)), in: 0...duration) {
                    screenText("Позиция воспроизведения")
                }
                .accessibilityValue("\(recordingTimecode(shownPosition)) из \(recordingTimecode(duration))")
            }
        }
    }

    private func skipButton(_ label: String, icon: String, seconds: TimeInterval) -> some View {
        Button { seek(to: position + seconds) } label: {
            Image(systemName: icon)
                .textStyle(PisaDesign.Typography.detailMedium)
                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
        }
        .shapeAwarePlainButton()
        .accessibilityLabel(label)
        .screenHelp(label)
    }

    static func drawWaveform(
        _ context: GraphicsContext, size: CGSize, peaks: [Float], fraction: Double, showsPlayhead: Bool = true
    ) {
        guard size.width > 0 else { return }
        let center = size.height / 2
        let cursor = playheadPosition(width: size.width, fraction: fraction)
        var played = Path()
        var remaining = Path()
        if peaks.isEmpty {
            played.move(to: CGPoint(x: 0, y: center))
            played.addLine(to: CGPoint(x: cursor, y: center))
            remaining.move(to: CGPoint(x: cursor, y: center))
            remaining.addLine(to: CGPoint(x: size.width, y: center))
        } else {
            let count = min(peaks.count, max(1, Int(size.width / 3)))
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let bins = (index * peaks.count / count)..<((index + 1) * peaks.count / count)
                let peak = CGFloat(peaks[bins].max() ?? 0)
                let halfHeight = max(1, peak * (center - 5))
                let x = (CGFloat(index) + 0.5) * step
                let start = CGPoint(x: x, y: center - halfHeight)
                let end = CGPoint(x: x, y: center + halfHeight)
                if x <= cursor && fraction > 0 {
                    played.move(to: start)
                    played.addLine(to: end)
                } else {
                    remaining.move(to: start)
                    remaining.addLine(to: end)
                }
            }
        }
        let style = StrokeStyle(lineWidth: 1.5, lineCap: .round)
        context.stroke(remaining, with: .color(PisaDesign.Colors.waveformRemaining), style: style)
        context.stroke(played, with: .color(Color.moss), style: style)
        if showsPlayhead { drawPlayhead(context, size: size, x: cursor) }
    }

    private static func playheadPosition(width: CGFloat, fraction: Double) -> CGFloat {
        min(width - 1, max(1, width * fraction))
    }

    private static func drawPlayhead(_ context: GraphicsContext, size: CGSize, x: CGFloat) {
        guard size.width > 0 else { return }
        var head = Path()
        head.move(to: CGPoint(x: x, y: 2))
        head.addLine(to: CGPoint(x: x, y: size.height - 2))
        context.stroke(head, with: .color(Color.moss), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return 0 }
        return min(1, max(0, x / width)) * duration
    }

    private func togglePlayback() {
        guard let item, player.currentItem === item, !state.recording, !state.starting else { return }
        if player.timeControlStatus != .paused {
            player.pause()
        } else {
            state.stopPlayback()
            if position >= duration { seek(to: 0) }
            player.playImmediately(atRate: playbackSpeed.rate)
        }
    }

    private func seek(to time: TimeInterval) {
        guard let item, player.currentItem === item, !state.recording, !state.starting else { return }
        position = min(duration, max(0, time))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func prepare() async {
        let preloaded = state.cachedWaveform(for: meetingID, sources: sources)
        reset(initialPeaks: preloaded?.peaks)
        let meetingID = self.meetingID
        let sources = self.sources
        let library = state.library

        async let playbackTask = MeetingAudioExport.preparePlayback(sources)
        async let diskCachedTask: CachedWaveform? = {
            if let preloaded { return preloaded }
            return await Task.detached(priority: .userInitiated) {
                AudioFileWaveform.loadCached(meetingID: meetingID, sources: sources, in: library)
            }.value
        }()

        let diskCached = await diskCachedTask
        if let diskCached, !Task.isCancelled {
            peaks = diskCached.peaks
            state.storeCachedWaveform(diskCached, for: meetingID)
        }

        let recording = await playbackTask
        guard !Task.isCancelled else { return }
        guard let recording else {
            playbackUnavailable = true
            return
        }
        let preparedItem = AVPlayerItem(asset: recording.asset)
        duration = recording.duration
        item = preparedItem
        player.replaceCurrentItem(with: preparedItem)
        if pendingGlobalPlayback {
            pendingGlobalPlayback = false
            player.playImmediately(atRate: playbackSpeed.rate)
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { time in
            MainActor.assumeIsolated {
                guard player.currentItem === preparedItem, time.seconds.isFinite else { return }
                position = min(duration, max(0, time.seconds))
            }
        }

        if let diskCached,
           let recordingFingerprints = AudioFileWaveform.cachedFingerprints(for: recording.sources),
           diskCached.matches(sources: recordingFingerprints, duration: recording.duration) {
            peaks = diskCached.peaks
            state.storeCachedWaveform(diskCached, for: meetingID)
            return
        }

        let result = await AudioFileWaveform.loadWithCache(
            meetingID: meetingID,
            from: recording.sources,
            duration: recording.duration,
            in: library
        )
        guard !Task.isCancelled else { return }
        peaks = result.peaks
        if let saved = result.cached {
            state.storeCachedWaveform(saved, for: meetingID)
        }
    }

    private func reset(initialPeaks: [Float]? = nil) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let item, player.currentItem === item {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        item = nil
        duration = 0
        position = 0
        isPlaying = false
        playbackSpeed = .normal
        playbackReported = false
        peaks = initialPeaks
        playbackUnavailable = false
    }
}

private struct LoadingWaveform: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearedAt = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(appearedAt)
            let opacity = reduceMotion ? 1 : 0.85 + 0.15 * cos(2 * .pi * elapsed / 1.5)
            Canvas { context, size in
                Self.draw(context, size: size)
            }
            .opacity(opacity)
        }
    }

    private static func draw(_ context: GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let markSpacing = min(51, size.width / 5)
        let opening = markSpacing * 1.47
        var wave = Path()
        for x in stride(from: 4.5, to: size.width, by: 3) {
            let distance = abs(x - center.x) - opening
            guard distance > 0 else { continue }
            let step = x / 3
            let amplitude = 12 + 5.5 * cos(step * 0.22) + 2.5 * sin(step * 0.84) + 1.5 * cos(step * 1.89)
            let halfHeight = 2 + (amplitude / 2) * min(1, distance / 14)
            wave.move(to: CGPoint(x: x, y: center.y - halfHeight))
            wave.addLine(to: CGPoint(x: x, y: center.y + halfHeight))
        }
        context.stroke(wave, with: .color(PisaDesign.Colors.waveformLoading),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

        for index in -1...1 {
            let scale = (index == 0 ? 28.0 : 19.0) / 600 * (markSpacing / 51)
            let markX = center.x + CGFloat(index) * markSpacing
            let ink = index == 0 ? PisaDesign.Colors.waveformLoadingMark : PisaDesign.Colors.waveformLoadingSideMark
            for bar in BrandMark.bars {
                let rect = CGRect(x: markX + (bar[0] - 512) * scale,
                                  y: center.y + (512 - bar[1] - bar[3]) * scale,
                                  width: bar[2] * scale, height: bar[3] * scale)
                context.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: .color(ink))
            }
        }
    }
}
