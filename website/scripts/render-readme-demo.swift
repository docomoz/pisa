import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

func exitWithError(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

struct RGB {
    var r: UInt8
    var g: UInt8
    var b: UInt8
}

func makeScaledRGBABuffer(
    from pixelBuffer: CVPixelBuffer,
    width: Int,
    height: Int,
    colorSpace: CGColorSpace
) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb: pixelBuffer) }

    let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
    let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
    let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        exitWithError("Failed to lock CVPixelBuffer base address")
    }

    let srcBitmapInfo = CGBitmapInfo(
        rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    )
    guard let srcCtx = CGContext(
        data: baseAddress,
        width: srcWidth,
        height: srcHeight,
        bitsPerComponent: 8,
        bytesPerRow: srcBytesPerRow,
        space: colorSpace,
        bitmapInfo: srcBitmapInfo.rawValue
    ), let srcImage = srcCtx.makeImage() else {
        exitWithError("Failed to build source CGImage from CVPixelBuffer")
    }

    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    let dstBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let dstCtx = CGContext(
        data: &buffer,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: dstBitmapInfo.rawValue
    ) else {
        exitWithError("Failed to create destination CGContext")
    }
    dstCtx.interpolationQuality = .high
    dstCtx.draw(srcImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
}

private func CVPixelBufferUnlockBaseAddress(pb: CVPixelBuffer) {
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
}

func sampleFrameBuffers(
    from inputURL: URL,
    stride frameStride: Int,
    targetWidth: Int,
    targetHeight: Int,
    colorSpace: CGColorSpace
) -> [[UInt8]] {
    let asset = AVURLAsset(url: inputURL)
    let semaphore = DispatchSemaphore(value: 0)
    var videoTrack: AVAssetTrack?
    var trackError: Error?

    Task {
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            videoTrack = tracks.first
        } catch {
            trackError = error
        }
        semaphore.signal()
    }
    semaphore.wait()

    if let trackError {
        exitWithError("Failed to load video track: \(trackError)")
    }
    guard let track = videoTrack else {
        exitWithError("No video track found in \(inputURL.path)")
    }

    let reader: AVAssetReader
    do {
        reader = try AVAssetReader(asset: asset)
    } catch {
        exitWithError("Failed to create AVAssetReader: \(error)")
    }

    let outputSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
    ]
    let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
    trackOutput.alwaysCopiesSampleData = false
    guard reader.canAdd(trackOutput) else {
        exitWithError("Cannot add AVAssetReaderTrackOutput")
    }
    reader.add(trackOutput)

    guard reader.startReading() else {
        exitWithError("AVAssetReader failed to start: \(reader.error?.localizedDescription ?? "unknown")")
    }

    var buffers: [[UInt8]] = []
    var rawIndex = 0
    while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
        if rawIndex % frameStride == 0,
           let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            buffers.append(
                makeScaledRGBABuffer(
                    from: pixelBuffer,
                    width: targetWidth,
                    height: targetHeight,
                    colorSpace: colorSpace
                )
            )
        }
        rawIndex += 1
    }

    if reader.status == .failed {
        exitWithError("AVAssetReader failed mid-stream: \(reader.error?.localizedDescription ?? "unknown")")
    }
    print("Read \(rawIndex) source frames, sampled \(buffers.count) frames (stride \(frameStride))")
    return buffers
}

// MARK: - Median-Cut 255-color Palette & GIF89a Delta Encoder

