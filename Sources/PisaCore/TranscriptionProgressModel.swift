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
        self.fraction = boundedProgressFraction(fraction)
        let upperBound = self.fraction == 1 ? 1 : 0.99
        let requestedCeiling = ceiling ?? self.fraction
        self.ceiling = requestedCeiling.isFinite
            ? min(upperBound, max(self.fraction, requestedCeiling)) : self.fraction
        self.phase = phase
        self.allowsCreep = allowsCreep && self.fraction < 1 && self.ceiling > self.fraction + 1e-6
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
    public static let defaultStepHeadroom = 0.015
    /// Maximum share of remaining stage headroom allowed for intra-step creep.
    public static let remainingStageHeadroomShare = 0.25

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
        let end = contextualVerification ? 0.60 : 0.76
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
        let clampedFraction = boundedProgressFraction(fraction)
        let clampedStepEnd = boundedProgressFraction(stepEnd)
        let maxBound = min(boundedProgressFraction(stageRange.upperBound), cap.map(boundedProgressFraction) ?? 0.99, 0.99)
        let remaining = max(0, maxBound - clampedFraction)
        let headroom = min(Self.defaultStepHeadroom, remaining * Self.remainingStageHeadroomShare)
        let candidate = max(clampedStepEnd, clampedFraction + headroom)
        return min(maxBound, max(clampedFraction, candidate))
    }
}

/// Smoothly catches up to confirmed work, then uses the current step's headroom
/// to keep the display moving during long operations.
public struct TranscriptionProgressPacer: Sendable, Equatable {
    public private(set) var displayed: Double = 0
    public private(set) var confirmed: Double = 0
    public private(set) var ceiling: Double = 0
    public private(set) var allowsCreep: Bool = false
    private var hasReceivedUpdate = false
    private var isPaused = false
    private var lastTickTime: TimeInterval = 0
    private var lastConfirmedTime: TimeInterval = 0
    private static let defaultObservedRate = 0.0025
    private var observedRate = defaultObservedRate
    private var catchUpRate = 0.022

    /// Fraction of remaining headroom approached asymptotically during a single step.
    public static let asymptoteRatio = 0.95
    /// Time constant in seconds for the slowdown near the current step limit.
    public static let defaultTimeConstant: TimeInterval = 6.0

    public init(initial: Double = 0, at now: TimeInterval = 0) {
        reset(initial: initial, at: now)
    }

    public mutating func reset(initial: Double = 0, at now: TimeInterval = 0) {
        let clamped = boundedProgressFraction(initial)
        displayed = clamped
        confirmed = clamped
        ceiling = clamped
        allowsCreep = false
        hasReceivedUpdate = false
        isPaused = false
        lastTickTime = now.isFinite ? now : 0
        lastConfirmedTime = lastTickTime
        observedRate = Self.defaultObservedRate
        catchUpRate = 0.022
    }

    @discardableResult
    public mutating func receive(_ update: TranscriptionProgressUpdate, at now: TimeInterval) -> Double {
        guard now.isFinite else { return displayed }
        let timestamp = max(now, lastTickTime)
        let previousConfirmed = confirmed
        let previousCeiling = self.ceiling
        let wasCreeping = self.allowsCreep
        if isPaused {
            lastTickTime = timestamp
            lastConfirmedTime = timestamp
        }
        confirmed = max(confirmed, update.fraction)
        self.ceiling = max(confirmed, update.ceiling)
        self.allowsCreep = update.allowsCreep && self.ceiling > confirmed + 1e-6

        if !hasReceivedUpdate || confirmed == 1 {
            displayed = confirmed
            lastConfirmedTime = timestamp
            lastTickTime = timestamp
            hasReceivedUpdate = true
        } else if confirmed > previousConfirmed {
            let elapsed = timestamp - lastConfirmedTime
            if !isPaused, elapsed > 0 {
                let rate = min(0.012, max(0.0015, (confirmed - previousConfirmed) / elapsed))
                observedRate += (rate - observedRate) * 0.2
            }
            lastConfirmedTime = timestamp
            // Hold the chosen speed until new work is confirmed, so large jumps
            // finish in finite time and a delayed report never spends idle time.
            catchUpRate = min(0.12, max(0.022, (confirmed - displayed) / 1.25))
            if previousConfirmed <= displayed { lastTickTime = timestamp }
        } else if self.allowsCreep && (!wasCreeping || previousCeiling <= displayed) {
            lastTickTime = timestamp
        }
        isPaused = false
        return displayed
    }

    @discardableResult
    public mutating func receive(fraction: Double, ceiling: Double? = nil, allowsCreep: Bool = true,
                                 at now: TimeInterval) -> Double {
        guard fraction.isFinite else { return displayed }
        return receive(TranscriptionProgressUpdate(fraction: fraction, ceiling: ceiling, phase: "", allowsCreep: allowsCreep), at: now)
    }

    public mutating func pause(at now: TimeInterval) {
        allowsCreep = false
        isPaused = true
        if now.isFinite {
            lastTickTime = max(lastTickTime, now)
            lastConfirmedTime = lastTickTime
        }
    }

    @discardableResult
    public mutating func tick(at now: TimeInterval, timeConstant: TimeInterval = defaultTimeConstant) -> Double {
        guard now.isFinite, now > lastTickTime else { return displayed }
        let elapsed = now - lastTickTime
        lastTickTime = now
        guard !isPaused else { return displayed }
        if displayed < confirmed {
            displayed = min(confirmed, displayed + catchUpRate * elapsed)
            return displayed
        }
        let headroom = ceiling - confirmed
        let limit = min(ceiling.nextDown, confirmed + headroom * Self.asymptoteRatio)
        guard allowsCreep, displayed < limit, timeConstant.isFinite, timeConstant > 0 else { return displayed }
        let rate = max(0.00135, headroom / 30) * sqrt(observedRate / Self.defaultObservedRate)
        let remaining = limit - displayed
        // Keep a steady pace through most of the reserve. Match the speed at
        // the start of the exponential taper so there is no change in rhythm.
        let steadyTime = min(elapsed, max(0, remaining / rate - timeConstant))
        let afterSteady = displayed + rate * steadyTime
        let easedAdvance = (limit - afterSteady) * -expm1(-(elapsed - steadyTime) / timeConstant)
        displayed = min(limit, afterSteady + easedAdvance)
        return displayed
    }
}

private func boundedProgressFraction(_ fraction: Double) -> Double {
    guard fraction.isFinite else { return 0 }
    return fraction >= 1 ? 1 : min(0.99, max(0, fraction))
}
