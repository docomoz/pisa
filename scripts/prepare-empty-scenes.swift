#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

// Converts the 10 raw white-paper Style D .jpg scenes into crisp @2x Alpha-Template PNGs
// (pure black RGB + luma-derived alpha) and erases static clouds/steam/smoke/draft-lines
// where live SwiftUI Canvas layers render smoothly on top.
// Usage on macOS:
//   swift prepare-empty-scenes.swift <input_raw_dir> <output_Resources_EmptyScenes_dir>

struct EraseEllipse {
    let cx, cy, rx, ry: Double
}

let eraseMap: [String: [EraseEllipse]] = [
    "01_balcony_pisa": [
        .init(cx: 0.455, cy: 0.252, rx: 0.082, ry: 0.052), // static cloud
        .init(cx: 0.339, cy: 0.562, rx: 0.026, ry: 0.052)  // static steam
    ],
    "02_train_sea": [
        .init(cx: 0.420, cy: 0.335, rx: 0.085, ry: 0.058), // static cloud
        .init(cx: 0.428, cy: 0.625, rx: 0.026, ry: 0.054)  // static steam
    ],
    "03_dog_mountains": [
        .init(cx: 0.625, cy: 0.235, rx: 0.145, ry: 0.084), // static cloud
        .init(cx: 0.521, cy: 0.680, rx: 0.026, ry: 0.052)  // static steam
    ],
    "04_lake_boat_cat": [
        .init(cx: 0.620, cy: 0.215, rx: 0.165, ry: 0.115)  // static cloud
    ],
    "05_cafe_rain": [
        .init(cx: 0.439, cy: 0.575, rx: 0.026, ry: 0.054)  // static steam
    ],
    "06_cat_laptop": [
        .init(cx: 0.488, cy: 0.430, rx: 0.085, ry: 0.072), // static draft lines inside screen
        .init(cx: 0.421, cy: 0.435, rx: 0.024, ry: 0.065)  // left ends of the draft lines
    ],
    "07_two_cats_roof": [
        .init(cx: 0.662, cy: 0.318, rx: 0.042, ry: 0.040)  // static birds
    ],
    "08_cat_window": [],
    "09_dog_sleep_lamp": [
        .init(cx: 0.726, cy: 0.562, rx: 0.026, ry: 0.052)  // static steam
    ],
    "10_cabin_pines": [
        .init(cx: 0.565, cy: 0.285, rx: 0.048, ry: 0.148), // static chimney smoke
        .init(cx: 0.576, cy: 0.152, rx: 0.025, ry: 0.023), // upper smoke tip
        .init(cx: 0.550, cy: 0.403, rx: 0.020, ry: 0.034), // smoke just above the chimney
        .init(cx: 0.468, cy: 0.258, rx: 0.076, ry: 0.050), // static cloud
        .init(cx: 0.465, cy: 0.285, rx: 0.066, ry: 0.015), // lower cloud edge
        .init(cx: 0.520, cy: 0.281, rx: 0.012, ry: 0.014)  // right cloud tip
    ]
]

func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: swift prepare-empty-scenes.swift <raw_dir> <out_dir>\n", stderr)
    exit(1)
}

let inDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let targetWidth = 960
let targetHeight = 540

for (name, erasers) in eraseMap.sorted(by: { $0.key < $1.key }) {
    let srcURL = inDir.appendingPathComponent("\(name).jpg")
    guard let srcImage = NSImage(contentsOf: srcURL),
          let cgSrc = srcImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        fputs("Failed to read \(srcURL.path)\n", stderr)
        exit(1)
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: targetWidth * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let rgba = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        fputs("Failed to create CGContext\n", stderr)
        exit(1)
    }
    ctx.interpolationQuality = .high
    ctx.draw(cgSrc, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

    for y in 0..<targetHeight {
        let v = (Double(y) + 0.5) / Double(targetHeight)
        for x in 0..<targetWidth {
            let u = (Double(x) + 0.5) / Double(targetWidth)
            let idx = (y * targetWidth + x) * 4
            let r = Double(rgba[idx]) / 255.0
            let g = Double(rgba[idx + 1]) / 255.0
            let b = Double(rgba[idx + 2]) / 255.0
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            var alpha = max(0.0, min(1.0, (0.97 - luma) / 0.48))

            for e in erasers {
                let dx = (u - e.cx) / e.rx
                let dy = (v - e.cy) / e.ry
                let d2 = dx * dx + dy * dy
                let mask = smoothstep(1.0, 0.14, d2)
                alpha *= (1.0 - smoothstep(0.05, 0.35, mask))
            }

            // Pure black RGB with premultiplied alpha for SwiftUI .renderingMode(.template)
            rgba[idx] = 0
            rgba[idx + 1] = 0
            rgba[idx + 2] = 0
            rgba[idx + 3] = UInt8(max(0, min(255, Int((alpha * 255.0).rounded()))))
        }
    }

    guard let outCG = ctx.makeImage() else {
        fputs("Failed to create output image for \(name)\n", stderr)
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: outCG)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(name)\n", stderr)
        exit(1)
    }
    let dstURL = outDir.appendingPathComponent("\(name).png")
    try pngData.write(to: dstURL)
    print("Wrote \(dstURL.lastPathComponent) (\(pngData.count / 1024) KB)")
}