func buildMedianCutPalette(from frames: [[UInt8]], width: Int, height: Int, maxColors: Int = 255) -> [RGB] {
    var counts: [UInt32: Int] = [:]
    counts.reserveCapacity(16384)
    for fi in stride(from: 0, to: frames.count, by: 4) {
        let buf = frames[fi]
        for y in stride(from: 0, to: height, by: 3) {
            let rowOff = y * width * 4
            for x in stride(from: 0, to: width, by: 3) {
                let p = rowOff + x * 4
                let packed = (UInt32(buf[p]) << 16) | (UInt32(buf[p + 1]) << 8) | UInt32(buf[p + 2])
                counts[packed, default: 0] += 1
            }
        }
    }

    struct ColorCount {
        var r: UInt8
        var g: UInt8
        var b: UInt8
        var count: Int
    }

    let items = counts.map { (k, v) in
        ColorCount(
            r: UInt8((k >> 16) & 0xFF),
            g: UInt8((k >> 8) & 0xFF),
            b: UInt8(k & 0xFF),
            count: v
        )
    }

    struct Box {
        var items: ArraySlice<ColorCount>
        var totalWeight: Int
        var rMin: UInt8
        var rMax: UInt8
        var gMin: UInt8
        var gMax: UInt8
        var bMin: UInt8
        var bMax: UInt8
        var maxRange: Int {
            max(Int(rMax) - Int(rMin), max(Int(gMax) - Int(gMin), Int(bMax) - Int(bMin)))
        }
    }

    func makeBox(_ slice: ArraySlice<ColorCount>) -> Box {
        var rMin: UInt8 = 255, rMax: UInt8 = 0
        var gMin: UInt8 = 255, gMax: UInt8 = 0
        var bMin: UInt8 = 255, bMax: UInt8 = 0
        var total = 0
        for c in slice {
            if c.r < rMin { rMin = c.r }; if c.r > rMax { rMax = c.r }
            if c.g < gMin { gMin = c.g }; if c.g > gMax { gMax = c.g }
            if c.b < bMin { bMin = c.b }; if c.b > bMax { bMax = c.b }
            total += c.count
        }
        return Box(
            items: slice,
            totalWeight: total,
            rMin: rMin, rMax: rMax,
            gMin: gMin, gMax: gMax,
            bMin: bMin, bMax: bMax
        )
    }

    var boxes = [makeBox(items[...])]
    while boxes.count < maxColors {
        var bestIdx = -1
        var bestScore = -1.0
        for (i, b) in boxes.enumerated() {
            if b.items.count <= 1 || b.maxRange == 0 { continue }
            let score = Double(b.maxRange) * pow(Double(b.totalWeight), 0.35)
            if score > bestScore {
                bestScore = score
                bestIdx = i
            }
        }
        if bestIdx < 0 { break }
        let box = boxes.remove(at: bestIdx)
        var arr = Array(box.items)
        let rSpan = Int(box.rMax) - Int(box.rMin)
        let gSpan = Int(box.gMax) - Int(box.gMin)
        let bSpan = Int(box.bMax) - Int(box.bMin)
        if rSpan >= gSpan && rSpan >= bSpan {
            arr.sort { $0.r < $1.r }
        } else if gSpan >= bSpan {
            arr.sort { $0.g < $1.g }
        } else {
            arr.sort { $0.b < $1.b }
        }
        let half = box.totalWeight / 2
        var acc = 0
        var split = 1
        for i in 0..<(arr.count - 1) {
            acc += arr[i].count
            split = i + 1
            if acc >= half { break }
        }
        boxes.append(makeBox(arr[..<split]))
        boxes.append(makeBox(arr[split...]))
    }

    var opaqueColors: [RGB] = [RGB(r: 255, g: 255, b: 255)]
    opaqueColors.append(contentsOf: boxes.prefix(maxColors - 1).map { b in
        var rSum = 0, gSum = 0, bSum = 0, wSum = 0
        for c in b.items {
            rSum += Int(c.r) * c.count
            gSum += Int(c.g) * c.count
            bSum += Int(c.b) * c.count
            wSum += c.count
        }
        if wSum == 0 { return RGB(r: 0, g: 0, b: 0) }
        return RGB(
            r: UInt8(rSum / wSum),
            g: UInt8(gSum / wSum),
            b: UInt8(bSum / wSum)
        )
    })
    // Keep index 0 = pure white (255,255,255); sort remaining opaque colors by luminance so PNG Sub/Up filters compress tightly
    let tailSorted = opaqueColors.dropFirst().sorted { a, b in
        let la = 299 * Int(a.r) + 587 * Int(a.g) + 114 * Int(a.b)
        let lb = 299 * Int(b.r) + 587 * Int(b.g) + 114 * Int(b.b)
        return la > lb
    }
    var palette = [opaqueColors[0]] + tailSorted
    while palette.count < 256 {
        palette.append(RGB(r: 0, g: 0, b: 0))
    }
    return palette
}

