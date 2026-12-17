import Dispatch
import Foundation
import Synchronization

public enum MemoryPressureLevel: Int, Sendable, Equatable {
    case normal, warning, critical
}

/// Selects the scheduling priority at each hop without replacing the running task.
public final class TranscriptionPerformance: TaskExecutor {
    public enum Mode: Sendable {
        case quiet, normal, turbo

        public func effective(for memoryPolicy: SystemMemoryPolicy) -> Mode {
            if self == .turbo && !memoryPolicy.allowsTurboTranscription {
                return .normal
            }
            return self
        }

        public func pausesForHeat(_ thermal: ProcessInfo.ThermalState,
                                  isConstrainedMemory: Bool = false) -> Bool {
            if isConstrainedMemory {
                return thermal == .fair || thermal == .serious || thermal == .critical
            }
            return thermal == .serious || thermal == .critical
        }

        public func pause(after elapsed: TimeInterval,
                          thermal: ProcessInfo.ThermalState,
                          memoryPressure: MemoryPressureLevel = .normal,
                          isConstrainedMemory: Bool = false) -> Duration {
            let pressureFloor: Duration
            switch memoryPressure {
            case .normal: pressureFloor = .zero
            case .warning: pressureFloor = .milliseconds(400)
            case .critical: pressureFloor = .seconds(1.5)
            }

            if isConstrainedMemory {
                let modePause: Duration
                if self == .quiet {
                    modePause = .seconds(min(3, max(0.1, elapsed * 0.6)))
                } else {
                    switch thermal {
                    case .nominal:
                        modePause = .seconds(min(1.5, max(0.08, elapsed * 0.15)))
                    case .fair:
                        modePause = .seconds(min(2.0, max(0.15, elapsed * 0.25)))
                    case .serious, .critical:
                        modePause = .seconds(min(3.5, max(0.3, elapsed * 0.45)))
                    @unknown default:
                        modePause = .seconds(min(2.0, max(0.15, elapsed * 0.25)))
                    }
                }
                return max(modePause, pressureFloor)
            }

            if self != .quiet && !pausesForHeat(thermal, isConstrainedMemory: false) {
                return pressureFloor
            }
            let base: Duration
            if self == .turbo && thermal == .serious {
                // Soft duty-cycle cooling prevents Apple Silicon from falling
                // into deep hardware .critical throttling while staying fast.
                base = .seconds(min(0.8, max(0.05, elapsed * 0.12)))
            } else {
                base = .seconds(min(3, max(0.1, elapsed * (self == .quiet ? 0.6 : 0.2))))
            }
            return max(base, pressureFloor)
        }

        public func clipPause(after elapsed: TimeInterval,
                              thermal: ProcessInfo.ThermalState,
                              memoryPressure: MemoryPressureLevel = .normal,
                              isConstrainedMemory: Bool = false) -> Duration {
            let pressureFloor: Duration
            switch memoryPressure {
            case .normal: pressureFloor = .zero
            case .warning: pressureFloor = .milliseconds(350)
            case .critical: pressureFloor = .seconds(1.2)
            }

            if !isConstrainedMemory && self != .quiet && !pausesForHeat(thermal, isConstrainedMemory: false) {
                return pressureFloor
            }

            let base: Duration
            if isConstrainedMemory {
                switch thermal {
                case .nominal:
                    base = .seconds(min(0.25, max(0.05, elapsed * 0.12)))
                case .fair:
                    base = .seconds(min(0.45, max(0.12, elapsed * 0.2)))
                case .serious, .critical:
                    base = .seconds(min(1.0, max(0.25, elapsed * 0.35)))
                @unknown default:
                    base = .seconds(min(0.45, max(0.12, elapsed * 0.2)))
                }
            } else if self == .turbo && thermal == .serious {
                base = .seconds(min(0.25, max(0.03, elapsed * 0.06)))
            } else {
                base = .seconds(min(0.6, max(0.05, elapsed * (self == .quiet ? 0.15 : 0.1))))
            }
            return max(base, pressureFloor)
        }

        /// Background compute QoS keeps UI and audio capture responsive while
        /// letting Turbo schedule parallel CPU stages on performance cores.
        public var computeQoS: DispatchQoS.QoSClass {
            computeQoS(isConstrainedMemory: false)
        }

        public var taskPriority: TaskPriority {
            taskPriority(isConstrainedMemory: false)
        }

        public func computeQoS(isConstrainedMemory: Bool) -> DispatchQoS.QoSClass {
            isConstrainedMemory ? .background : (self == .turbo ? .default : .utility)
        }

        public func executorQoS(isConstrainedMemory: Bool) -> DispatchQoS.QoSClass {
            isConstrainedMemory ? .background : (self == .turbo ? .userInitiated : .utility)
        }

