import Foundation

/// Direct ONNX Runtime C API runner for `pyannote-segmentation-3.0` (`segmentation.onnx`).
/// Runs purely on CPU EP (2 threads, ~1.5 MB int8) with 10s sliding windows
/// (2.5s shift, B=1 for exact DynamicQuantizeLinear parity with Sherpa), eliminating
/// both the CoreML residual footprint and Sherpa's redundant ~4,200 internal TitaNet calls.
/// Returns `nil` on any API/metadata/shape mismatch so callers fall back cleanly
/// to `SherpaOnnxOfflineSpeakerDiarization`.
final class PyannoteSegmenter: @unchecked Sendable {
    private static let envLock = NSLock()
    private static var sharedEnv: OpaquePointer?

    private static func ortEnv(using api: UnsafePointer<OrtApi>) -> OpaquePointer? {
        envLock.lock()
        defer { envLock.unlock() }
        if let sharedEnv { return sharedEnv }
        var env: OpaquePointer?
        let status = "pisa-pyannote".withCString { name in
            api.pointee.CreateEnv(ORT_LOGGING_LEVEL_ERROR, name, &env)
        }
        if let status {
            api.pointee.ReleaseStatus(status)
            return nil
        }
        sharedEnv = env
        return env
    }

    private let api: UnsafePointer<OrtApi>
    private let session: OpaquePointer
    private let sessionOptions: OpaquePointer
    private let memoryInfo: OpaquePointer
    private let inputName: UnsafeMutablePointer<CChar>
    private let outputName: UnsafeMutablePointer<CChar>
    private let powerset: PyannotePowerset
    // Keep B=1: segmentation.onnx uses DynamicQuantizeLinear across the whole input tensor,
    // so B>1 couples min/max quantization scales across unrelated 10s chunks and perturbs
    // quiet turn-edge consonants. B=1 stays ~1.2s/3min while matching Sherpa frame-for-frame.
    private let batchSize: Int = 1