func buildLUT(palette: [RGB], count: Int) -> [UInt8] {
    var lut = [UInt8](repeating: 0, count: 32768)
    for r5 in 0..<32 {
        let r = (r5 << 3) | (r5 >> 2)
        for g5 in 0..<32 {
            let g = (g5 << 3) | (g5 >> 2)
            for b5 in 0..<32 {
                let b = (b5 << 3) | (b5 >> 2)
                var bestIdx = 0
                var bestDist = Int.max
                for i in 0..<count {
                    let dr = r - Int(palette[i].r)
                    let dg = g - Int(palette[i].g)
                    let db = b - Int(palette[i].b)
                    let dist = dr * dr * 2 + dg * dg * 4 + db * db
                    if dist < bestDist {
                        bestDist = dist
                        bestIdx = i
                    }
                }
                lut[(r5 << 10) | (g5 << 5) | b5] = UInt8(bestIdx)
            }
        }
    }
    return lut
}

@inline(__always)
func nearestColor(_ r: Int, _ g: Int, _ b: Int, lut: [UInt8]) -> UInt8 {
    let r5 = max(0, min(31, r >> 3))
    let g5 = max(0, min(31, g >> 3))
    let b5 = max(0, min(31, b >> 3))
    return lut[(r5 << 10) | (g5 << 5) | b5]
}

func encodeGIFLZW(_ indices: [UInt8]) -> Data {
    let minCodeSize = 8
    let clearCode = 1 << minCodeSize
    let eoiCode = clearCode + 1

    var out = Data()
    out.append(UInt8(minCodeSize))

    var subBlock = [UInt8]()
    subBlock.reserveCapacity(255)
    var bitBuf: UInt32 = 0
    var bitCount = 0

    @inline(__always)
    func emit(_ code: Int, _ width: Int) {
        bitBuf |= UInt32(code) << bitCount
        bitCount += width
        while bitCount >= 8 {
            subBlock.append(UInt8(bitBuf & 0xFF))
            bitBuf >>= 8
            bitCount -= 8
            if subBlock.count == 255 {
                out.append(255)
                out.append(contentsOf: subBlock)
                subBlock.removeAll(keepingCapacity: true)
            }
        }
    }

    var codeSize = minCodeSize + 1
    var nextCode = eoiCode + 1
    var dict = [Int](repeating: -1, count: 4096 * 256)

    func resetDict() {
        dict.withUnsafeMutableBufferPointer { $0.initialize(repeating: -1) }
        codeSize = minCodeSize + 1
        nextCode = eoiCode + 1
    }

    emit(clearCode, codeSize)
    var prefix = Int(indices[0])
    for i in 1..<indices.count {
        let k = Int(indices[i])
        let slot = (prefix << 8) | k
        let existing = dict[slot]
        if existing != -1 {
            prefix = existing
        } else {
            emit(prefix, codeSize)
            if nextCode < 4096 {
                dict[slot] = nextCode
                nextCode += 1
                if nextCode > (1 << codeSize) && codeSize < 12 {
                    codeSize += 1
                }
            } else {
                emit(clearCode, codeSize)
                resetDict()
            }
            prefix = k
        }
    }
    emit(prefix, codeSize)
    emit(eoiCode, codeSize)
    if bitCount > 0 {
        subBlock.append(UInt8(bitBuf & 0xFF))
    }
    if !subBlock.isEmpty {
        out.append(UInt8(subBlock.count))
        out.append(contentsOf: subBlock)
    }
    out.append(0)
    return out
}

