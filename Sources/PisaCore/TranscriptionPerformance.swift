import Dispatch
import Foundation
import Synchronization

public struct SystemMemoryPolicy: Sendable, Equatable {
    public static let constrainedThresholdBytes: UInt64 = 12 * 1024 * 1024 * 1024
    public static let current = SystemMemoryPolicy(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)

    public let physicalMemoryBytes: UInt64

    public init(physicalMemoryBytes: UInt64) {
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    public var isConstrained: Bool { physicalMemoryBytes < Self.constrainedThresholdBytes }
    public var defaultBackgroundTranscription: Bool { !isConstrained }
    public var keepPrimaryModelResidentInLive: Bool { !isConstrained }
    public var mlxSessionCacheLimitBytes: Int { isConstrained ? 32 * 1024 * 1024 : 256 * 1024 * 1024 }
    public var mlxPrimaryCacheLimitBytes: Int { isConstrained ? 32 * 1024 * 1024 : 64 * 1024 * 1024 }
    public var mlxVerifierCacheLimitBytes: Int { isConstrained ? 16 * 1024 * 1024 : 32 * 1024 * 1024 }
    public var mlxTitleCacheLimitBytes: Int { isConstrained ? 32 * 1024 * 1024 : 128 * 1024 * 1024 }
}

/// Selects the scheduling priority at each hop without replacing the running task.
final class TranscriptionPerformance: TaskExecutor {
    enum Mode {
        case quiet, normal, turbo

        func pausesForHeat(_ thermal: ProcessInfo.ThermalState) -> Bool {
            thermal == .serious || thermal == .critical
        }

        func pause(after elapsed: TimeInterval, thermal: ProcessInfo.ThermalState) -> Duration {
            guard self == .quiet || pausesForHeat(thermal) else { return .zero }
            if self == .turbo && thermal == .serious {
                // Soft duty-cycle cooling prevents Apple Silicon from falling
                // into deep hardware .critical throttling while staying fast.
                return .seconds(min(0.8, max(0.05, elapsed * 0.12)))
            }
            return .seconds(min(3, max(0.1, elapsed * (self == .quiet ? 0.6 : 0.2))))
        }

        /// Background compute QoS keeps UI and audio capture responsive while
        /// letting Turbo schedule parallel CPU stages on performance cores.
        var computeQoS: DispatchQoS.QoSClass {
            self == .turbo ? .default : .utility
        }

        var taskPriority: TaskPriority {
            self == .turbo ? .userInitiated : .utility
        }

        func batchAcousticWorkerCount(activeProcessors: Int,
                                      isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
            if isConstrainedMemory { return 1 }
            switch self {
            case .turbo: return activeProcessors >= 10 ? 3 : (activeProcessors >= 8 ? 2 : 1)
            case .normal: return activeProcessors >= 8 ? 2 : 1
            case .quiet: return 1
            }
        }

        func batchEmbeddingWorkerCount(activeProcessors: Int,
                                       isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
            if isConstrainedMemory { return 1 }
            return self == .quiet ? 1 : min(2, max(1, activeProcessors / 4))
        }
    }

    struct RecognitionBatchLimits {
        let maxRanges: Int
        let softJobs: Int
        let hardJobs: Int

        init(checkpointed: Bool, totalRanges: Int) {
            let shortCheckpointed = checkpointed && totalRanges <= 4
            maxRanges = shortCheckpointed ? 1 : 12
            softJobs = shortCheckpointed ? 8 : 32
            hardJobs = shortCheckpointed ? 16 : 44
        }

        func endIndex(from start: Int, to end: Int, jobCount: (Int) -> Int) -> Int {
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

    static func longestFirstIndices<T>(in work: [T], size: (T) -> Int) -> [Int] {
        work.indices.sorted { size(work[$0]) > size(work[$1]) }
    }

    private let currentMode: Mutex<Mode>

    init(mode: Mode = .normal) {
        currentMode = Mutex(mode)
    }

    var mode: Mode {
        get { currentMode.withLock { $0 } }
        set { currentMode.withLock { $0 = newValue } }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        let qos: DispatchQoS.QoSClass = mode == .turbo ? .userInitiated : .utility
        DispatchQueue.global(qos: qos).async {
            job.runSynchronously(on: executor)
        }
    }

    func pace(after started: ContinuousClock.Instant) async throws {
        let finished = ContinuousClock.now
        let elapsed = (finished - started).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let thermal = ProcessInfo.processInfo.thermalState
        while true {
            let remaining = mode.pause(after: seconds, thermal: thermal) - (ContinuousClock.now - finished)
            guard remaining > .zero else { break }
            try await Task.sleep(for: min(remaining, .milliseconds(200)))
        }
        // Give a changed priority a scheduling boundary even when there is no cooling pause.
        await Task.yield()
    }
}
