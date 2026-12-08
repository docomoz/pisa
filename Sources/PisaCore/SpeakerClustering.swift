import Accelerate
import Foundation

@_silgen_name("ssyevr$NEWLAPACK")
private func lapack_ssyevr(
    _ jobz: UnsafePointer<CChar>, _ range: UnsafePointer<CChar>, _ uplo: UnsafePointer<CChar>,
    _ n: UnsafePointer<Int32>, _ a: UnsafeMutablePointer<Float>, _ lda: UnsafePointer<Int32>,
    _ vl: UnsafePointer<Float>, _ vu: UnsafePointer<Float>,
    _ il: UnsafePointer<Int32>, _ iu: UnsafePointer<Int32>,
    _ abstol: UnsafePointer<Float>, _ m: UnsafeMutablePointer<Int32>,
    _ w: UnsafeMutablePointer<Float>, _ z: UnsafeMutablePointer<Float>, _ ldz: UnsafePointer<Int32>,
    _ isuppz: UnsafeMutablePointer<Int32>,
    _ work: UnsafeMutablePointer<Float>, _ lwork: UnsafePointer<Int32>,
    _ iwork: UnsafeMutablePointer<Int32>, _ liwork: UnsafePointer<Int32>,
    _ info: UnsafeMutablePointer<Int32>
)

/// Reliable turns establish meeting-wide voices; weaker evidence cannot bridge distinct voices.
public enum SpeakerClustering {
    internal static let maxSpectralNodes = 512
    internal static let internalValidityTileThreshold = 256
    internal static let internalValidityTileSize = 64

    struct Anchor {
        var index: Int
        var vectorID: Int
        var vector: [Float]
        var duration: Double
        var start: Double
        var end: Double
        var weight: Float
    }