func appendU16(_ data: inout Data, _ v: UInt16) {
    data.append(UInt8(v & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
}

// MARK: - Indexed Delta APNG Writer (8-bit PLTE + tRNS)

private let pngCRC32Table: [UInt32] = (0..<256).map { i in
    var c = UInt32(i)
    for _ in 0..<8 {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
    }
    return c
}

func crc32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    var c: UInt32 = 0xFFFFFFFF
    for b in bytes {
        c = pngCRC32Table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
    }
    return c ^ 0xFFFFFFFF
}

func zlibCompress(_ raw: [UInt8]) -> Data {
    var dstLen = compressBound(uLong(raw.count))
    var dst = [UInt8](repeating: 0, count: Int(dstLen))
    let rc = raw.withUnsafeBytes { srcPtr -> Int32 in
        compress2(
            &dst,
            &dstLen,
            srcPtr.bindMemory(to: UInt8.self).baseAddress!,
            uLong(raw.count),
            Z_BEST_COMPRESSION
        )
    }
    guard rc == Z_OK else {
        exitWithError("zlib compress2 failed with code \(rc)")
    }
    return Data(dst[..<Int(dstLen)])
}

func appendU32BE(_ data: inout Data, _ v: UInt32) {
    data.append(UInt8((v >> 24) & 0xFF))
    data.append(UInt8((v >> 16) & 0xFF))
    data.append(UInt8((v >> 8) & 0xFF))
    data.append(UInt8(v & 0xFF))
}

func appendU16BE(_ data: inout Data, _ v: UInt16) {
    data.append(UInt8((v >> 8) & 0xFF))
    data.append(UInt8(v & 0xFF))
}

func appendPNGChunk(_ out: inout Data, type: String, payload: Data) {
    let typeBytes = Array(type.utf8)
    precondition(typeBytes.count == 4)
    appendU32BE(&out, UInt32(payload.count))
    var crcInput = Data(capacity: 4 + payload.count)
    crcInput.append(contentsOf: typeBytes)
    crcInput.append(payload)
    out.append(crcInput)
    let crcVal = crcInput.withUnsafeBytes { crc32($0) }
    appendU32BE(&out, crcVal)
}

func encodePNGScanlines(_ cropped: [UInt8], width: Int, height: Int) -> Data {
    var raw = [UInt8]()
    raw.reserveCapacity((width + 1) * height)
    for y in 0..<height {
        raw.append(0)
        let rowStart = y * width
        raw.append(contentsOf: cropped[rowStart..<(rowStart + width)])
    }
    return zlibCompress(raw)
}

func computeDeltaFrames(
    frames: [[UInt8]],
    width: Int,
    height: Int,
    palette: [RGB],
    lut: [UInt8]
) -> [(minX: Int, minY: Int, w: Int, h: Int, indices: [UInt8], delayMultiplier: Int)] {
    var displayed = [UInt8](repeating: 0, count: width * height * 3)
    var displayedIdx = [UInt8](repeating: 255, count: width * height)
    let bayer2x2: [Int] = [-4, 2, 3, -2]

    @inline(__always)
    func quantizePixel(_ r: Int, _ g: Int, _ b: Int, x: Int, y: Int) -> UInt8 {
        if r >= 252 && g >= 252 && b >= 252 { return 0 }
        let baseIdx = nearestColor(r, g, b, lut: lut)
        let bc = palette[Int(baseIdx)]
        let err = abs(r - Int(bc.r)) + abs(g - Int(bc.g)) + abs(b - Int(bc.b))
        if err <= 36 { return baseIdx }
        let d = bayer2x2[(y & 1) * 2 + (x & 1)]
        return nearestColor(r + d, g + d, b + d, lut: lut)
    }

    var result: [(minX: Int, minY: Int, w: Int, h: Int, indices: [UInt8], delayMultiplier: Int)] = []
    result.reserveCapacity(frames.count)

    for (fi, buf) in frames.enumerated() {
        var minX = width, minY = height, maxX = -1, maxY = -1
        var fullIndices = [UInt8](repeating: 255, count: width * height)
        var changedCount = 0

        if fi == 0 {
            minX = 0; minY = 0; maxX = width - 1; maxY = height - 1
            changedCount = width * height
            for y in 0..<height {
                for x in 0..<width {
                    let idxPos = y * width + x
                    let p = idxPos * 4
                    let r = Int(buf[p]), g = Int(buf[p + 1]), b = Int(buf[p + 2])
                    let ci = quantizePixel(r, g, b, x: x, y: y)
                    fullIndices[idxPos] = ci
                    displayedIdx[idxPos] = ci
                    let c = palette[Int(ci)]
                    let dp = idxPos * 3
                    displayed[dp] = c.r; displayed[dp + 1] = c.g; displayed[dp + 2] = c.b
                }
            }
        } else {
            var candChanged = [Bool](repeating: false, count: width * height)
            var candIdx = [UInt8](repeating: 255, count: width * height)
            var candDiff = [Int](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let idxPos = y * width + x
                    let p = idxPos * 4
                    let dp = idxPos * 3
                    let r = Int(buf[p]), g = Int(buf[p + 1]), b = Int(buf[p + 2])
                    let dr = abs(r - Int(displayed[dp]))
                    let dg = abs(g - Int(displayed[dp + 1]))
                    let db = abs(b - Int(displayed[dp + 2]))
                    let isWhiteNow = (r >= 250 && g >= 250 && b >= 250)
                    let isWhiteWas = (displayedIdx[idxPos] == 0)
                    let maxDiff = max(dr, max(dg, db))
                    if isWhiteNow && isWhiteWas {
                        continue
                    }
                    if maxDiff <= 3 {
                        continue
                    }
                    let ci = quantizePixel(r, g, b, x: x, y: y)
                    if ci == displayedIdx[idxPos] {
                        continue
                    }
                    candChanged[idxPos] = true
                    candIdx[idxPos] = ci
                    candDiff[idxPos] = maxDiff
                }
            }
            for y in 0..<height {
                for x in 0..<width {
                    let idxPos = y * width + x
                    if !candChanged[idxPos] { continue }
                    if candDiff[idxPos] <= 10 {
                        let hasNeighbor =
                            (x > 0 && candChanged[idxPos - 1]) ||
                            (x + 1 < width && candChanged[idxPos + 1]) ||
                            (y > 0 && candChanged[idxPos - width]) ||
                            (y + 1 < height && candChanged[idxPos + width])
                        if !hasNeighbor { continue }
                    }
                    let ci = candIdx[idxPos]
                    let c = palette[Int(ci)]
                    let dp = idxPos * 3
                    fullIndices[idxPos] = ci
                    displayedIdx[idxPos] = ci
                    displayed[dp] = c.r; displayed[dp + 1] = c.g; displayed[dp + 2] = c.b
                    changedCount += 1
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                }
            }
            // Merge nearly-static hold frames into previous frame while guaranteeing > 220 total frames
            let remaining = frames.count - fi
            if changedCount < 350 && !result.isEmpty && (result.count + remaining) > 220 {
                result[result.count - 1].delayMultiplier += 1
                continue
            }
            if maxX < minX {
                minX = 0; minY = 0; maxX = 0; maxY = 0
            }
        }

        let cw = maxX - minX + 1
        let ch = maxY - minY + 1
        var cropped = [UInt8](repeating: 255, count: cw * ch)
        for y in minY...maxY {
            let srcStart = y * width + minX
            let dstStart = (y - minY) * cw
            cropped.replaceSubrange(dstStart..<(dstStart + cw), with: fullIndices[srcStart..<(srcStart + cw)])
        }
        result.append((minX, minY, cw, ch, cropped, 1))
    }
    return result
}