    init?(modelURL: URL, numThreads: Int32 = 2) {
        guard FileManager.default.fileExists(atPath: modelURL.path),
              let base = OrtGetApiBase(),
              let api = base.pointee.GetApi(UInt32(ORT_API_VERSION)) ?? base.pointee.GetApi(20),
              let env = Self.ortEnv(using: api) else { return nil }

        func ok(_ status: OpaquePointer?) -> Bool {
            if let status {
                api.pointee.ReleaseStatus(status)
                return false
            }
            return true
        }

        var opts: OpaquePointer?
        guard ok(api.pointee.CreateSessionOptions(&opts)), let sessionOptions = opts else { return nil }
        guard ok(api.pointee.SetIntraOpNumThreads(sessionOptions, max(1, numThreads))),
              ok(api.pointee.SetInterOpNumThreads(sessionOptions, 1)),
              ok(api.pointee.SetSessionGraphOptimizationLevel(sessionOptions, ORT_ENABLE_ALL)) else {
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        var sess: OpaquePointer?
        let created = modelURL.path.withCString { path in
            ok(api.pointee.CreateSession(env, path, sessionOptions, &sess))
        }
        guard created, let session = sess else {
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        var allocator: UnsafeMutablePointer<OrtAllocator>?
        guard ok(api.pointee.GetAllocatorWithDefaultOptions(&allocator)), let alloc = allocator else {
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        // Validate pyannote-segmentation-3.0 custom metadata before enabling fast path.
        var metaPtr: OpaquePointer?
        guard ok(api.pointee.SessionGetModelMetadata(session, &metaPtr)), let metadata = metaPtr else {
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }
        defer { api.pointee.ReleaseModelMetadata(metadata) }

        func metadataString(_ key: String) -> String? {
            var val: UnsafeMutablePointer<CChar>?
            let matched = key.withCString { k in
                ok(api.pointee.ModelMetadataLookupCustomMetadataMap(metadata, alloc, k, &val))
            }
            guard matched, let val else { return nil }
            defer { _ = ok(api.pointee.AllocatorFree(alloc, val)) }
            return String(cString: val)
        }
        func metadataInt(_ key: String) -> Int? { metadataString(key).flatMap(Int.init) }

        guard metadataString("model_type") == "pyannote-segmentation-3.0",
              let sampleRate = metadataInt("sample_rate"), sampleRate == 16_000,
              let windowSize = metadataInt("window_size"), windowSize >= 16_000,
              let rfSize = metadataInt("receptive_field_size"), rfSize > 0,
              let rfShift = metadataInt("receptive_field_shift"), rfShift > 0,
              metadataInt("num_speakers") == 3,
              metadataInt("powerset_max_classes") == 2,
              metadataInt("num_classes") == 7 else {
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        var inCount = 0, outCount = 0
        guard ok(api.pointee.SessionGetInputCount(session, &inCount)), inCount >= 1,
              ok(api.pointee.SessionGetOutputCount(session, &outCount)), outCount >= 1 else {
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        var rawIn: UnsafeMutablePointer<CChar>?
        var rawOut: UnsafeMutablePointer<CChar>?
        guard ok(api.pointee.SessionGetInputName(session, 0, alloc, &rawIn)), let inC = rawIn,
              ok(api.pointee.SessionGetOutputName(session, 0, alloc, &rawOut)), let outC = rawOut else {
            if let rawIn { _ = ok(api.pointee.AllocatorFree(alloc, rawIn)) }
            if let rawOut { _ = ok(api.pointee.AllocatorFree(alloc, rawOut)) }
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }
        let inCopy = strdup(inC)
        let outCopy = strdup(outC)
        _ = ok(api.pointee.AllocatorFree(alloc, inC))
        _ = ok(api.pointee.AllocatorFree(alloc, outC))
        guard let inCopy, let outCopy else {
            if let inCopy { free(inCopy) }
            if let outCopy { free(outCopy) }
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        var memPtr: OpaquePointer?
        guard ok(api.pointee.CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &memPtr)),
              let memoryInfo = memPtr else {
            free(inCopy)
            free(outCopy)
            api.pointee.ReleaseSession(session)
            api.pointee.ReleaseSessionOptions(sessionOptions)
            return nil
        }

        self.api = api
        self.session = session
        self.sessionOptions = sessionOptions
        self.memoryInfo = memoryInfo
        self.inputName = inCopy
        self.outputName = outCopy
        self.powerset = PyannotePowerset(
            sampleRate: sampleRate,
            windowSize: windowSize,
            stepSize: max(1, windowSize / 4),
            receptiveFieldSize: rfSize,
            receptiveFieldShift: rfShift,
            minDurationOn: 0.5,
            minDurationOff: 0.3
        )
    }

    deinit {
        free(inputName)
        free(outputName)
        api.pointee.ReleaseMemoryInfo(memoryInfo)
        api.pointee.ReleaseSession(session)
        api.pointee.ReleaseSessionOptions(sessionOptions)
    }

    func turns(in samples: [Float]) -> [SpeakerTurnPartition.Turn]? {
        guard samples.count >= powerset.sampleRate else { return [] }
        let starts = powerset.chunkStarts(totalSamples: samples.count)
        guard !starts.isEmpty else { return [] }

        let windowSize = powerset.windowSize
        var allMarginals: [[Float]] = []
        allMarginals.reserveCapacity(starts.count)
        var framesPerChunk = 0

        func ok(_ status: OpaquePointer?) -> Bool {
            if let status {
                api.pointee.ReleaseStatus(status)
                return false
            }
            return true
        }

        var inputBuffer = [Float](repeating: 0, count: min(batchSize, starts.count) * windowSize)
        var cursor = 0
        while cursor < starts.count {
            let b = min(batchSize, starts.count - cursor)
            let elemCount = b * windowSize
            if inputBuffer.count != elemCount {
                inputBuffer = [Float](repeating: 0, count: elemCount)
            } else {
                inputBuffer.withUnsafeMutableBufferPointer { buf in
                    if let base = buf.baseAddress { base.initialize(repeating: 0, count: elemCount) }
                }
            }
            samples.withUnsafeBufferPointer { src in
                inputBuffer.withUnsafeMutableBufferPointer { dst in
                    guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                    for i in 0..<b {
                        let start = starts[cursor + i]
                        let avail = min(windowSize, max(0, samples.count - start))
                        if avail > 0 {
                            dBase.advanced(by: i * windowSize).update(from: sBase.advanced(by: start), count: avail)
                        }
                    }
                }
            }

            var shape: [Int64] = [Int64(b), 1, Int64(windowSize)]
            var inTensor: OpaquePointer?
            let createdTensor: Bool = inputBuffer.withUnsafeMutableBytes { rawBytes in
                shape.withUnsafeBufferPointer { shapePtr in
                    ok(api.pointee.CreateTensorWithDataAsOrtValue(
                        memoryInfo, rawBytes.baseAddress, rawBytes.count,
                        shapePtr.baseAddress, shapePtr.count,
                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inTensor
                    ))
                }
            }
            guard createdTensor, let inputVal = inTensor else { return nil }
            defer { api.pointee.ReleaseValue(inputVal) }

            var inNames: [UnsafePointer<CChar>?] = [UnsafePointer(inputName)]
            var outNames: [UnsafePointer<CChar>?] = [UnsafePointer(outputName)]
            var inVals: [OpaquePointer?] = [inputVal]
            var outVals: [OpaquePointer?] = [nil]
            let ran = ok(api.pointee.Run(session, nil, &inNames, &inVals, 1, &outNames, 1, &outVals))
            guard ran, let outVal = outVals[0] else {
                if let outVal = outVals[0] { api.pointee.ReleaseValue(outVal) }
                return nil
            }
            defer { api.pointee.ReleaseValue(outVal) }

            var infoPtr: OpaquePointer?
            guard ok(api.pointee.GetTensorTypeAndShape(outVal, &infoPtr)), let info = infoPtr else { return nil }
            defer { api.pointee.ReleaseTensorTypeAndShapeInfo(info) }
            var elemType = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED
            guard ok(api.pointee.GetTensorElementType(info, &elemType)),
                  elemType == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT else { return nil }
            var dimCount = 0
            guard ok(api.pointee.GetDimensionsCount(info, &dimCount)), dimCount == 3 else { return nil }
            var dims = [Int64](repeating: 0, count: 3)
            guard ok(api.pointee.GetDimensions(info, &dims, 3)),
                  Int(dims[0]) == b, dims[1] > 0, Int(dims[2]) == 7 else { return nil }
            let numFrames = Int(dims[1])
            if framesPerChunk == 0 { framesPerChunk = numFrames }
            guard framesPerChunk == numFrames else { return nil }

            var dataPtr: UnsafeMutableRawPointer?
            guard ok(api.pointee.GetTensorMutableData(outVal, &dataPtr)), let rawOut = dataPtr else { return nil }
            let floatPtr = rawOut.assumingMemoryBound(to: Float.self)
            let chunkLogitsCount = numFrames * 7
            for i in 0..<b {
                let slice = UnsafeBufferPointer(start: floatPtr.advanced(by: i * chunkLogitsCount), count: chunkLogitsCount)
                allMarginals.append(PyannotePowerset.marginalProbabilities(logits: slice, numFrames: numFrames, numClasses: 7))
            }
            cursor += b
        }

        return powerset.aggregateChunks(
            chunkStarts: starts,
            chunkMarginals: allMarginals,
            numFramesPerChunk: framesPerChunk,
            totalSamples: samples.count
        )
    }

    func regions(in samples: [Float]) -> [VoiceRegion]? {
        guard let turns = turns(in: samples) else { return nil }
        let sampleRate = powerset.sampleRate
        let partitioned = SpeakerTurnPartition.partition(turns, sampleCount: samples.count, sampleRate: sampleRate)
        return partitioned.compactMap { region in
            guard region.partitioned || region.range.count >= sampleRate / 2 else { return nil }
            let mixed: Bool? = region.partitioned
                ? SpeakerEmbeddingInput(range: region.range, exclusions: region.exclusions)
                    .hasSustainedOverlap(sampleCount: samples.count, sampleRate: sampleRate) : nil
            return VoiceRegion(
                start: Double(region.range.lowerBound) / Double(sampleRate),
                end: Double(region.range.upperBound) / Double(sampleRate),
                embedding: nil,
                embeddingDuration: nil,
                speakerEvidenceIsMixed: mixed,
                embeddingExclusions: region.exclusions,
                embeddingRange: region.range
            )
        }
    }
}
