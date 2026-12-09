import AVFoundation
import Combine
import SwiftUI

struct SavedAudioPlayer: View {
    enum Request: Equatable {
        case toggle
        case segment(id: UUID, time: TimeInterval)
        case seekAndPlay(segmentID: UUID?, time: TimeInterval)
    }

    private struct PrepareKey: Equatable {
        let meetingID: UUID
        let sources: [RecordingAudioSource]
    }

    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let meetingID: UUID
    let sources: [RecordingAudioSource]
    var isInline = false
    let transcript: TranscriptPlaybackSync
    let searchMatches: Set<UUID>
    @Binding var request: Request?
    @Binding var activeSegmentID: UUID?
    @Binding var isPlaying: Bool
    @Binding var followsTranscript: Bool
    let resumeFollowing: () -> Void
    @Binding var currentTime: TimeInterval

    init(
        meetingID: UUID,
        sources: [RecordingAudioSource],
        isInline: Bool = false,
        transcript: TranscriptPlaybackSync,
        searchMatches: Set<UUID>,
        request: Binding<Request?>,
        activeSegmentID: Binding<UUID?>,
        isPlaying: Binding<Bool>,
        followsTranscript: Binding<Bool>,
        resumeFollowing: @escaping () -> Void,
        currentTime: Binding<TimeInterval> = .constant(0)
    ) {
        self.meetingID = meetingID
        self.sources = sources
        self.isInline = isInline
        self.transcript = transcript
        self.searchMatches = searchMatches
        self._request = request
        self._activeSegmentID = activeSegmentID
        self._isPlaying = isPlaying
        self._followsTranscript = followsTranscript
        self.resumeFollowing = resumeFollowing
        self._currentTime = currentTime
    }

    @State private var item: AVPlayerItem?
    @State private var duration: TimeInterval = 0
    @State private var position: TimeInterval = 0
    @State private var hasPlaybackPosition = false
    @State private var pendingSeek: UUID?
    @State private var playbackSpeed: PlaybackSpeed = .normal
    @State private var playbackReported = false
    @State private var peaks: [Float]? // nil while loading, empty if samples could not be read
    @State private var playbackUnavailable = false
    @State private var timeObserver: Any?
    @State private var hoverFraction: Double?
    @State private var dragPosition: TimeInterval?

    private var player: AVPlayer { state.savedAudioPlayer }
    private var shownPosition: TimeInterval { dragPosition ?? position }
    private var currentSegmentID: UUID? {
        guard let item, player.currentItem === item, hasPlaybackPosition || dragPosition != nil else { return nil }
        return transcript.activeSegmentID(at: shownPosition)
    }
    private var displayedPeaks: [Float]? {
        peaks ?? state.cachedWaveform(for: meetingID, sources: sources)?.peaks
    }