func writeDeltaIndexedAPNG(
    frames: [[UInt8]],
    width: Int,
    height: Int,
    delaySeconds: Double,
    to outputURL: URL
) {
    let colorCount = 40
    let palette = buildMedianCutPalette(from: frames, width: width, height: height, maxColors: colorCount)
    let lut = buildLUT(palette: palette, count: colorCount)
    let deltas = computeDeltaFrames(frames: frames, width: width, height: height, palette: palette, lut: lut)

    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    var ihdr = Data()
    appendU32BE(&ihdr, UInt32(width))
    appendU32BE(&ihdr, UInt32(height))
    ihdr.append(8) // bit depth
    ihdr.append(3) // indexed-color
    ihdr.append(0) // compression
    ihdr.append(0) // filter
    ihdr.append(0) // interlace
    appendPNGChunk(&png, type: "IHDR", payload: ihdr)

    var plte = Data(capacity: 256 * 3)
    for c in palette {
        plte.append(c.r); plte.append(c.g); plte.append(c.b)
    }
    appendPNGChunk(&png, type: "PLTE", payload: plte)

    var trns = Data(repeating: 0xFF, count: 256)
    trns[255] = 0x00
    appendPNGChunk(&png, type: "tRNS", payload: trns)

    var actl = Data()
    appendU32BE(&actl, UInt32(deltas.count))
    appendU32BE(&actl, 0) // infinite plays
    appendPNGChunk(&png, type: "acTL", payload: actl)

    let baseDelayNum = max(1, Int((delaySeconds * 100.0).rounded()))
    let delayDen: UInt16 = 100
    var seq: UInt32 = 0

    for (fi, delta) in deltas.enumerated() {
        var fctl = Data()
        appendU32BE(&fctl, seq); seq += 1
        appendU32BE(&fctl, UInt32(delta.w))
        appendU32BE(&fctl, UInt32(delta.h))
        appendU32BE(&fctl, UInt32(delta.minX))
        appendU32BE(&fctl, UInt32(delta.minY))
        appendU16BE(&fctl, UInt16(min(65535, baseDelayNum * delta.delayMultiplier)))
        appendU16BE(&fctl, delayDen)
        fctl.append(0) // APNG_DISPOSE_OP_NONE
        fctl.append(fi == 0 ? 0 : 1) // SOURCE for frame 0, OVER for delta frames
        appendPNGChunk(&png, type: "fcTL", payload: fctl)

        let compressed = encodePNGScanlines(delta.indices, width: delta.w, height: delta.h)
        if fi == 0 {
            appendPNGChunk(&png, type: "IDAT", payload: compressed)
        } else {
            var fdat = Data(capacity: 4 + compressed.count)
            appendU32BE(&fdat, seq); seq += 1
            fdat.append(compressed)
            appendPNGChunk(&png, type: "fdAT", payload: fdat)
        }
    }

    appendPNGChunk(&png, type: "IEND", payload: Data())

    try? FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    do {
        try png.write(to: outputURL)
    } catch {
        exitWithError("Failed to write APNG to \(outputURL.path): \(error)")
    }
}