    @inline(__always)
    private static func unitSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        let count = a.count
        guard count == b.count, count > 0 else { return -1 }
        var dot: Float = 0
        if count >= 16 {
            vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(count))
        } else {
            for i in 0..<count { dot += a[i] * b[i] }
        }
        return dot.isFinite ? dot : -1
    }

    private static func isMicrophoneSegment(_ segment: TranscriptSegment) -> Bool {
        segment.audioFile?.contains("-mic.") == true
    }

    private static func normalized(_ vector: [Float]?) -> [Float]? {
        guard let vector, !vector.isEmpty, vector.allSatisfy(\.isFinite) else { return nil }
        var sumSq: Float = 0
        if vector.count >= 16 {
            vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        } else {
            for value in vector { sumSq += value * value }
        }
        let length = sumSq.squareRoot()
        guard length.isFinite, length > 0.0001 else { return nil }
        if vector.count >= 16 {
            var result = [Float](repeating: 0, count: vector.count)
            withUnsafePointer(to: length) { denom in
                vDSP_vsdiv(vector, 1, denom, &result, 1, vDSP_Length(vector.count))
            }
            return result
        }
        return vector.map { $0 / length }
    }

    /// Evaluates whether a group of anchors forms a single coherent, internally valid cluster.
    /// Uses a tiled `vDSP_mmul` pass when `group.count > tiledThreshold` to bound scratch memory to O(tileSize * G).
    static func isGroupInternallyValid(
        _ group: [Anchor],
        known: [String?],
        clampedThreshold: Float,
        tiledThreshold: Int = internalValidityTileThreshold
    ) -> Bool {
        let gCount = group.count
        guard gCount > 1 else { return true }
        var singleKnownName: String?
        let dim = group[0].vector.count
        guard dim > 0 else { return false }
        var sum = [Float](repeating: 0, count: dim)
        for anchor in group {
            guard anchor.vector.count == dim else { return false }
            if let name = known[anchor.index] {
                if let existing = singleKnownName, existing != name { return false }
                singleKnownName = name
            }
            let w = anchor.weight
            for d in 0..<dim { sum[d] += anchor.vector[d] * w }
        }
        guard let unitSum = normalized(sum) else { return false }
        for anchor in group {
            guard unitSimilarity(anchor.vector, unitSum) >= clampedThreshold else { return false }
        }

        let lowFloor = min(clampedThreshold, 0.35)
        let hardVeto = min(clampedThreshold, 0.35)

        let sortedPos = group.indices.sorted {
            group[$0].end == group[$1].end
                ? group[$0].index < group[$1].index
                : group[$0].end < group[$1].end
        }
        var vidMap: [Int: Int] = [:]
        vidMap.reserveCapacity(gCount)
        var localVID = [Int](repeating: 0, count: gCount)
        var uniqueVIDCount = 0
        for pos in 0..<gCount {
            let raw = group[pos].vectorID
            if let mapped = vidMap[raw] {
                localVID[pos] = mapped
            } else {
                localVID[pos] = uniqueVIDCount
                vidMap[raw] = uniqueVIDCount
                uniqueVIDCount += 1
            }
        }

        var seenStamp = [Int](repeating: 0, count: uniqueVIDCount)
        var stamp = 1

        var fullIndepPos: [Int] = []
        fullIndepPos.reserveCapacity(gCount)
        var fullEnd = -Double.infinity
        var inFullIndep = [Bool](repeating: false, count: gCount)
        var fullIndepRank = [Int](repeating: -1, count: gCount)
        var sortedRank = [Int](repeating: 0, count: gCount)
        for (sRank, pos) in sortedPos.enumerated() {
            sortedRank[pos] = sRank
            let a = group[pos]
            let vid = localVID[pos]
            if a.start >= fullEnd, seenStamp[vid] != stamp {
                seenStamp[vid] = stamp
                fullEnd = a.end
                fullIndepRank[pos] = fullIndepPos.count
                fullIndepPos.append(pos)
                inFullIndep[pos] = true
            }
        }
        let allIndependent = (fullIndepPos.count == gCount)
        var restIndepPos: [Int] = []
        if !allIndependent {
            restIndepPos.reserveCapacity(gCount)
        }

        func checkRowSupport(i: Int, rowBase: Int, buffer: [Float]) -> Bool {
            let durI = group[i].duration >= 4.5
            if allIndependent {
                let restCount = gCount - 1
                if restCount < 6 {
                    for j in 0..<gCount where j != i {
                        let floor = (durI && group[j].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + j] < floor { return false }
                    }
                } else {
                    var supporting = 0
                    for j in 0..<gCount where j != i {
                        let floor = (durI && group[j].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + j] >= floor { supporting += 1 }
                    }
                    if supporting < Int(ceil(Double(restCount) * 0.6)) { return false }
                }
            } else if !inFullIndep[i] {
                if fullIndepPos.count < 6 {
                    for j in 0..<gCount where j != i {
                        let floor = (durI && group[j].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + j] < floor { return false }
                    }
                } else {
                    var supporting = 0
                    for pos in fullIndepPos {
                        let floor = (durI && group[pos].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + pos] >= floor { supporting += 1 }
                    }
                    if supporting < Int(ceil(Double(fullIndepPos.count) * 0.6)) { return false }
                }
            } else {
                restIndepPos.removeAll(keepingCapacity: true)
                stamp += 1
                let rankInFull = fullIndepRank[i]
                let rankInSorted = sortedRank[i]
                var end = -Double.infinity
                if rankInFull > 0 {
                    for idx in 0..<rankInFull {
                        let p = fullIndepPos[idx]
                        seenStamp[localVID[p]] = stamp
                        restIndepPos.append(p)
                    }
                    end = group[fullIndepPos[rankInFull - 1]].end
                }
                for s in (rankInSorted + 1)..<gCount {
                    let pos = sortedPos[s]
                    let a = group[pos]
                    let vid = localVID[pos]
                    if a.start >= end, seenStamp[vid] != stamp {
                        seenStamp[vid] = stamp
                        end = a.end
                        restIndepPos.append(pos)
                    }
                }
                if restIndepPos.count < 6 {
                    for j in 0..<gCount where j != i {
                        let floor = (durI && group[j].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + j] < floor { return false }
                    }
                } else {
                    var supporting = 0
                    for pos in restIndepPos {
                        let floor = (durI && group[pos].duration >= 4.5) ? clampedThreshold : lowFloor
                        if buffer[rowBase + pos] >= floor { supporting += 1 }
                    }
                    if supporting < Int(ceil(Double(restIndepPos.count) * 0.6)) { return false }
                }
            }
            return true
        }

        if gCount <= tiledThreshold {
            var pairSim = [Float](repeating: 1, count: gCount * gCount)
            if gCount >= 8 && dim >= 8 {
                var gMat = [Float](repeating: 0, count: gCount * dim)
                for r in 0..<gCount {
                    let base = r * dim
                    let vec = group[r].vector
                    for d in 0..<dim { gMat[base + d] = vec[d] }
                }
                var gTrans = [Float](repeating: 0, count: dim * gCount)
                vDSP_mtrans(gMat, 1, &gTrans, 1, vDSP_Length(dim), vDSP_Length(gCount))
                vDSP_mmul(gMat, 1, gTrans, 1, &pairSim, 1, vDSP_Length(gCount), vDSP_Length(gCount), vDSP_Length(dim))
            } else {
                for i in 0..<gCount {
                    for j in (i + 1)..<gCount {
                        let s = unitSimilarity(group[i].vector, group[j].vector)
                        pairSim[i * gCount + j] = s
                        pairSim[j * gCount + i] = s
                    }
                }
            }

            for i in 0..<gCount {
                let rowBase = i * gCount
                for j in (i + 1)..<gCount {
                    if pairSim[rowBase + j] < hardVeto { return false }
                }
            }
            for i in 0..<gCount {
                if !checkRowSupport(i: i, rowBase: i * gCount, buffer: pairSim) { return false }
            }
            return true
        }

        let tileSize = internalValidityTileSize
        var tileSim = [Float](repeating: 0, count: tileSize * gCount)
        if dim >= 8 {
            var gMat = [Float](repeating: 0, count: gCount * dim)
            for r in 0..<gCount {
                let base = r * dim
                let vec = group[r].vector
                for d in 0..<dim { gMat[base + d] = vec[d] }
            }
            var gTrans = [Float](repeating: 0, count: dim * gCount)
            vDSP_mtrans(gMat, 1, &gTrans, 1, vDSP_Length(dim), vDSP_Length(gCount))
            for tileStart in stride(from: 0, to: gCount, by: tileSize) {
                let tileRows = min(tileSize, gCount - tileStart)
                gMat.withUnsafeBufferPointer { gMatBuf in
                    let tilePtr = gMatBuf.baseAddress! + tileStart * dim
                    vDSP_mmul(
                        tilePtr, 1,
                        gTrans, 1,
                        &tileSim, 1,
                        vDSP_Length(tileRows),
                        vDSP_Length(gCount),
                        vDSP_Length(dim)
                    )
                }
                for localRow in 0..<tileRows {
                    let i = tileStart + localRow
                    let rowBase = localRow * gCount
                    for j in (i + 1)..<gCount {
                        if tileSim[rowBase + j] < hardVeto { return false }
                    }
                }
                for localRow in 0..<tileRows {
                    let i = tileStart + localRow
                    if !checkRowSupport(i: i, rowBase: localRow * gCount, buffer: tileSim) { return false }
                }
            }
        } else {
            for tileStart in stride(from: 0, to: gCount, by: tileSize) {
                let tileRows = min(tileSize, gCount - tileStart)
                for localRow in 0..<tileRows {
                    let i = tileStart + localRow
                    let rowBase = localRow * gCount
                    tileSim[rowBase + i] = 1
                    for j in 0..<gCount where j != i {
                        tileSim[rowBase + j] = unitSimilarity(group[i].vector, group[j].vector)
                    }
                    for j in (i + 1)..<gCount {
                        if tileSim[rowBase + j] < hardVeto { return false }
                    }
                }
                for localRow in 0..<tileRows {
                    let i = tileStart + localRow
                    if !checkRowSupport(i: i, rowBase: localRow * gCount, buffer: tileSim) { return false }
                }
            }
        }
        return true
    }

    internal static func isGroupInternallyValidForTesting(
        _ input: [TranscriptSegment],
        profiles: [VoiceProfile] = [],
        threshold: Float = 0.55,
        tiledThreshold: Int = internalValidityTileThreshold
    ) -> Bool {
        let clampedThreshold: Float = threshold.isFinite ? min(0.99, max(0.05, threshold)) : 0.55
        let vectors = input.map { segment -> [Float]? in
            guard segment.speakerEvidenceIsMixed != true else { return nil }
            if !isMicrophoneSegment(segment), segment.speaker == "Я" { return nil }
            return normalized(segment.embedding)
        }
        let durations = input.map { segment -> Double in
            guard segment.start.isFinite, segment.end.isFinite else { return 0 }
            let turn = segment.end - segment.start
            guard turn.isFinite, turn > 0 else { return 0 }
            guard let evidence = segment.embeddingDuration else { return turn }
            return evidence.isFinite && evidence > 0 ? min(turn, evidence) : 0
        }
        let matcher = VoiceMatcher(profiles: profiles)
        let known = vectors.map { $0.flatMap { matcher.identify($0) } }
        var vectorIDByValue: [[Float]: Int] = [:]
        var nextVectorID = 0
        let anchors: [Anchor] = input.indices.compactMap { i in
            guard durations[i] > 0, let vector = vectors[i] else { return nil }
            let vid: Int
            if let existing = vectorIDByValue[vector] {
                vid = existing
            } else {
                vid = nextVectorID
                vectorIDByValue[vector] = vid
                nextVectorID += 1
            }
            return Anchor(
                index: i,
                vectorID: vid,
                vector: vector,
                duration: durations[i],
                start: input[i].start,
                end: input[i].end,
                weight: Float(min(10, durations[i]))
            )
        }
        guard anchors.count == input.count else { return false }
        return isGroupInternallyValid(anchors, known: known, clampedThreshold: clampedThreshold, tiledThreshold: tiledThreshold)
    }

    public static func assign(_ input: [TranscriptSegment], profiles: [VoiceProfile], threshold: Float = 0.55) -> [TranscriptSegment] {
        let clampedThreshold: Float = threshold.isFinite ? min(0.99, max(0.05, threshold)) : 0.55

        struct Cluster {
            var sum: [Float]
            var unitSum: [Float]?
            private(set) var anchors: [Anchor]
            var knownNames: Set<String>
            private(set) var independentAnchors: [Anchor]
            private(set) var allIndependent: Bool
            private(set) var supportCounts: [Int]?

            init(anchors: [Anchor], knownNames: Set<String>, normalize: ([Float]?) -> [Float]?) {
                let dim = anchors.first?.vector.count ?? 0
                var sum = [Float](repeating: 0, count: dim)
                for anchor in anchors where anchor.vector.count == dim {
                    let w = anchor.weight
                    for d in 0..<dim { sum[d] += anchor.vector[d] * w }
                }
                self.sum = sum
                self.unitSum = normalize(sum)
                self.anchors = anchors
                self.knownNames = knownNames
                let independent = Self.computeIndependentAnchors(anchors)
                self.independentAnchors = independent
                self.allIndependent = (independent.count == anchors.count)
                if anchors.isEmpty {
                    self.supportCounts = []
                } else if anchors.count == 1 {
                    self.supportCounts = [0]
                } else {
                    self.supportCounts = nil
                }
            }

            mutating func ensureSupportCounts(clampedThreshold: Float) {
                guard allIndependent, supportCounts == nil else { return }
                let count = anchors.count
                guard count > 1 else {
                    supportCounts = count == 1 ? [0] : []
                    return
                }
                let dim = anchors[0].vector.count
                guard dim > 0, anchors.allSatisfy({ $0.vector.count == dim }) else { return }
                let lowFloor = min(clampedThreshold, 0.35)
                var counts = [Int](repeating: 0, count: count)
                if count >= 8 && dim >= 8 {
                    let tileSize = SpeakerClustering.internalValidityTileSize
                    var gMat = [Float](repeating: 0, count: count * dim)
                    for r in 0..<count {
                        let base = r * dim
                        let vec = anchors[r].vector
                        for d in 0..<dim { gMat[base + d] = vec[d] }
                    }
                    var gTrans = [Float](repeating: 0, count: dim * count)
                    vDSP_mtrans(gMat, 1, &gTrans, 1, vDSP_Length(dim), vDSP_Length(count))
                    var tileSim = [Float](repeating: 0, count: min(tileSize, count) * count)
                    for tileStart in stride(from: 0, to: count, by: tileSize) {
                        let tileRows = min(tileSize, count - tileStart)
                        gMat.withUnsafeBufferPointer { gMatBuf in
                            let tilePtr = gMatBuf.baseAddress! + tileStart * dim
                            vDSP_mmul(
                                tilePtr, 1,
                                gTrans, 1,
                                &tileSim, 1,
                                vDSP_Length(tileRows),
                                vDSP_Length(count),
                                vDSP_Length(dim)
                            )
                        }
                        for localRow in 0..<tileRows {
                            let i = tileStart + localRow
                            let durI = anchors[i].duration >= 4.5
                            let rowBase = localRow * count
                            var rowCount = 0
                            for j in 0..<count where j != i {
                                let floor = (durI && anchors[j].duration >= 4.5) ? clampedThreshold : lowFloor
                                if tileSim[rowBase + j] >= floor {
                                    rowCount += 1
                                }
                            }
                            counts[i] = rowCount
                        }
                    }
                } else {
                    for i in 0..<count {
                        let durI = anchors[i].duration >= 4.5
                        for j in (i + 1)..<count {
                            let floor = (durI && anchors[j].duration >= 4.5) ? clampedThreshold : lowFloor
                            if SpeakerClustering.unitSimilarity(anchors[i].vector, anchors[j].vector) >= floor {
                                counts[i] += 1
                                counts[j] += 1
                            }
                        }
                    }
                }
                supportCounts = counts
            }

            mutating func append(_ anchor: Anchor, knownName: String?, clampedThreshold: Float, normalize: ([Float]?) -> [Float]?) {
                let canUpdateSupport = allIndependent && supportCounts?.count == anchors.count
                    && anchors.allSatisfy { existing in
                        existing.vectorID != anchor.vectorID
                            && (anchor.end <= existing.start || existing.end <= anchor.start)
                    }
                if canUpdateSupport, var counts = supportCounts {
                    let lowFloor = min(clampedThreshold, 0.35)
                    let newDurLong = anchor.duration >= 4.5
                    var newCount = 0
                    for i in anchors.indices {
                        let existing = anchors[i]
                        let floor = (newDurLong && existing.duration >= 4.5) ? clampedThreshold : lowFloor
                        if SpeakerClustering.unitSimilarity(existing.vector, anchor.vector) >= floor {
                            counts[i] += 1
                            newCount += 1
                        }
                    }
                    counts.append(newCount)
                    supportCounts = counts
                } else {
                    supportCounts = nil
                }
                if sum.count == anchor.vector.count {
                    let w = anchor.weight
                    for i in sum.indices { sum[i] += anchor.vector[i] * w }
                    unitSum = normalize(sum)
                }
                anchors.append(anchor)
                if let knownName { knownNames.insert(knownName) }
                let independent = Self.computeIndependentAnchors(anchors)
                independentAnchors = independent
                allIndependent = (independent.count == anchors.count)
            }

            mutating func append(contentsOf newAnchors: [Anchor], knownName: String?, clampedThreshold: Float, normalize: ([Float]?) -> [Float]?) {
                guard !newAnchors.isEmpty else { return }
                if newAnchors.count == 1 {
                    append(newAnchors[0], knownName: knownName, clampedThreshold: clampedThreshold, normalize: normalize)
                    return
                }
                for anchor in newAnchors where sum.count == anchor.vector.count {
                    let w = anchor.weight
                    for i in sum.indices { sum[i] += anchor.vector[i] * w }
                }
                unitSum = normalize(sum)
                anchors.append(contentsOf: newAnchors)
                if let knownName { knownNames.insert(knownName) }
                let independent = Self.computeIndependentAnchors(anchors)
                independentAnchors = independent
                allIndependent = (independent.count == anchors.count)
                supportCounts = nil
            }

            mutating func merge(_ other: Cluster, normalize: ([Float]?) -> [Float]?) {
                if sum.count == other.sum.count {
                    for i in sum.indices { sum[i] += other.sum[i] }
                    unitSum = normalize(sum)
                }
                anchors += other.anchors
                knownNames.formUnion(other.knownNames)
                let independent = Self.computeIndependentAnchors(anchors)
                independentAnchors = independent
                allIndependent = (independent.count == anchors.count)
                supportCounts = nil
            }

            static func computeIndependentAnchors(_ anchors: [Anchor]) -> [Anchor] {
                var end = -Double.infinity
                var seen = Set<Int>()
                seen.reserveCapacity(anchors.count)
                return anchors.sorted { $0.end == $1.end ? $0.index < $1.index : $0.end < $1.end }.filter { anchor in
                    guard anchor.start >= end, seen.insert(anchor.vectorID).inserted else { return false }
                    end = anchor.end
                    return true
                }
            }

            func supports(_ vector: [Float], duration: Double, threshold: Float) -> Bool {
                let lowFloor = min(threshold, 0.35)
                let count = vector.count
                if independentAnchors.count < 6 {
                    for anchor in anchors {
                        let floor: Float = duration >= 4.5 && anchor.duration >= 4.5 ? threshold : lowFloor
                        let similarity: Float
                        if anchor.vector.count == count, count > 0 {
                            var dot: Float = 0
                            if count >= 16 {
                                vDSP_dotpr(vector, 1, anchor.vector, 1, &dot, vDSP_Length(count))
                            } else {
                                for i in 0..<count { dot += vector[i] * anchor.vector[i] }
                            }
                            similarity = dot.isFinite ? dot : -1
                        } else {
                            similarity = -1
                        }
                        guard similarity >= min(floor, 0.35), similarity >= floor else { return false }
                    }
                    return true
                }
                for anchor in anchors {
                    let floor: Float = duration >= 4.5 && anchor.duration >= 4.5 ? threshold : lowFloor
                    let similarity: Float
                    if anchor.vector.count == count, count > 0 {
                        var dot: Float = 0
                        if count >= 16 {
                            vDSP_dotpr(vector, 1, anchor.vector, 1, &dot, vDSP_Length(count))
                        } else {
                            for i in 0..<count { dot += vector[i] * anchor.vector[i] }
                        }
                        similarity = dot.isFinite ? dot : -1
                    } else {
                        similarity = -1
                    }
                    guard similarity >= min(floor, 0.35) else { return false }
                }
                var supporting = 0
                for anchor in independentAnchors {
                    let floor: Float = duration >= 4.5 && anchor.duration >= 4.5 ? threshold : lowFloor
                    let similarity: Float
                    if anchor.vector.count == count, count > 0 {
                        var dot: Float = 0
                        if count >= 16 {
                            vDSP_dotpr(vector, 1, anchor.vector, 1, &dot, vDSP_Length(count))
                        } else {
                            for i in 0..<count { dot += vector[i] * anchor.vector[i] }
                        }
                        similarity = dot.isFinite ? dot : -1
                    } else {
                        similarity = -1
                    }
                    if similarity >= floor {
                        supporting += 1
                    }
                }
                return supporting >= Int(ceil(Double(independentAnchors.count) * 0.6))
            }
        }

        struct SuperNode {
            var anchorIndices: [Int]
            var seedVector: [Float]
            var sumVector: [Float]
            var unitVector: [Float]
            var weight: Float
            var maxDuration: Double
            var knownName: String?
            var minAnchorIndex: Int
        }

        let vectors = input.map { segment -> [Float]? in
            guard segment.speakerEvidenceIsMixed != true else { return nil }
            if !isMicrophoneSegment(segment), segment.speaker == "Я" { return nil }
            return normalized(segment.embedding)
        }
        let durations = input.map { segment -> Double in
            guard segment.start.isFinite, segment.end.isFinite else { return 0 }
            let turn = segment.end - segment.start
            guard turn.isFinite, turn > 0 else { return 0 }
            guard let evidence = segment.embeddingDuration else { return turn }
            return evidence.isFinite && evidence > 0 ? min(turn, evidence) : 0
        }
        let matcher = VoiceMatcher(profiles: profiles)
        let known = vectors.map { $0.flatMap { matcher.identify($0) } }
        var vectorIDByValue: [[Float]: Int] = [:]
        var nextVectorID = 0
        let anchors: [Anchor] = input.indices.compactMap { i in
            guard durations[i] >= 2.5, let vector = vectors[i] else { return nil }
            let vid: Int
            if let existing = vectorIDByValue[vector] {
                vid = existing
            } else {
                vid = nextVectorID
                vectorIDByValue[vector] = vid
                nextVectorID += 1
            }
            return Anchor(
                index: i,
                vectorID: vid,
                vector: vector,
                duration: durations[i],
                start: input[i].start,
                end: input[i].end,
                weight: Float(min(10, durations[i]))
            )
        }

        func makeCluster(_ group: [Anchor]) -> Cluster {
            Cluster(anchors: group, knownNames: Set(group.compactMap { known[$0.index] }), normalize: normalized)
        }

        func reciprocalSupport(_ left: Cluster, _ right: Cluster) -> Bool {
            left.anchors.allSatisfy { anchor in
                right.supports(anchor.vector, duration: anchor.duration, threshold: clampedThreshold)
            } && right.anchors.allSatisfy { anchor in
                left.supports(anchor.vector, duration: anchor.duration, threshold: clampedThreshold)
            }
        }

        func isCorroborated(_ cluster: Cluster) -> Bool {
            cluster.independentAnchors.count >= 2 &&
            cluster.independentAnchors.reduce(0.0) { $0 + $1.duration } >= 6.0
        }

        func isInternallyValid(_ group: [Anchor]) -> Bool {
            Self.isGroupInternallyValid(group, known: known, clampedThreshold: clampedThreshold)
        }

        func canAppendIncrementally(
            _ newAnchors: [Anchor],
            nodeKnown: String?,
            to cluster: inout Cluster,
            supportsAlreadyVerified: Bool
        ) -> Bool {
            guard !newAnchors.isEmpty else { return true }
            if let nodeKnown, !cluster.knownNames.isEmpty, !cluster.knownNames.contains(nodeKnown) {
                return false
            }
            if !supportsAlreadyVerified {
                for anchor in newAnchors {
                    guard cluster.supports(anchor.vector, duration: anchor.duration, threshold: clampedThreshold) else {
                        return false
                    }
                }
            }
            if cluster.anchors.count + newAnchors.count <= 64 {
                return isInternallyValid(cluster.anchors + newAnchors)
            }
            guard newAnchors.count == 1 else {
                return isInternallyValid(cluster.anchors + newAnchors)
            }
            let anchor = newAnchors[0]
            if let anchorKnown = known[anchor.index], !cluster.knownNames.isEmpty, !cluster.knownNames.contains(anchorKnown) {
                return false
            }
            let dim = cluster.sum.count
            guard dim > 0, anchor.vector.count == dim else { return false }
            var newSum = cluster.sum
            let w = anchor.weight
            for d in 0..<dim { newSum[d] += anchor.vector[d] * w }
            guard let newUnitSum = normalized(newSum) else { return false }
            guard unitSimilarity(anchor.vector, newUnitSum) >= clampedThreshold else { return false }

            let lowFloor = min(clampedThreshold, 0.35)
            let hardVeto = min(clampedThreshold, 0.35)
            let newDurLong = anchor.duration >= 4.5
            let n = cluster.anchors.count
            let requiredSupport = Int(ceil(Double(n) * 0.6))

            cluster.ensureSupportCounts(clampedThreshold: clampedThreshold)
            var canUseIncrementalSupport = cluster.allIndependent && cluster.supportCounts?.count == n
            var newAnchorSupport = 0
            for i in 0..<n {
                let existing = cluster.anchors[i]
                guard unitSimilarity(existing.vector, newUnitSum) >= clampedThreshold else { return false }
                let pairSim = unitSimilarity(existing.vector, anchor.vector)
                guard pairSim >= hardVeto else { return false }
                if canUseIncrementalSupport {
                    if existing.vectorID == anchor.vectorID || !(anchor.end <= existing.start || existing.end <= anchor.start) {
                        canUseIncrementalSupport = false
                    } else {
                        let floor = (newDurLong && existing.duration >= 4.5) ? clampedThreshold : lowFloor
                        let supportsPair = pairSim >= floor
                        if supportsPair { newAnchorSupport += 1 }
                        let existingNewSupport = cluster.supportCounts![i] + (supportsPair ? 1 : 0)
                        guard existingNewSupport >= requiredSupport else { return false }
                    }
                }
            }
            if canUseIncrementalSupport {
                return newAnchorSupport >= requiredSupport
            }
            return isInternallyValid(cluster.anchors + newAnchors)
        }

        func greedyFallback(_ groupAnchors: [Anchor]) -> [Cluster] {
            var greedyClusters: [Cluster] = []
            let sorted = groupAnchors.sorted {
                $0.duration == $1.duration ? $0.index < $1.index : $0.duration > $1.duration
            }
            for anchor in sorted {
                var best: Int?
                var bestScore = clampedThreshold
                for c in greedyClusters.indices {
                    let score = greedyClusters[c].unitSum.map { unitSimilarity(anchor.vector, $0) } ?? -1
                    guard best == nil ? score >= bestScore : score > bestScore else { continue }
                    if let name = known[anchor.index], !greedyClusters[c].knownNames.isEmpty,
                       !greedyClusters[c].knownNames.contains(name) { continue }
                    guard greedyClusters[c].supports(anchor.vector, duration: anchor.duration, threshold: clampedThreshold) else { continue }
                    guard canAppendIncrementally([anchor], nodeKnown: known[anchor.index], to: &greedyClusters[c], supportsAlreadyVerified: true) else { continue }
                    best = c
                    bestScore = score
                }
                if let best {
                    greedyClusters[best].append(anchor, knownName: known[anchor.index], clampedThreshold: clampedThreshold, normalize: normalized)
                } else {
                    let names = Set(known[anchor.index].map { [$0] } ?? [])
                    greedyClusters.append(Cluster(anchors: [anchor], knownNames: names, normalize: normalized))
                }
            }
            return greedyClusters
        }

        func spectralKMeansParts(
            k: Int,
            m: Int,
            component: [Int],
            z: [Float],
            nodes: [SuperNode]
        ) -> [[Anchor]] {
            func squaredDistance(_ a: [Float], _ b: [Float]) -> Float {
                var sum: Float = 0
                for d in 0..<a.count {
                    let diff = a[d] - b[d]
                    sum += diff * diff
                }
                return sum
            }

            var rows: [[Float]] = []
            rows.reserveCapacity(m)
            for r in 0..<m {
                var row = [Float](repeating: 0, count: k)
                var normSq: Float = 0
                for c in 0..<k {
                    let val = z[c * m + r]
                    row[c] = val
                    normSq += val * val
                }
                let norm = normSq.squareRoot()
                if norm.isFinite && norm >= 1e-6 {
                    for c in 0..<k { row[c] /= norm }
                } else {
                    for c in 0..<k { row[c] = 0 }
                }
                rows.append(row)
            }

            var centers: [[Float]] = []
            centers.reserveCapacity(k)
            var firstCenter = 0
            var bestInitScore = -Float.infinity
            for r in 0..<m {
                let score = abs(z[m + r])
                if score > bestInitScore {
                    bestInitScore = score
                    firstCenter = r
                }
            }
            centers.append(rows[firstCenter])

            var minDistSq = [Float](repeating: Float.infinity, count: m)
            for _ in 1..<k {
                let lastCenter = centers[centers.count - 1]
                var bestR = 0
                var bestScore = -Float.infinity
                for r in 0..<m {
                    let d = squaredDistance(rows[r], lastCenter)
                    if d < minDistSq[r] { minDistSq[r] = d }
                    if minDistSq[r] > bestScore {
                        bestScore = minDistSq[r]
                        bestR = r
                    }
                }
                centers.append(rows[bestR])
            }

            var assignments = [Int](repeating: 0, count: m)
            for iter in 0..<30 {
                var changed = false
                for r in 0..<m {
                    var bestC = 0
                    var bestDist = Float.infinity
                    for c in 0..<k {
                        let d = squaredDistance(rows[r], centers[c])
                        if d < bestDist {
                            bestDist = d
                            bestC = c
                        }
                    }
                    if iter == 0 || assignments[r] != bestC {
                        assignments[r] = bestC
                        changed = true
                    }
                }
                if !changed { break }

                var sums = [[Float]](repeating: [Float](repeating: 0, count: k), count: k)
                var counts = [Int](repeating: 0, count: k)
                for r in 0..<m {
                    let c = assignments[r]
                    counts[c] += 1
                    for d in 0..<k { sums[c][d] += rows[r][d] }
                }

                var hadEmpty = false
                for c in 0..<k {
                    if counts[c] == 0 {
                        hadEmpty = true
                        var bestR = 0
                        var bestMinDist = -Float.infinity
                        for r in 0..<m {
                            var minDist = Float.infinity
                            for other in 0..<k where counts[other] > 0 {
                                let d = squaredDistance(rows[r], centers[other])
                                if d < minDist { minDist = d }
                            }
                            if minDist > bestMinDist {
                                bestMinDist = minDist
                                bestR = r
                            }
                        }
                        centers[c] = rows[bestR]
                        counts[c] = 1
                    } else {
                        var normSq: Float = 0
                        for d in 0..<k { normSq += sums[c][d] * sums[c][d] }
                        let norm = normSq.squareRoot()
                        if norm.isFinite && norm >= 1e-6 {
                            centers[c] = sums[c].map { $0 / norm }
                        }
                    }
                }
                if !hadEmpty && iter == 29 { break }
            }

            for r in 0..<m {
                var bestC = 0
                var bestDist = Float.infinity
                for c in 0..<k {
                    let d = squaredDistance(rows[r], centers[c])
                    if d < bestDist {
                        bestDist = d
                        bestC = c
                    }
                }
                assignments[r] = bestC
            }

            var grouped = [[Anchor]](repeating: [], count: k)
            for r in 0..<m {
                for anchorPos in nodes[component[r]].anchorIndices {
                    grouped[assignments[r]].append(anchors[anchorPos])
                }
            }
            return grouped.compactMap { group in
                guard !group.isEmpty else { return nil }
                return group.sorted { $0.index < $1.index }
            }
        }

        var clusters: [Cluster] = []
        if !anchors.isEmpty {
            func buildSuperNodes(seedThreshold: Float, unitThreshold: Float) -> [SuperNode] {
                let ordered = anchors.indices.sorted {
                    anchors[$0].duration == anchors[$1].duration
                        ? anchors[$0].index < anchors[$1].index
                        : anchors[$0].duration > anchors[$1].duration
                }
                var result: [SuperNode] = []
                for anchorPos in ordered {
                    let anchor = anchors[anchorPos]
                    let anchorKnown = known[anchor.index]
                    var bestIdx: Int?
                    var bestSim = unitThreshold
                    for nodeIdx in result.indices {
                        if let nodeKnown = result[nodeIdx].knownName,
                           let anchorKnown,
                           nodeKnown != anchorKnown {
                            continue
                        }
                        guard unitSimilarity(anchor.vector, result[nodeIdx].seedVector) >= seedThreshold else {
                            continue
                        }
                        let sim = unitSimilarity(anchor.vector, result[nodeIdx].unitVector)
                        if bestIdx == nil ? sim >= bestSim : sim > bestSim {
                            bestSim = sim
                            bestIdx = nodeIdx
                        }
                    }
                    if let bestIdx {
                        result[bestIdx].anchorIndices.append(anchorPos)
                        if result[bestIdx].sumVector.count == anchor.vector.count {
                            let w = anchor.weight
                            for d in result[bestIdx].sumVector.indices {
                                result[bestIdx].sumVector[d] += anchor.vector[d] * w
                            }
                            if let unit = normalized(result[bestIdx].sumVector) {
                                result[bestIdx].unitVector = unit
                            }
                        }
                        result[bestIdx].weight += anchor.weight
                        result[bestIdx].maxDuration = max(result[bestIdx].maxDuration, anchor.duration)
                        result[bestIdx].knownName = result[bestIdx].knownName ?? anchorKnown
                        result[bestIdx].minAnchorIndex = min(result[bestIdx].minAnchorIndex, anchor.index)
                    } else {
                        let w = anchor.weight
                        result.append(SuperNode(
                            anchorIndices: [anchorPos],
                            seedVector: anchor.vector,
                            sumVector: anchor.vector.map { $0 * w },
                            unitVector: anchor.vector,
                            weight: w,
                            maxDuration: anchor.duration,
                            knownName: anchorKnown,
                            minAnchorIndex: anchor.index
                        ))
                    }
                }
                return result
            }

            let nodes: [SuperNode]
            if anchors.count <= Self.maxSpectralNodes {
                nodes = anchors.indices.map { anchorPos in
                    let anchor = anchors[anchorPos]
                    let w = anchor.weight
                    return SuperNode(
                        anchorIndices: [anchorPos],
                        seedVector: anchor.vector,
                        sumVector: anchor.vector.map { $0 * w },
                        unitVector: anchor.vector,
                        weight: w,
                        maxDuration: anchor.duration,
                        knownName: known[anchor.index],
                        minAnchorIndex: anchor.index
                    )
                }
            } else {
                let firstPass = buildSuperNodes(seedThreshold: 0.86, unitThreshold: 0.88)
                if firstPass.count <= Self.maxSpectralNodes {
                    nodes = firstPass
                } else {
                    nodes = buildSuperNodes(seedThreshold: 0.82, unitThreshold: 0.82)
                }
            }

            // Cap the dense spectral graph at maxSpectralNodes = 512 so all dense matrices
            // remain <= 1.05 MB and LAPACK ssyevr stays bounded. Remaining overflow nodes
            // are attached incrementally afterward without O(N^2) dense allocations.
            let spectralNodes: [SuperNode]
            let overflowNodes: [SuperNode]
            if nodes.count <= Self.maxSpectralNodes {
                spectralNodes = nodes
                overflowNodes = []
            } else {
                let rankedIndices = nodes.indices.sorted { lhs, rhs in
                    let a = nodes[lhs], b = nodes[rhs]
                    if a.weight != b.weight { return a.weight > b.weight }
                    if a.maxDuration != b.maxDuration { return a.maxDuration > b.maxDuration }
                    return a.minAnchorIndex < b.minAnchorIndex
                }
                var isCore = [Bool](repeating: false, count: nodes.count)
                var coreCount = 0
                var keptKnownNames = Set<String>()
                for idx in rankedIndices {
                    if coreCount == Self.maxSpectralNodes { break }
                    if let name = nodes[idx].knownName, keptKnownNames.insert(name).inserted {
                        isCore[idx] = true
                        coreCount += 1
                    }
                }
                for idx in rankedIndices where !isCore[idx] {
                    if coreCount == Self.maxSpectralNodes { break }
                    isCore[idx] = true
                    coreCount += 1
                }
                spectralNodes = nodes.indices.compactMap { isCore[$0] ? nodes[$0] : nil }
                overflowNodes = rankedIndices.compactMap { isCore[$0] ? nil : nodes[$0] }
            }

            do {
                let mTotal = spectralNodes.count
                let dim = spectralNodes[0].unitVector.count
                let uniformDim = dim > 0 && spectralNodes.allSatisfy { $0.unitVector.count == dim }

                let weights: [Float] = {
                    var similarityMatrix = [Float](repeating: 0, count: mTotal * mTotal)
                    if uniformDim && mTotal >= 8 && dim >= 8 {
                        var uMatrix = [Float](repeating: 0, count: mTotal * dim)
                        for i in 0..<mTotal {
                            let base = i * dim
                            for d in 0..<dim {
                                uMatrix[base + d] = spectralNodes[i].unitVector[d]
                            }
                        }
                        var uTransposed = [Float](repeating: 0, count: dim * mTotal)
                        vDSP_mtrans(uMatrix, 1, &uTransposed, 1, vDSP_Length(dim), vDSP_Length(mTotal))
                        vDSP_mmul(
                            uMatrix, 1,
                            uTransposed, 1,
                            &similarityMatrix, 1,
                            vDSP_Length(mTotal), vDSP_Length(mTotal), vDSP_Length(dim)
                        )
                    } else {
                        for i in 0..<mTotal {
                            similarityMatrix[i * mTotal + i] = 1
                            for j in (i + 1)..<mTotal {
                                let s = VoiceMatcher.similarity(spectralNodes[i].unitVector, spectralNodes[j].unitVector)
                                similarityMatrix[i * mTotal + j] = s
                                similarityMatrix[j * mTotal + i] = s
                            }
                        }
                    }

                    var result = [Float](repeating: 0, count: mTotal * mTotal)
                    for i in 0..<mTotal {
                        for j in (i + 1)..<mTotal {
                            guard spectralNodes[i].unitVector.count == spectralNodes[j].unitVector.count else { continue }
                            if let nameI = spectralNodes[i].knownName, let nameJ = spectralNodes[j].knownName, nameI != nameJ {
                                continue
                            }
                            let floor: Float = (spectralNodes[i].maxDuration >= 4.5 && spectralNodes[j].maxDuration >= 4.5)
                                ? clampedThreshold : min(clampedThreshold, 0.35)
                            let s = similarityMatrix[i * mTotal + j]
                            let w: Float
                            if s < floor {
                                w = 0
                            } else if s <= clampedThreshold {
                                let span = max(1e-5, clampedThreshold - floor)
                                let t = max(0, (s - floor) / span)
                                w = max(1e-4, 0.05 * min(1.0, t * t))
                            } else {
                                let t = min(1.0, (s - clampedThreshold) / max(1e-5, 1.0 - clampedThreshold))
                                w = 0.05 + 0.95 * t * t * t
                            }
                            result[i * mTotal + j] = w
                            result[j * mTotal + i] = w
                        }
                    }
                    return result
                }()

                var visited = [Bool](repeating: false, count: mTotal)
                var components: [[Int]] = []
                for start in 0..<mTotal where !visited[start] {
                    visited[start] = true
                    var queue = [start]
                    var head = 0
                    while head < queue.count {
                        let u = queue[head]
                        head += 1
                        let rowBase = u * mTotal
                        for v in 0..<mTotal where !visited[v] && weights[rowBase + v] > 0 {
                            visited[v] = true
                            queue.append(v)
                        }
                    }
                    queue.sort()
                    components.append(queue)
                }

                func splitComponent(_ component: [Int]) -> [Cluster] {
                    let m = component.count
                    let compAnchors = component.flatMap { spectralNodes[$0].anchorIndices.map { anchors[$0] } }
                        .sorted { $0.index < $1.index }

                    if m == 1 {
                        if spectralNodes[component[0]].anchorIndices.count <= 1 || isInternallyValid(compAnchors) {
                            return [makeCluster(compAnchors)]
                        }
                        return greedyFallback(compAnchors)
                    }

                    if m == 2 {
                        let leftAnchors = spectralNodes[component[0]].anchorIndices.map { anchors[$0] }.sorted { $0.index < $1.index }
                        let rightAnchors = spectralNodes[component[1]].anchorIndices.map { anchors[$0] }.sorted { $0.index < $1.index }
                        let leftCluster = makeCluster(leftAnchors)
                        let rightCluster = makeCluster(rightAnchors)
                        if isInternallyValid(compAnchors) && reciprocalSupport(leftCluster, rightCluster) {
                            return [makeCluster(compAnchors)]
                        }
                        var twoClusters: [Cluster] = []
                        for (subAnchors, subCluster) in [(leftAnchors, leftCluster), (rightAnchors, rightCluster)] {
                            if subAnchors.count <= 1 || isInternallyValid(subAnchors) {
                                twoClusters.append(subCluster)
                            } else {
                                twoClusters.append(contentsOf: greedyFallback(subAnchors))
                            }
                        }
                        return twoClusters
                    }

                    var laplacian: [Float] = {
                        var wc = [Float](repeating: 0, count: m * m)
                        for r in 0..<m {
                            let srcRow = component[r] * mTotal
                            let dstRow = r * m
                            for c in 0..<m {
                                wc[dstRow + c] = weights[srcRow + component[c]]
                            }
                        }

                        if m >= 12 {
                            let knn = max(5, Int((0.35 * Double(m)).rounded()))
                            var keep = [Bool](repeating: false, count: m * m)
                            for r in 0..<m {
                                let rowBase = r * m
                                var neighbors: [(c: Int, w: Float)] = []
                                neighbors.reserveCapacity(m)
                                for c in 0..<m where c != r && wc[rowBase + c] > 0 {
                                    neighbors.append((c, wc[rowBase + c]))
                                }
                                neighbors.sort { $0.w == $1.w ? $0.c < $1.c : $0.w > $1.w }
                                for item in neighbors.prefix(knn) {
                                    keep[rowBase + item.c] = true
                                    keep[item.c * m + r] = true
                                }
                            }
                            for r in 0..<m {
                                let rowBase = r * m
                                for c in 0..<m where !keep[rowBase + c] {
                                    wc[rowBase + c] = 0
                                }
                            }
                        }

                        var deg = [Float](repeating: 0, count: m)
                        var degSum: Float = 0
                        for r in 0..<m {
                            let rowBase = r * m
                            var s: Float = 0
                            for c in 0..<m { s += wc[rowBase + c] }
                            deg[r] = s
                            degSum += s
                        }
                        let meanDeg = max(1e-6, degSum / Float(m))
                        let dReg = deg.map { max($0, 0.75 * meanDeg) }

                        var result = [Float](repeating: 0, count: m * m)
                        for i in 0..<m {
                            result[i * m + i] = deg[i] / dReg[i]
                            for j in (i + 1)..<m {
                                let val = -wc[i * m + j] / (dReg[i] * dReg[j]).squareRoot()
                                result[i * m + j] = val
                                result[j * m + i] = val
                            }
                        }
                        return result
                    }()

                    var n = Int32(m)
                    var lda = Int32(m)
                    var vl: Float = 0
                    var vu: Float = 0
                    var il: Int32 = 1
                    let iuInt = min(12, m)
                    var iu = Int32(iuInt)
                    var abstol: Float = 1e-7
                    var mFound: Int32 = 0
                    var w = [Float](repeating: 0, count: m)
                    var z = [Float](repeating: 0, count: m * iuInt)
                    var ldz = Int32(m)
                    var isuppz = [Int32](repeating: 0, count: 2 * max(1, iuInt))
                    var workQuery: Float = 0
                    var lwork: Int32 = -1
                    var iworkQuery: Int32 = 0
                    var liwork: Int32 = -1
                    var info: Int32 = 0

                    lapack_ssyevr(
                        "V", "I", "U",
                        &n, &laplacian, &lda,
                        &vl, &vu, &il, &iu, &abstol,
                        &mFound, &w, &z, &ldz, &isuppz,
                        &workQuery, &lwork, &iworkQuery, &liwork, &info
                    )

                    var eigenSuccess = false
                    if info == 0, workQuery.isFinite, workQuery >= 1, iworkQuery >= 1 {
                        let lworkVal = max(1, Int(workQuery))
                        let liworkVal = max(1, Int(iworkQuery))
                        var work = [Float](repeating: 0, count: lworkVal)
                        var iwork = [Int32](repeating: 0, count: liworkVal)
                        lwork = Int32(lworkVal)
                        liwork = Int32(liworkVal)
                        lapack_ssyevr(
                            "V", "I", "U",
                            &n, &laplacian, &lda,
                            &vl, &vu, &il, &iu, &abstol,
                            &mFound, &w, &z, &ldz, &isuppz,
                            &work, &lwork, &iwork, &liwork, &info
                        )
                        let foundM = Int(mFound)
                        eigenSuccess = info == 0
                            && foundM >= 2
                            && foundM <= iuInt
                            && w.prefix(foundM).allSatisfy(\.isFinite)
                            && z.prefix(foundM * m).allSatisfy(\.isFinite)
                    }

                    let wholeValid = isInternallyValid(compAnchors)
                    var lastParts: [[Anchor]]?
                    if eigenSuccess {
                        let foundM = Int(mFound)
                        if wholeValid && w[1] >= 0.35 {
                            return [makeCluster(compAnchors)]
                        }

                        var candidateKs: [Int] = []
                        if wholeValid {
                            candidateKs.append(1)
                        }
                        for k in 2..<foundM where w[k - 1] < 0.50 {
                            candidateKs.append(k)
                        }
                        if !wholeValid && candidateKs.isEmpty && foundM > 2 {
                            candidateKs = Array(2..<foundM)
                        }

                        var kGap = wholeValid ? 1 : 2
                        var bestGap = -Float.infinity
                        for k in candidateKs {
                            let gap = w[k] - w[k - 1]
                            if gap > bestGap {
                                bestGap = gap
                                kGap = k
                            }
                        }

                        let startK = max(wholeValid ? 1 : 2, kGap)
                        for k in startK...foundM {
                            if k == 1 {
                                return [makeCluster(compAnchors)]
                            }
                            let parts = spectralKMeansParts(
                                k: k,
                                m: m,
                                component: component,
                                z: z,
                                nodes: spectralNodes
                            )
                            lastParts = parts
                            if parts.allSatisfy(isInternallyValid) {
                                let partClusters = parts.map(makeCluster)
                                if wholeValid {
                                    var hasNonReciprocal = false
                                    outerPair: for i in partClusters.indices {
                                        for j in partClusters.indices where j > i {
                                            if !reciprocalSupport(partClusters[i], partClusters[j]) {
                                                hasNonReciprocal = true
                                                break outerPair
                                            }
                                        }
                                    }
                                    var hasDistinctCorroboratedPair = false
                                    if !hasNonReciprocal {
                                        outerCorr: for i in partClusters.indices where isCorroborated(partClusters[i]) {
                                            for j in partClusters.indices where j > i && isCorroborated(partClusters[j]) {
                                                if VoiceMatcher.similarity(partClusters[i].sum, partClusters[j].sum) < 0.80 {
                                                    hasDistinctCorroboratedPair = true
                                                    break outerCorr
                                                }
                                            }
                                        }
                                    }
                                    if hasNonReciprocal || hasDistinctCorroboratedPair {
                                        return partClusters
                                    }
                                    return [makeCluster(compAnchors)]
                                }
                                return partClusters
                            }
                        }
                    }

                    if wholeValid {
                        return [makeCluster(compAnchors)]
                    }

                    let groupsToFix = lastParts ?? [compAnchors]
                    var resolved: [Cluster] = []
                    for group in groupsToFix {
                        if isInternallyValid(group) {
                            resolved.append(makeCluster(group))
                        } else {
                            resolved.append(contentsOf: greedyFallback(group))
                        }
                    }
                    return resolved
                }

                for component in components {
                    clusters.append(contentsOf: splitComponent(component))
                }
            }

            if !overflowNodes.isEmpty {
                var unmatchedOverflow: [SuperNode] = []
                for node in overflowNodes {
                    let nodeAnchors = node.anchorIndices.map { anchors[$0] }.sorted { $0.index < $1.index }
                    let nodeKnown = node.knownName
                    var candidates: [(index: Int, score: Float, matchesKnown: Bool)] = []
                    for c in clusters.indices {
                        guard let unitSum = clusters[c].unitSum, unitSum.count == node.unitVector.count else { continue }
                        if let nodeKnown, !clusters[c].knownNames.isEmpty, !clusters[c].knownNames.contains(nodeKnown) {
                            continue
                        }
                        let score = unitSimilarity(node.unitVector, unitSum)
                        guard score >= clampedThreshold else { continue }
                        let matchesKnown = nodeKnown.map { clusters[c].knownNames.contains($0) } ?? false
                        candidates.append((c, score, matchesKnown))
                    }
                    candidates.sort {
                        if $0.score != $1.score { return $0.score > $1.score }
                        if $0.matchesKnown != $1.matchesKnown { return $0.matchesKnown && !$1.matchesKnown }
                        return $0.index < $1.index
                    }

                    var attached = false
                    for idx in candidates.indices {
                        let cand = candidates[idx]
                        guard canAppendIncrementally(
                            nodeAnchors,
                            nodeKnown: nodeKnown,
                            to: &clusters[cand.index],
                            supportsAlreadyVerified: false
                        ) else {
                            continue
                        }
                        let clusterKnownNames = clusters[cand.index].knownNames
                        var blockedByMargin = false
                        for otherIdx in candidates.indices where otherIdx != idx {
                            let other = candidates[otherIdx]
                            if let nodeKnown,
                               clusterKnownNames.contains(nodeKnown),
                               clusters[other.index].knownNames.contains(nodeKnown) {
                                continue
                            }
                            if cand.score - other.score < 0.04 {
                                let otherCluster = clusters[other.index]
                                let otherSupports = nodeAnchors.allSatisfy {
                                    otherCluster.supports($0.vector, duration: $0.duration, threshold: clampedThreshold)
                                }
                                if otherSupports {
                                    blockedByMargin = true
                                    break
                                }
                            } else if otherIdx > idx {
                                break
                            }
                        }
                        if !blockedByMargin {
                            clusters[cand.index].append(contentsOf: nodeAnchors, knownName: nodeKnown, clampedThreshold: clampedThreshold, normalize: normalized)
                            attached = true
                        }
                        break
                    }
                    if !attached {
                        unmatchedOverflow.append(node)
                    }
                }

                if !unmatchedOverflow.isEmpty {
                    var overflowClusters: [Cluster] = []
                    for node in unmatchedOverflow {
                        let nodeAnchors = node.anchorIndices.map { anchors[$0] }.sorted { $0.index < $1.index }
                        let nodeKnown = node.knownName
                        var best: Int?
                        var bestScore = clampedThreshold
                        for c in overflowClusters.indices {
                            guard let unitSum = overflowClusters[c].unitSum, unitSum.count == node.unitVector.count else { continue }
                            if let nodeKnown, !overflowClusters[c].knownNames.isEmpty,
                               !overflowClusters[c].knownNames.contains(nodeKnown) {
                                continue
                            }
                            let score = unitSimilarity(node.unitVector, unitSum)
                            guard best == nil ? score >= bestScore : score > bestScore else { continue }
                            guard canAppendIncrementally(
                                nodeAnchors,
                                nodeKnown: nodeKnown,
                                to: &overflowClusters[c],
                                supportsAlreadyVerified: false
                            ) else { continue }
                            best = c
                            bestScore = score
                        }
                        if let best {
                            overflowClusters[best].append(contentsOf: nodeAnchors, knownName: nodeKnown, clampedThreshold: clampedThreshold, normalize: normalized)
                        } else if nodeAnchors.count <= 1 || isInternallyValid(nodeAnchors) {
                            let names = Set(nodeKnown.map { [$0] } ?? [])
                            overflowClusters.append(Cluster(anchors: nodeAnchors, knownNames: names, normalize: normalized))
                        } else {
                            overflowClusters.append(contentsOf: greedyFallback(nodeAnchors))
                        }
                    }
                    clusters.append(contentsOf: overflowClusters)
                }
            }
        }

        clusters.sort {
            ($0.anchors.map(\.index).min() ?? Int.max) < ($1.anchors.map(\.index).min() ?? Int.max)
        }

        // Reconcile fragments only after enough independent evidence exists,
        // without re-merging distinct corroborated voices split spectrally.
        var merged = true
        while merged {
            merged = false
            outer: for a in clusters.indices {
                for b in clusters.indices where b > a {
                    let left = clusters[a], right = clusters[b]
                    guard left.sum.count == right.sum.count,
                          left.knownNames.union(right.knownNames).count <= 1 else { continue }
                    let centroidSimilarity = VoiceMatcher.similarity(left.sum, right.sum)
                    let bothCorroboratedLowCosine = isCorroborated(left) && isCorroborated(right) && centroidSimilarity < 0.80
                    let highSimilarity = centroidSimilarity >= max(clampedThreshold, 0.80)
                    let matureMerge = left.independentAnchors.count + right.independentAnchors.count >= 6
                        && centroidSimilarity >= clampedThreshold
                        && !bothCorroboratedLowCosine
                    guard highSimilarity || matureMerge,
                          reciprocalSupport(left, right) else { continue }
                    clusters[a].merge(clusters[b], normalize: normalized)
                    clusters.remove(at: b)
                    merged = true
                    break outer
                }
            }
        }

        clusters.sort {
            ($0.anchors.map(\.index).min() ?? Int.max) < ($1.anchors.map(\.index).min() ?? Int.max)
        }

        var membership: [Int: Int] = [:]
        for (clusterIndex, cluster) in clusters.enumerated() {
            for anchor in cluster.anchors {
                membership[anchor.index] = clusterIndex
            }
        }

        // A name belongs to a coherent voice, not just to the clearest phrase.
        // Require independent turns and corroborated enrollment (or repeated
        // direct recognition), and never propagate conflicting named evidence.
        let clusterNames: [String?] = clusters.map { cluster in
            guard cluster.knownNames.count <= 1,
                  let name = matcher.identify(cluster.sum),
                  cluster.knownNames.isEmpty || cluster.knownNames.contains(name) else { return nil }
            let corroboratedProfile = matcher.identify(cluster.sum, requiringCorroboration: true) == name
            let evidence = cluster.anchors.filter { corroboratedProfile || known[$0.index] == name }
            let independentPair = evidence.contains { first in
                evidence.contains { second in
                    first.index != second.index && first.vectorID != second.vectorID &&
                    (input[first.index].end <= input[second.index].start || input[second.index].end <= input[first.index].start) &&
                    first.duration + second.duration >= 6
                }
            }
            return independentPair ? name : nil
        }
        func matchedCluster(for index: Int) -> (cluster: Int, supportedName: String?)? {
            guard let vector = vectors[index] else { return nil }
            let ranked = clusters.indices.compactMap { cluster -> (Int, Float)? in
                guard let unitSum = clusters[cluster].unitSum, vector.count == unitSum.count else { return nil }
                let score = unitSimilarity(vector, unitSum)
                guard score >= clampedThreshold,
                      clusters[cluster].supports(vector, duration: durations[index], threshold: clampedThreshold) else { return nil }
                return (cluster, score)
            }.sorted { $0.1 > $1.1 }
            guard let best = ranked.first,
                  membership[index].map({ $0 == best.0 }) ?? true else { return nil }
            let supportedName = clusterNames[best.0].flatMap { name in
                matcher.supportsInheritedName(name, embedding: vector) ? name : nil
            }
            // Separate acoustic variants of a confirmed identity are not
            // competing people. Still inspect every later candidate for a
            // different identity or an unnamed voice inside the same margin.
            let competitor = ranked.dropFirst().first { candidate in
                supportedName == nil || clusterNames[candidate.0] != supportedName
            }
            guard competitor.map({ best.1 - $0.1 >= 0.04 }) ?? true else { return nil }
            return (best.0, supportedName)
        }

        var result = input
        var micHandled = false
        var micIsSingleSelfVoice = false
        var micSelfClusterID: Int?

        let micIndices = input.indices.filter { isMicrophoneSegment(input[$0]) }
        if !micIndices.isEmpty {
            let micVectorIndices = micIndices.filter { vectors[$0] != nil }
            if micVectorIndices.isEmpty {
                for i in micIndices {
                    result[i].speaker = input[i].speakerEvidenceIsMixed == true
                        ? TranscriptSegment.unidentifiedSpeaker
                        : "Я"
                }
                micHandled = true
            } else {
                var micClusterIDs = Set<Int>()
                var micKnownNames = Set<String>()
                var micClusterByIndex: [Int: Int] = [:]
                micClusterByIndex.reserveCapacity(micVectorIndices.count)
                for i in micVectorIndices {
                    if let cid = membership[i] ?? matchedCluster(for: i)?.cluster {
                        micClusterIDs.insert(cid)
                        micClusterByIndex[i] = cid
                        if let cname = clusterNames[cid] {
                            micKnownNames.insert(cname)
                        }
                    }
                    if let kname = known[i] {
                        micKnownNames.insert(kname)
                    }
                }

                let micHasForeignProfile = micKnownNames.contains { $0 != "Я" }
                var clusterHasRemoteAnchor = [Bool](repeating: false, count: clusters.count)
                for (cid, cluster) in clusters.enumerated() {
                    clusterHasRemoteAnchor[cid] = cluster.anchors.contains { !isMicrophoneSegment(input[$0.index]) }
                }
                let micSharesRemoteCluster = micClusterIDs.contains { cid in
                    clusterNames[cid] != "Я" && clusterHasRemoteAnchor[cid]
                }

                let micHasDistinctUnclusteredVoice: Bool = {
                    if micClusterIDs.count == 1, let cid = micClusterIDs.first, let centroid = clusters[cid].unitSum {
                        for i in micVectorIndices where micClusterByIndex[i] != cid {
                            if let vec = vectors[i], vec.count == centroid.count, unitSimilarity(vec, centroid) < 0.45 {
                                return true
                            }
                        }
                        return false
                    }
                    if micClusterIDs.isEmpty, micVectorIndices.count >= 2, let firstVec = vectors[micVectorIndices[0]] {
                        var farIdx = micVectorIndices[0]
                        var minSim: Float = .greatestFiniteMagnitude
                        for i in micVectorIndices.dropFirst() {
                            guard let vec = vectors[i], vec.count == firstVec.count else { continue }
                            let sim = unitSimilarity(firstVec, vec)
                            if sim < 0.45 {
                                return true
                            }
                            if sim < minSim {
                                minSim = sim
                                farIdx = i
                            }
                        }
                        if farIdx != micVectorIndices[0], let farVec = vectors[farIdx] {
                            for i in micVectorIndices where i != farIdx {
                                guard let vec = vectors[i], vec.count == farVec.count else { continue }
                                if unitSimilarity(farVec, vec) < 0.45 {
                                    return true
                                }
                            }
                        }
                    }
                    return false
                }()

                let micHasMultipleVoices = micClusterIDs.count >= 2
                    || micKnownNames.count >= 2
                    || micHasDistinctUnclusteredVoice

                let hasSelfProfile = matcher.hasProfile(named: "Я")
                let micCentroid: [Float]? = {
                    guard let firstVec = vectors[micVectorIndices[0]] else { return nil }
                    let dim = firstVec.count
                    guard dim > 0 else { return nil }
                    var sum = [Float](repeating: 0, count: dim)
                    for i in micVectorIndices {
                        guard let vec = vectors[i], vec.count == dim else { continue }
                        for d in 0..<dim { sum[d] += vec[d] }
                    }
                    return normalized(sum)
                }()

                if !micHasForeignProfile && !micSharesRemoteCluster && !micHasMultipleVoices {
                    if !hasSelfProfile {
                        micIsSingleSelfVoice = true
                    } else {
                        micIsSingleSelfVoice = (micKnownNames == ["Я"])
                            || (micCentroid.map { matcher.supportsInheritedName("Я", embedding: $0) } ?? false)
                    }
                } else {
                    micIsSingleSelfVoice = false
                }

                if micIsSingleSelfVoice {
                    if micClusterIDs.count == 1 {
                        micSelfClusterID = micClusterIDs.first
                    }
                    for i in micIndices {
                        result[i].speaker = input[i].speakerEvidenceIsMixed == true
                            ? TranscriptSegment.unidentifiedSpeaker
                            : "Я"
                    }
                    micHandled = true
                }
            }
        }

        let nonSelfClusterCount = clusters.count - (micSelfClusterID != nil ? 1 : 0)
        let soleUnidentifiedVoice = nonSelfClusterCount == 1
            && input.indices.allSatisfy { (micIsSingleSelfVoice && isMicrophoneSegment(input[$0])) || known[$0] == nil }
        var names: [Int: String] = [:]
        var reservedNames = Set(profiles.map(\.name))
        var nextAnonymous = 1
        for i in input.indices {
            if micHandled && isMicrophoneSegment(input[i]) {
                continue
            }
            if input[i].speakerEvidenceIsMixed == true {
                result[i].speaker = TranscriptSegment.unidentifiedSpeaker
                continue
            }
            guard vectors[i] != nil else {
                if isMicrophoneSegment(input[i]) {
                    result[i].speaker = TranscriptSegment.unidentifiedSpeaker
                }
                continue
            }
            if let name = known[i] { result[i].speaker = name; continue }
            guard let match = matchedCluster(for: i) else {
                result[i].speaker = TranscriptSegment.unidentifiedSpeaker
                continue
            }
            if clusterNames[match.cluster] != nil {
                // Conflicting identity evidence cannot create a second displayed
                // voice inside this named acoustic cluster. Keep the uncertainty
                // explicit until this turn independently supports its name.
                result[i].speaker = match.supportedName ?? TranscriptSegment.unidentifiedSpeaker
                continue
            }
            if match.cluster == micSelfClusterID {
                result[i].speaker = TranscriptSegment.unidentifiedSpeaker
                continue
            }
            // One isolated observation cannot establish another person in a
            // multi-voice recording. Require independent clean evidence before
            // introducing a numbered identity; keep a sole clear voice usable.
            let independent = clusters[match.cluster].independentAnchors
            guard soleUnidentifiedVoice || (independent.count >= 2 && independent.reduce(0, { $0 + $1.duration }) >= 6) else {
                result[i].speaker = TranscriptSegment.unidentifiedSpeaker
                continue
            }
            if names[match.cluster] == nil {
                while reservedNames.contains("Спикер \(nextAnonymous)") { nextAnonymous += 1 }
                let name = "Спикер \(nextAnonymous)"
                names[match.cluster] = name
                reservedNames.insert(name)
                nextAnonymous += 1
            }
            result[i].speaker = names[match.cluster]!
        }
        return result
    }
}

/// Enrollment rejects sustained competing speech, not brief interference or
/// missing diarization evidence. The latter is an abstention by the model.
enum SpeakerSampleQuality {
    static func hasSustainedConflict(_ activity: [(speaker: Int, start: Double, end: Double)]) -> Bool {
        var durations: [Int: Double] = [:]
        for (speaker, turns) in Dictionary(grouping: activity, by: \.speaker) {
            let ranges = turns.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
                .sorted { $0.start < $1.start }
            var end = -Double.infinity
            for turn in ranges {
                durations[speaker, default: 0] += max(0, turn.end - max(turn.start, end))
                end = max(end, turn.end)
            }
        }
        guard let dominant = durations.values.max(), dominant > 0 else { return false }
        let competing = durations.values.reduce(0, +) - dominant
        // A short interjection/noise event must not disable an otherwise useful
        // voice. Bound tolerance both relatively and in absolute time.
        let tolerance = min(1.5, dominant * 0.20)
        return competing > tolerance
    }
}