    var body: some View {
        VStack(spacing: PisaDesign.Spacing.none) {
            if !playbackUnavailable {
                VStack(spacing: PisaDesign.Spacing.inline) {
                    timeline
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        HStack(spacing: PisaDesign.Spacing.related) {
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
                            if !transcript.isEmpty { followButton }
                        }
                        Spacer(minLength: PisaDesign.Spacing.inline)
                        HStack(spacing: PisaDesign.Spacing.compact) {
                            screenText(verbatim: recordingTimecode(shownPosition)).foregroundStyle(Color.ink)
                            screenText("/")
                            screenText(verbatim: recordingTimecode(duration))
                        }
                        .textStyle(PisaDesign.Typography.code)
                        .foregroundStyle(Color.mutedInk)
                        .fixedSize()
                        .accessibilityHidden(true)
                        .measuredForInterfaceTest(.savedAudioTimecodes)
                    }
                }
                .padding(.vertical, isInline ? PisaDesign.Spacing.none : PisaDesign.Spacing.related)
                .disabled(item == nil || state.recording || state.starting)
                if !isInline { Divider() }
            }
        }
        .task(id: PrepareKey(meetingID: meetingID, sources: sources)) { await prepare() }
        .onChange(of: request, initial: true) { _, _ in handleRequest() }
        .onChange(of: currentSegmentID) { _, id in
            if item != nil || id != nil {
                activeSegmentID = id
            }
        }
        .onChange(of: shownPosition, initial: true) { _, value in
            if currentTime != value { currentTime = value }
        }
        .onDisappear { reset() }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { _ in
            let status = player.timeControlStatus
            isPlaying = item != nil && player.currentItem === item && status != .paused
            if status == .playing, isPlaying, !playbackReported {
                playbackReported = true
                Analytics.feature(.recordingPlayed)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main)) { notification in
            if let item, notification.object as? AVPlayerItem === item, pendingSeek == nil { position = duration }
        }
    }

    private var followButton: some View {
        let label = followsTranscript ? "Приостановить слежение за расшифровкой" : "Следить за расшифровкой"
        return Button {
            if followsTranscript { followsTranscript = false }
            else { resumeFollowing() }
        } label: {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .textStyle(PisaDesign.Typography.detailMedium)
                .foregroundStyle(followsTranscript ? PisaDesign.Colors.actionInk : PisaDesign.Colors.mutedInk)
                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                .background(followsTranscript ? PisaDesign.Colors.secondaryAction : .clear,
                            in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
        .shapeAwarePlainButton()
        .accessibilityLabel(label)
        .accessibilityAddTraits(followsTranscript ? .isSelected : [])
        .screenHelp(label)
        .measuredForInterfaceTest(.savedAudioFollow(followsTranscript))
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
        return ZStack {
            if let activePeaks {
                Canvas { context, size in
                    Self.drawWaveform(context, size: size, peaks: activePeaks, fraction: fraction, showsPlayhead: false)
                }
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else {
                LoadingWaveform()
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
            WaveformAnnotations(transcript: transcript, searchMatches: searchMatches, duration: duration)
                .equatable()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Canvas { context, size in
                Self.drawPlayhead(context, size: size, x: Self.playheadPosition(width: size.width, fraction: fraction))
            }
            .allowsHitTesting(false)
            if let hoverFraction, duration > 0 {
                let hoverTime = hoverFraction * duration
                WaveformHover(fraction: hoverFraction, time: hoverTime, speaker: transcript.activeSegment(at: hoverTime)?.speaker)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            WaveformScrubber(
                onScrub: { fraction in dragPosition = fraction.map { $0 * duration } },
                onSelect: { fraction in selectPosition(fraction * duration) },
                onHover: { fraction in hoverFraction = fraction }
            )
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: activePeaks != nil)
        .frame(height: 56)
        .measuredForInterfaceTest(.waveform)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { selectPosition(position - 5); return .handled }
        .onKeyPress(.rightArrow) { selectPosition(position + 5); return .handled }
        .pointingHandCursor()
        .accessibilityRepresentation {
            if duration > 0 {
                Slider(value: Binding(get: { shownPosition }, set: selectPosition), in: 0...duration) {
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
        Self.fraction(at: x, width: width) * duration
    }

    private static func fraction(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(1, max(0, x / width))
    }

    private func handleRequest() {
        guard let request else { return }
        if playbackUnavailable {
            self.request = nil
            switch request {
            case .segment, .seekAndPlay:
                state.message = "Аудио этой встречи недоступно"
            case .toggle:
                break
            }
            return
        }
        guard let item, player.currentItem === item else { return }
        self.request = nil
        guard !state.recording, !state.starting else { return }
        switch request {
        case .toggle:
            togglePlayback()
        case .segment(let id, let time):
            guard time.isFinite, time < duration else {
                state.message = "Аудио этого фрагмента недоступно"
                return
            }
            if currentSegmentID == id, player.timeControlStatus != .paused {
                player.pause()
            } else {
                seek(to: time)
                startPlayback()
                Analytics.feature(.segmentPlayed)
            }
        case .seekAndPlay(let id, let time):
            guard time.isFinite, time < duration else {
                state.message = "Аудио этого фрагмента недоступно"
                return
            }
            seek(to: time)
            if let id { activeSegmentID = id }
            startPlayback()
        }
    }

    private func togglePlayback() {
        guard let item, player.currentItem === item, !state.recording, !state.starting else { return }
        if player.timeControlStatus != .paused {
            player.pause()
        } else {
            if position >= duration { seek(to: 0) }
            startPlayback()
        }
    }

    private func startPlayback() {
        state.stopPlayback()
        hasPlaybackPosition = true
        player.playImmediately(atRate: playbackSpeed.rate)
    }

    private func selectPosition(_ time: TimeInterval) {
        seek(to: time)
        resumeFollowing()
    }

    private func seek(to time: TimeInterval) {
        guard let item, player.currentItem === item, !state.recording, !state.starting, time.isFinite else { return }
        let seekID = UUID()
        pendingSeek = seekID
        position = min(duration, max(0, time))
        hasPlaybackPosition = true
        activeSegmentID = transcript.activeSegmentID(at: position)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                if pendingSeek == seekID { pendingSeek = nil }
            }
        }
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
            handleRequest()
            return
        }
        let preparedItem = AVPlayerItem(asset: recording.asset)
        duration = recording.duration
        item = preparedItem
        player.replaceCurrentItem(with: preparedItem)
        handleRequest()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { time in
            MainActor.assumeIsolated {
                guard player.currentItem === preparedItem, pendingSeek == nil, time.seconds.isFinite else { return }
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
        pendingSeek = nil
        hasPlaybackPosition = false
        switch request {
        case .segment(let id, _):
            activeSegmentID = id
        case .seekAndPlay(let id, _):
            activeSegmentID = id
        case .toggle, .none:
            activeSegmentID = nil
        }
        dragPosition = nil
        currentTime = 0
        hoverFraction = nil
        isPlaying = false
        playbackSpeed = .normal
        playbackReported = false
        peaks = initialPeaks
        playbackUnavailable = false
    }
}

private struct WaveformAnnotations: View, Equatable {
    let transcript: TranscriptPlaybackSync
    let searchMatches: Set<UUID>
    let duration: TimeInterval

    var body: some View {
        let projection = transcript.projection(duration: duration, matchingIDs: searchMatches)
        Canvas { context, size in
            let trackHeight: CGFloat = 3
            var local = Path()
            var other = Path()
            for interval in projection.speakerIntervals {
                let rect = CGRect(x: interval.range.lowerBound * size.width, y: size.height - trackHeight,
                                  width: (interval.range.upperBound - interval.range.lowerBound) * size.width,
                                  height: trackHeight)
                if interval.isLocalSpeaker { local.addRect(rect) }
                else { other.addRect(rect) }
            }
            context.fill(other, with: .color(PisaDesign.Colors.mutedInk.opacity(0.32)))
            context.fill(local, with: .color(PisaDesign.Colors.actionInk.opacity(0.65)))
            var matches = Path()
            var caps = Path()
            let capSize: CGFloat = 5
            for position in projection.searchPositions {
                let x = min(max(capSize / 2, position * size.width), size.width - capSize / 2)
                caps.addEllipse(in: CGRect(x: x - capSize / 2, y: PisaDesign.Spacing.hairline,
                                           width: capSize, height: capSize))
                matches.move(to: CGPoint(x: x, y: PisaDesign.Spacing.hairline + capSize / 2))
                matches.addLine(to: CGPoint(x: x, y: size.height - trackHeight - PisaDesign.Spacing.compact))
            }
            context.stroke(matches, with: .color(PisaDesign.Colors.warningStatusInk),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round))
            context.fill(caps, with: .color(PisaDesign.Colors.warningStatusInk))
        }
    }
}

struct WaveformHover: View {
    let fraction: Double
    let time: TimeInterval
    let speaker: String?

    var body: some View {
        Canvas { context, size in
            let x = min(max(0.5, fraction * size.width), size.width - 0.5)
            var guide = Path()
            guide.move(to: CGPoint(x: x, y: 0))
            guide.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(guide, with: .color(PisaDesign.Colors.mutedInk.opacity(0.75)), lineWidth: 1)
        }
        .overlay {
            WaveformHoverLabelLayout(fraction: fraction) {
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenText(verbatim: recordingTimecode(time)).monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    if let speaker, !speaker.isEmpty {
                        screenText("·")
                        screenText(speaker).lineLimit(1)
                    }
                }
                .textStyle(PisaDesign.Typography.footnoteMedium)
                .foregroundStyle(PisaDesign.Colors.ink)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .padding(.vertical, PisaDesign.Spacing.hairline)
                .background(PisaDesign.Colors.paper, in: Capsule())
                .overlay { Capsule().strokeBorder(PisaDesign.Colors.border) }
                .measuredForInterfaceTest(.waveformHover)
            }
        }
    }
}

private struct WaveformHoverLabelLayout: Layout {
    let fraction: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let label = subviews.first else { return }
        let size = label.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let x = min(max(0, fraction * bounds.width - size.width / 2), max(0, bounds.width - size.width))
        label.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + PisaDesign.Spacing.hairline),
                    anchor: .topLeading, proposal: ProposedViewSize(size))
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

private struct WaveformScrubber: NSViewRepresentable {
    let onScrub: (Double?) -> Void
    let onSelect: (Double) -> Void
    let onHover: (Double?) -> Void

    func makeNSView(context: Context) -> WaveformScrubberView {
        let view = WaveformScrubberView()
        view.onScrub = onScrub
        view.onSelect = onSelect
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: WaveformScrubberView, context: Context) {
        view.onScrub = onScrub
        view.onSelect = onSelect
        view.onHover = onHover
    }
}

private final class WaveformScrubberView: NSView {
    var onScrub: ((Double?) -> Void)?
    var onSelect: ((Double) -> Void)?
    var onHover: ((Double?) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isScrubbing = false
    private var isHovered = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func fraction(for event: NSEvent) -> Double {
        guard bounds.width > 0 else { return 0 }
        let point = convert(event.locationInWindow, from: nil)
        return min(1, max(0, Double(point.x / bounds.width)))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHover?(fraction(for: event))
    }

    override func mouseMoved(with event: NSEvent) {
        isHovered = true
        onHover?(fraction(for: event))
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isScrubbing { onHover?(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        isScrubbing = true
        let f = fraction(for: event)
        if isHovered { onHover?(f) }
        onScrub?(f)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isScrubbing else { return }
        let f = fraction(for: event)
        onHover?(f)
        onScrub?(f)
    }

    override func mouseUp(with event: NSEvent) {
        guard isScrubbing else { return }
        isScrubbing = false
        let f = fraction(for: event)
        onScrub?(nil)
        if !isHovered { onHover?(nil) }
        onSelect?(f)
    }
}