func writeDeltaGIF89a(
    frames: [[UInt8]],
    width: Int,
    height: Int,
    delaySeconds: Double,
    to outputURL: URL
) {
    let colorCount = 40
    let palette = buildMedianCutPalette(from: frames, width: width, height: height, maxColors: colorCount)
    let lut = buildLUT(palette: palette, count: colorCount)
    let deltas = computeDeltaFrames(frames: frames, width: width, height: height, palette: palette, lut: lut)

    var gif = Data()
    gif.append(contentsOf: Array("GIF89a".utf8))
    appendU16(&gif, UInt16(width))
    appendU16(&gif, UInt16(height))
    gif.append(0xF7)
    gif.append(0)
    gif.append(0)
    for c in palette {
        gif.append(c.r)
        gif.append(c.g)
        gif.append(c.b)
    }

    gif.append(contentsOf: [0x21, 0xFF, 0x0B])
    gif.append(contentsOf: Array("NETSCAPE2.0".utf8))
    gif.append(contentsOf: [0x03, 0x01, 0x00, 0x00, 0x00])

    let baseDelayCentisec = max(1, Int((delaySeconds * 100.0).rounded()))

    for delta in deltas {
        gif.append(contentsOf: [0x21, 0xF9, 0x04, 0x05])
        appendU16(&gif, UInt16(min(65535, baseDelayCentisec * delta.delayMultiplier)))
        gif.append(255)
        gif.append(0)

        gif.append(0x2C)
        appendU16(&gif, UInt16(delta.minX))
        appendU16(&gif, UInt16(delta.minY))
        appendU16(&gif, UInt16(delta.w))
        appendU16(&gif, UInt16(delta.h))
        gif.append(0)
        gif.append(encodeGIFLZW(delta.indices))
    }

    gif.append(0x3B)
    try? FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    do {
        try gif.write(to: outputURL)
    } catch {
        exitWithError("Failed to write GIF to \(outputURL.path): \(error)")
    }
}