        public func taskPriority(isConstrainedMemory: Bool) -> TaskPriority {
            isConstrainedMemory ? .background : (self == .turbo ? .userInitiated : .utility)
        }

        public func batchAcousticWorkerCount(activeProcessors: Int,
                                             isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
            batchCPUWorkerCount(activeProcessors: activeProcessors, isConstrainedMemory: isConstrainedMemory)
        }

        public func batchEmbeddingWorkerCount(activeProcessors: Int,
                                              isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
            batchCPUWorkerCount(activeProcessors: activeProcessors, isConstrainedMemory: isConstrainedMemory)
        }

        private func batchCPUWorkerCount(activeProcessors: Int, isConstrainedMemory: Bool) -> Int {
            if isConstrainedMemory || self == .quiet { return 1 }
            return activeProcessors >= 8 ? 3 : 1
        }

        public func batchEmbeddingThreadCount(activeProcessors: Int,
                                              isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
            if isConstrainedMemory || self == .quiet { return 2 }
            return min(4, max(2, activeProcessors / 2))
        }
    }

    public struct RecognitionBatchLimits: Sendable {
        public let maxRanges: Int
        public let softJobs: Int
        public let hardJobs: Int

        public init(checkpointed: Bool, totalRanges: Int, isConstrainedMemory: Bool = false) {
            let shortCheckpointed = checkpointed && totalRanges <= 4
            if isConstrainedMemory {
                maxRanges = shortCheckpointed ? 1 : 4
                softJobs = 8
                hardJobs = 12
            } else {
                maxRanges = shortCheckpointed ? 1 : 12
                softJobs = shortCheckpointed ? 8 : 32
                hardJobs = shortCheckpointed ? 16 : 44
            }
        }

        public func endIndex(from start: Int, to end: Int, jobCount: (Int) -> Int) -> Int {
            var cursor = start
            var jobs = 0
            while cursor < end && cursor - start < maxRanges {
                let next = jobCount(cursor)
                // A single range is committed as a unit even when it exceeds the limit.
                if jobs > 0 && jobs + next > hardJobs { break }
                jobs += next
                cursor += 1
                if jobs >= softJobs { break }
            }
            return cursor
        }
    }

    public static func longestFirstIndices<T>(in work: [T], size: (T) -> Int) -> [Int] {
        work.indices.sorted { size(work[$0]) > size(work[$1]) }
    }

    private let currentMode: Mutex<Mode>
    public let memoryPolicy: SystemMemoryPolicy
    public var isConstrainedMemory: Bool { memoryPolicy.isConstrained }

    public init(mode: Mode = .normal, memoryPolicy: SystemMemoryPolicy = .current) {
        self.memoryPolicy = memoryPolicy
        currentMode = Mutex(mode.effective(for: memoryPolicy))
    }

    public var mode: Mode {
        get { currentMode.withLock { $0 } }
        set { currentMode.withLock { $0 = newValue.effective(for: memoryPolicy) } }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        let qos = mode.executorQoS(isConstrainedMemory: isConstrainedMemory)
        DispatchQueue.global(qos: qos).async {
            job.runSynchronously(on: executor)
        }
    }

    public func pace(after started: ContinuousClock.Instant,
                     memoryPressure: MemoryPressureLevel = .normal) async throws {
        let finished = ContinuousClock.now
        let elapsed = (finished - started).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let thermal = ProcessInfo.processInfo.thermalState
        while true {
            let remaining = mode.pause(after: seconds,
                                       thermal: thermal,
                                       memoryPressure: memoryPressure,
                                       isConstrainedMemory: isConstrainedMemory) - (ContinuousClock.now - finished)
            guard remaining > .zero else { break }
            try await Task.sleep(for: min(remaining, .milliseconds(200)))
        }
        // Give a changed priority a scheduling boundary even when there is no cooling pause.
        await Task.yield()
    }

    public func paceClip(after started: ContinuousClock.Instant,
                         memoryPressure: MemoryPressureLevel = .normal) async throws {
        let finished = ContinuousClock.now
        let elapsed = (finished - started).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let thermal = ProcessInfo.processInfo.thermalState
        let initialPause = mode.clipPause(after: seconds,
                                          thermal: thermal,
                                          memoryPressure: memoryPressure,
                                          isConstrainedMemory: isConstrainedMemory)
        guard initialPause > .zero || isConstrainedMemory else { return }
        while true {
            let remaining = mode.clipPause(after: seconds,
                                           thermal: thermal,
                                           memoryPressure: memoryPressure,
                                           isConstrainedMemory: isConstrainedMemory) - (ContinuousClock.now - finished)
            guard remaining > .zero else { break }
            try await Task.sleep(for: min(remaining, .milliseconds(100)))
        }
        await Task.yield()
    }
}
