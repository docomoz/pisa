import Foundation

/// Structured progress update emitted by the transcription pipeline.
/// `fraction` is the confirmed completed progress; `ceiling` is the upper bound
/// of the currently executing stage or unit of work for bounded intra-step pacing.
public struct TranscriptionProgressUpdate: Sendable, Equatable {
    public let fraction: Double
    public let ceiling: Double
    public let phase: String
    public let allowsCreep: Bool

    public init(fraction: Double, ceiling: Double? = nil, phase: String, allowsCreep: Bool = true) {
        let clampedFraction = Self.clamp(fraction)
        let rawCeiling = ceiling ?? clampedFraction
        let clampedCeiling = Self.clamp(max(clampedFraction, rawCeiling))
        self.fraction = clampedFraction
        self.ceiling = clampedFraction >= 1 ? 1 : min(0.99, clampedCeiling)
        self.phase = phase
        self.allowsCreep = allowsCreep && clampedFraction < 1 && self.ceiling > clampedFraction + 1e-6
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

/// Calibrated, monotonic progress ranges for every stage of batch transcription.
/// Keeps the first uncommitted checkpoint below 0.45 and the entire first pass
/// (including deferred Qwen verification) at or below 0.85 so resume invariants hold.
public struct BatchProgressScale: Sendable, Equatable {
    public let hasEchoCancellation: Bool
    public let contextualVerification: Bool

    /// Cap for uncommitted Phase B progress before the very first checkpoint write.
    public static let uncommittedFirstRangeCeiling = 0.44
    /// Default headroom for bounded intra-step creep inside a multi-item stage.
    public static let defaultStepHeadroom = 0.018

    public init(hasEchoCancellation: Bool, contextualVerification: Bool) {
        self.hasEchoCancellation = hasEchoCancellation
        self.contextualVerification = contextualVerification
    }

    public var echoRange: ClosedRange<Double> {
        hasEchoCancellation ? 0.0...0.08 : 0.0...0.0
    }

    public var preparationRange: ClosedRange<Double> {
        hasEchoCancellation ? 0.08...0.20 : 0.0...0.16
    }

    public var modelLoadRange: ClosedRange<Double> {
        let start = preparationRange.upperBound
        return start...(start + 0.02)
    }

    public var recognitionRange: ClosedRange<Double> {
        let start = modelLoadRange.upperBound
        let end = contextualVerification ? 0.70 : 0.86
        return start...end
    }

    public var verificationPrepRange: ClosedRange<Double> {
        let start = recognitionRange.upperBound
        return start...(start + 0.04)
    }

    public var deferredVerifyRange: ClosedRange<Double> {
        let start = verificationPrepRange.upperBound
        let end = contextualVerification ? 0.85 : 0.96
        return start...end
    }

    public var firstPassCompleteFraction: Double {
        contextualVerification ? 0.85 : 0.96
    }

    public var contextualRange: ClosedRange<Double> {
        contextualVerification ? 0.85...0.96 : 0.96...0.96
    }

    public var finalizationRange: ClosedRange<Double> {
        0.96...0.99
    }

    public func interpolate(_ range: ClosedRange<Double>, unit: Double) -> Double {
        let t: Double
        if !unit.isFinite { t = 0 }
        else { t = min(max(unit, 0), 1) }
        return range.lowerBound + (range.upperBound - range.lowerBound) * t
    }

    /// Computes a safe creep ceiling for an in-flight unit of work within `stageRange`.
    public func ceiling(from fraction: Double, stepEnd: Double, stageRange: ClosedRange<Double>,
                        cap: Double? = nil) -> Double {
        let maxBound = min(stageRange.upperBound, cap ?? stageRange.upperBound, 0.99)
        let candidate = max(stepEnd, min(maxBound, fraction + Self.defaultStepHeadroom))
        return max(fraction, min(maxBound, candidate))
    }
}

/// Smoothly advances displayed progress within the confirmed step's ceiling during
/// long atomic operations (model loading, slow Qwen decodes, quiet-mode pacing)
/// while guaranteeing monotonicity and never crossing stage or checkpoint ceilings.
public struct TranscriptionProgressPacer: Sendable, Equatable {
    public private(set) var displayed: Double = 0
    public private(set) var confirmed: Double = 0
    public private(set) var ceiling: Double = 0
    public private(set) var allowsCreep: Bool = false
    private var anchorDisplayed: Double = 0
    private var lastAdvanceTime: TimeInterval = 0

    /// Fraction of remaining headroom approached asymptotically during a single step.
    public static let asymptoteRatio = 0.92
    /// Exponential time constant (seconds) governing smooth intra-step advancement.
    public static let defaultTimeConstant: TimeInterval = 6.0

    public init(initial: Double = 0, at now: TimeInterval = 0) {
        reset(initial: initial, at: now)
    }

    public mutating func reset(initial: Double = 0, at now: TimeInterval = 0) {
        let clamped = Self.clamp(initial)
        displayed = clamped
        confirmed = clamped
        ceiling = clamped
        allowsCreep = false
        anchorDisplayed = clamped
        lastAdvanceTime = now
    }

    @discardableResult
    public mutating func receive(_ update: TranscriptionProgressUpdate, at now: TimeInterval) -> Double {
        receive(fraction: update.fraction, ceiling: update.ceiling, allowsCreep: update.allowsCreep, at: now)
    }

    @discardableResult
    public mutating func receive(fraction: Double, ceiling: Double? = nil, allowsCreep: Bool = true,
                                 at now: TimeInterval) -> Double {
        let clamped = Self.clamp(fraction)
        if clamped >= 1 {
            confirmed = 1
            self.ceiling = 1
            displayed = 1
            anchorDisplayed = 1
            self.allowsCreep = false
            lastAdvanceTime = now
            return displayed
        }
        let targetCeiling = Self.clamp(max(clamped, ceiling ?? clamped))
        let confirmedAdvanced = clamped > confirmed + 1e-6
        confirmed = max(confirmed, clamped)
        let boundedCeiling = max(confirmed, min(0.99, targetCeiling))
        let ceilingAdvanced = boundedCeiling > self.ceiling + 1e-6
        self.ceiling = max(self.ceiling, boundedCeiling)
        if confirmed > displayed {
            displayed = confirmed
        }
        self.allowsCreep = allowsCreep && self.ceiling > displayed + 1e-6
        if confirmedAdvanced || ceilingAdvanced || !self.allowsCreep {
            anchorDisplayed = displayed
            lastAdvanceTime = now
        }
        return displayed
    }

    public mutating func pause(at now: TimeInterval) {
        allowsCreep = false
        anchorDisplayed = displayed
        lastAdvanceTime = now
    }

    @discardableResult
    public mutating func tick(at now: TimeInterval, timeConstant: TimeInterval = defaultTimeConstant) -> Double {
        guard allowsCreep, ceiling > displayed + 1e-6 else { return displayed }
        let elapsed = max(0, now - lastAdvanceTime)
        guard elapsed > 0, timeConstant > 0 else { return displayed }
        let limit = min(0.99, anchorDisplayed + (ceiling - anchorDisplayed) * Self.asymptoteRatio)
        guard limit > displayed + 1e-7 else { return displayed }
        let eased = anchorDisplayed + (limit - anchorDisplayed) * (1 - exp(-elapsed / timeConstant))
        displayed = max(displayed, min(limit, eased))
        return displayed
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

/// Formatted remaining-time estimate shown in the transcription progress header.
public struct TranscriptionETA: Sendable, Equatable {
    public let seconds: TimeInterval
    public let displayText: String
    public let accessibilityText: String

    public init(seconds: TimeInterval, displayText: String, accessibilityText: String) {
        self.seconds = seconds
        self.displayText = displayText
        self.accessibilityText = accessibilityText
    }

    public static func format(seconds: TimeInterval) -> TranscriptionETA? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let rawMinutes = (seconds / 60).rounded(.up)
        guard rawMinutes <= Double(Int.max / 5) else { return nil }
        let totalMinutes = max(1, Int(rawMinutes))
        return fromMinutes(totalMinutes, seconds: seconds)
    }

    fileprivate static func fromMinutes(_ totalMinutes: Int, seconds: TimeInterval) -> TranscriptionETA? {
        guard totalMinutes >= 1, seconds.isFinite, seconds > 0 else { return nil }
        if totalMinutes < 60 {
            return TranscriptionETA(
                seconds: seconds,
                displayText: "~\(totalMinutes)\u{00A0}мин",
                accessibilityText: "Осталось около \(totalMinutes)\u{00A0}мин"
            )
        }
        let rounded = max(60, ((totalMinutes + 2) / 5) * 5)
        let hours = rounded / 60
        let mins = rounded % 60
        if mins == 0 {
            return TranscriptionETA(
                seconds: seconds,
                displayText: "~\(hours)\u{00A0}ч",
                accessibilityText: "Осталось около \(hours)\u{00A0}ч"
            )
        }
        return TranscriptionETA(
            seconds: seconds,
            displayText: "~\(hours)\u{00A0}ч\u{00A0}\(mins)\u{00A0}мин",
            accessibilityText: "Осталось около \(hours)\u{00A0}ч\u{00A0}\(mins)\u{00A0}мин"
        )
    }
}

/// Estimates remaining transcription time using a Bayesian duration prior blended
/// with active processing speed, exponential smoothing and upward hysteresis.
public struct TranscriptionETAEstimator: Sendable, Equatable {
    public private(set) var initialFraction: Double
    public private(set) var confirmedFraction: Double
    public private(set) var displayedFraction: Double
    public var audioDuration: TimeInterval?
    public var isTurbo: Bool
    public let isLiveFinish: Bool
    public private(set) var activeElapsed: TimeInterval = 0
    public private(set) var smoothedRemaining: Double?
    public private(set) var displayedMinutesBucket: Int?
    public private(set) var isPaused: Bool = false

    private var lastTimestamp: TimeInterval?

    public static let priorWeight = 0.15
    public static let smoothingTimeConstant: TimeInterval = 4.0
    public static let completionThreshold = 0.995
    public static let hysteresisGraceSeconds: TimeInterval = 20.0

    public init(
        initialFraction: Double = 0,
        audioDuration: TimeInterval? = nil,
        isTurbo: Bool = false,
        isLiveFinish: Bool = false,
        at now: TimeInterval = 0
    ) {
        let clamped = Self.clampFraction(initialFraction)
        self.initialFraction = clamped
        self.confirmedFraction = clamped
        self.displayedFraction = clamped
        self.audioDuration = audioDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.isTurbo = isTurbo
        self.isLiveFinish = isLiveFinish
        self.lastTimestamp = now.isFinite ? now : 0
    }

    public mutating func pause(at now: TimeInterval) {
        guard !isPaused else { return }
        _ = advanceClock(to: now)
        isPaused = true
    }

    public mutating func resume(at now: TimeInterval) {
        if isPaused {
            isPaused = false
            if now.isFinite {
                lastTimestamp = now
            }
        } else {
            _ = advanceClock(to: now)
        }
    }

    @discardableResult
    public mutating func update(
        confirmedFraction: Double,
        displayedFraction: Double,
        at now: TimeInterval
    ) -> TranscriptionETA? {
        let dt = advanceClock(to: now)
        let prevConfirmed = self.confirmedFraction
        let clampedConfirmed = max(self.confirmedFraction, Self.clampFraction(confirmedFraction))
        let clampedDisplayed = max(self.displayedFraction, max(clampedConfirmed, Self.clampFraction(displayedFraction)))
        self.confirmedFraction = clampedConfirmed
        self.displayedFraction = clampedDisplayed
        return computeETA(dt: dt, confirmedJump: clampedConfirmed - prevConfirmed)
    }

    @discardableResult
    public mutating func tick(at now: TimeInterval) -> TranscriptionETA? {
        let dt = advanceClock(to: now)
        return computeETA(dt: dt, confirmedJump: 0)
    }

    private mutating func advanceClock(to now: TimeInterval) -> TimeInterval {
        guard !isPaused, now.isFinite else { return 0 }
        let dt = lastTimestamp.map { max(0, now - $0) } ?? 0
        activeElapsed += dt
        lastTimestamp = now
        return dt
    }

    private mutating func computeETA(dt: TimeInterval, confirmedJump: Double) -> TranscriptionETA? {
        guard !isPaused else { return nil }
        guard displayedFraction < Self.completionThreshold else { return nil }

        let observedFraction = max(
            confirmedFraction,
            initialFraction + (displayedFraction - initialFraction) * 0.65
        )
        let delta = max(0, observedFraction - initialFraction)

        let rawRemaining: Double
        if let duration = audioDuration, duration.isFinite, duration > 0 {
            let priorFullSeconds: Double
            if isLiveFinish {
                priorFullSeconds = max(5, duration / 7.0 + 2.0)
            } else if isTurbo {
                priorFullSeconds = max(6, duration / 9.0 + 4.0)
            } else {
                priorFullSeconds = max(8, duration / 6.0 + 5.0)
            }
            let secondsPerUnit = (activeElapsed + Self.priorWeight * priorFullSeconds) / (delta + Self.priorWeight)
            rawRemaining = max(0, 1.0 - displayedFraction) * secondsPerUnit
        } else {
            guard displayedFraction > 0, activeElapsed >= 2.0, delta >= 0.03 else {
                return nil
            }
            let secondsPerUnit = activeElapsed / delta
            rawRemaining = max(0, 1.0 - displayedFraction) * secondsPerUnit
        }

        guard rawRemaining.isFinite, rawRemaining > 0 else { return nil }

        let smoothed: Double
        if let previous = smoothedRemaining {
            let alpha = dt > 0 ? 1.0 - exp(-dt / Self.smoothingTimeConstant) : 0
            var next = previous + alpha * (rawRemaining - previous)
            if confirmedJump >= 0.03 {
                next = min(next, rawRemaining * 1.1)
            }
            smoothed = next
        } else {
            smoothed = rawRemaining
        }
        smoothedRemaining = smoothed

        let rawMinutes = (smoothed / 60).rounded(.up)
        guard rawMinutes <= Double(Int.max / 5) else { return nil }
        let candidateMinutes = max(1, Int(rawMinutes))

        let resolvedMinutes: Int
        if let lastMinutes = displayedMinutesBucket {
            if candidateMinutes <= lastMinutes {
                resolvedMinutes = candidateMinutes
            } else if lastMinutes < 60 {
                let threshold = Double(lastMinutes * 60) + Self.hysteresisGraceSeconds
                resolvedMinutes = smoothed > threshold ? candidateMinutes : lastMinutes
            } else {
                let candidateRounded = max(60, ((candidateMinutes + 2) / 5) * 5)
                if candidateRounded <= lastMinutes {
                    resolvedMinutes = lastMinutes
                } else {
                    let threshold = Double((lastMinutes + 2) * 60) + Self.hysteresisGraceSeconds
                    resolvedMinutes = smoothed > threshold ? candidateRounded : lastMinutes
                }
            }
        } else {
            resolvedMinutes = candidateMinutes
        }

        displayedMinutesBucket = resolvedMinutes >= 60
            ? max(60, ((resolvedMinutes + 2) / 5) * 5)
            : resolvedMinutes
        return TranscriptionETA.fromMinutes(resolvedMinutes, seconds: smoothed)
    }

    private static func clampFraction(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}