func writeImageIOAnimated(
    buffers: [[UInt8]],
    width: Int,
    height: Int,
    colorSpace: CGColorSpace,
    utType: String,
    delaySeconds: Double,
    webpQuality: Double,
    to outputURL: URL
) {
    try? FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try? FileManager.default.removeItem(at: outputURL)

    guard let dest = CGImageDestinationCreateWithURL(
        outputURL as CFURL,
        utType as CFString,
        buffers.count,
        nil
    ) else {
        exitWithError("Failed to create CGImageDestination for \(utType)")
    }

    let containerProps: CFDictionary
    let frameProps: CFDictionary
    if utType == "org.webmproject.webp" {
        containerProps = [kCGImagePropertyWebPDictionary: [kCGImagePropertyWebPLoopCount: 0]] as CFDictionary
        frameProps = [
            kCGImageDestinationLossyCompressionQuality: webpQuality,
            kCGImagePropertyWebPDictionary: [kCGImagePropertyWebPDelayTime: delaySeconds],
        ] as CFDictionary
    } else {
        containerProps = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary
        frameProps = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delaySeconds]] as CFDictionary
    }
    CGImageDestinationSetProperties(dest, containerProps)

    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    for var buf in buffers {
        guard let ctx = CGContext(
            data: &buf,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ), let img = ctx.makeImage() else {
            exitWithError("Failed to wrap buffer in CGImage")
        }
        CGImageDestinationAddImage(dest, img, frameProps)
    }
    guard CGImageDestinationFinalize(dest) else {
        exitWithError("CGImageDestinationFinalize failed for \(outputURL.path)")
    }
}

func extractCompositedFrame(
    from sourceURL: URL,
    at targetIndex: Int,
    width: Int,
    height: Int,
    colorSpace: CGColorSpace
) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
        exitWithError("Failed to open output for verification at \(sourceURL.path)")
    }
    let count = CGImageSourceGetCount(src)
    guard count > 0 else {
        exitWithError("Output contains 0 frames")
    }
    let clampedIndex = min(targetIndex, count - 1)

    if sourceURL.pathExtension.lowercased() != "gif" {
        guard let img = CGImageSourceCreateImageAtIndex(src, clampedIndex, nil) else {
            exitWithError("Failed to decode frame #\(clampedIndex)")
        }
        return img
    }

    // Composite GIF frames 0...clampedIndex using each frame's GIF bounds and disposal
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let canvas = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        exitWithError("Failed to create verification canvas")
    }

    for i in 0...clampedIndex {
        guard let frameImg = CGImageSourceCreateImageAtIndex(src, i, nil) else {
            exitWithError("Failed to decode GIF frame #\(i)")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let gifDict = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let left = (gifDict?["Left" as CFString] as? CGFloat)
            ?? (props?[kCGImagePropertyPixelWidth] != nil ? 0 : 0)
        let top = (gifDict?["Top" as CFString] as? CGFloat) ?? 0
        let fw = CGFloat(frameImg.width)
        let fh = CGFloat(frameImg.height)
        // CGContext has bottom-left origin
        let rect = CGRect(x: left, y: CGFloat(height) - top - fh, width: fw, height: fh)
        canvas.draw(frameImg, in: rect)
    }

    guard let composited = canvas.makeImage() else {
        exitWithError("Failed to extract composited frame #\(clampedIndex)")
    }
    return composited
}

func savePNG(_ image: CGImage, to url: URL) {
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        exitWithError("Failed to create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        exitWithError("Failed to finalize PNG at \(url.path)")
    }
}

guard CommandLine.arguments.count == 3 || CommandLine.arguments.count == 4 else {
    exitWithError("Usage: render-readme-demo.swift <input_mp4> <output_file> [frame_png]")
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let frameOutURL: URL = {
    if CommandLine.arguments.count == 4 {
        return URL(fileURLWithPath: CommandLine.arguments[3])
    }
    return outputURL.deletingLastPathComponent().appendingPathComponent("demo-anim-frame.png")
}()

guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
    exitWithError("Failed to create sRGB color space")
}

let targetWidth = 960
let targetHeight = 584
let frameStride = 3
let delaySeconds = 0.10

let buffers = sampleFrameBuffers(
    from: inputURL,
    stride: frameStride,
    targetWidth: targetWidth,
    targetHeight: targetHeight,
    colorSpace: srgb
)
guard !buffers.isEmpty else {
    exitWithError("No frames decoded from \(inputURL.path)")
}

let ext = outputURL.pathExtension.lowercased()
let supported = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])

if ext == "webp" {
    guard supported.contains("org.webmproject.webp") else {
        exitWithError("ImageIO on this macOS does not support writing org.webmproject.webp; pass .gif or .png")
    }
    writeImageIOAnimated(
        buffers: buffers,
        width: targetWidth,
        height: targetHeight,
        colorSpace: srgb,
        utType: "org.webmproject.webp",
        delaySeconds: delaySeconds,
        webpQuality: 0.78,
        to: outputURL
    )
} else if ext == "png" || ext == "apng" {
    writeDeltaIndexedAPNG(
        frames: buffers,
        width: targetWidth,
        height: targetHeight,
        delaySeconds: delaySeconds,
        to: outputURL
    )
} else if ext == "gif" {
    writeDeltaGIF89a(
        frames: buffers,
        width: targetWidth,
        height: targetHeight,
        delaySeconds: delaySeconds,
        to: outputURL
    )
} else {
    exitWithError("Unsupported output extension .\(ext); use .webp, .gif, or .png")
}

guard let verifySrc = CGImageSourceCreateWithURL(outputURL as CFURL, nil) else {
    exitWithError("Failed to open output at \(outputURL.path)")
}
let frameCount = CGImageSourceGetCount(verifySrc)
let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
let mb = Double(bytes) / (1024.0 * 1024.0)
print(String(
    format: "Wrote %@ (%dx%d, %d frames, %lld bytes / %.2f MB)",
    outputURL.path,
    targetWidth,
    targetHeight,
    frameCount,
    bytes,
    mb
))

guard frameCount > 200 else {
    exitWithError("Expected > 200 frames, got \(frameCount)")
}

let inspectIndex = min(120, frameCount - 1)
let decodedFrame = extractCompositedFrame(
    from: outputURL,
    at: inspectIndex,
    width: targetWidth,
    height: targetHeight,
    colorSpace: srgb
)
savePNG(decodedFrame, to: frameOutURL)
print("Saved decoded frame #\(inspectIndex) to \(frameOutURL.path) (\(decodedFrame.width)x\(decodedFrame.height))")
