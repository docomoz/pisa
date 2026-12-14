#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

// Converts the 20 raw white-paper scenes (.jpg for retained originals, .png for finer artwork)
// into crisp @2x 1280×720 Alpha-Template PNGs (pure black RGB + luma-derived alpha),
// extracts native graphite sprites (clouds, carved autumn leaves, butterfly, distant birds)
// directly from the same artwork BEFORE erasing them from the base plate, so moving elements
// share 100% identical graphite texture, stroke weight, and shading with the base illustration.
//
// Usage on macOS:
//   swift prepare-empty-scenes.swift <input_raw_dir> <output_Resources_EmptyScenes_dir>

struct EraseEllipse {
    let cx, cy, rx, ry: Double
}

struct SpriteExtractSpec {
    let name: String
    let ellipses: [EraseEllipse]
}

struct ScenePrepSpec {
    let name: String
    let ext: String
    /// Luma-to-alpha divisor:
    /// - 0.48 for the 5 retained .jpg scenes
    /// - 0.32 for the 15 finer .png scenes
    let densityDivisor: Double
    let erasers: [EraseEllipse]
    let sprites: [SpriteExtractSpec]
}

let sceneSpecs: [ScenePrepSpec] = [
    .init(
        name: "01_balcony_pisa", ext: "jpg", densityDivisor: 0.48,
        erasers: [
            .init(cx: 0.455, cy: 0.252, rx: 0.082, ry: 0.052), // static cloud
            .init(cx: 0.339, cy: 0.562, rx: 0.026, ry: 0.052)  // static steam
        ],
        sprites: [
            .init(name: "sprite_cloud_01", ellipses: [
                .init(cx: 0.455, cy: 0.252, rx: 0.082, ry: 0.052)
            ])
        ]
    ),
    .init(
        name: "02_train_sea", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.569, cy: 0.245, rx: 0.082, ry: 0.052), // static cloud inside window (clear of frame)
            .init(cx: 0.428, cy: 0.305, rx: 0.032, ry: 0.028)  // static birds inside window
        ],
        sprites: [
            .init(name: "sprite_cloud_02", ellipses: [
                .init(cx: 0.569, cy: 0.245, rx: 0.082, ry: 0.052)
            ]),
            .init(name: "sprite_birds_02", ellipses: [
                .init(cx: 0.428, cy: 0.305, rx: 0.032, ry: 0.028)
            ])
        ]
    ),
    .init(
        name: "03_dog_mountains", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.605, cy: 0.238, rx: 0.115, ry: 0.062)  // static cloud
        ],
        sprites: [
            .init(name: "sprite_cloud_03", ellipses: [
                .init(cx: 0.605, cy: 0.238, rx: 0.115, ry: 0.062)
            ])
        ]
    ),
    .init(
        name: "04_lake_boat_cat", ext: "jpg", densityDivisor: 0.48,
        erasers: [
            .init(cx: 0.620, cy: 0.215, rx: 0.165, ry: 0.115)  // static cloud and its lower edges
        ],
        sprites: [
            .init(name: "sprite_cloud_04", ellipses: [
                .init(cx: 0.620, cy: 0.215, rx: 0.165, ry: 0.115)
            ])
        ]
    ),
    .init(
        name: "05_cafe_rain", ext: "jpg", densityDivisor: 0.48,
        erasers: [
            .init(cx: 0.439, cy: 0.575, rx: 0.026, ry: 0.054)  // static steam
        ],
        sprites: []
    ),
    .init(
        name: "06_cat_laptop", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.476, cy: 0.430, rx: 0.073, ry: 0.073), // static draft lines inside screen
            .init(cx: 0.433, cy: 0.382, rx: 0.018, ry: 0.009), // upper left line end
            .init(cx: 0.518, cy: 0.382, rx: 0.018, ry: 0.009), // upper right line end
            .init(cx: 0.433, cy: 0.477, rx: 0.018, ry: 0.009)  // lower left line end, above the cat ear
        ],
        sprites: []
    ),
    .init(
        name: "07_two_cats_roof", ext: "jpg", densityDivisor: 0.48,
        erasers: [
            .init(cx: 0.662, cy: 0.318, rx: 0.042, ry: 0.040)  // static birds
        ],
        sprites: [
            .init(name: "sprite_birds_07", ellipses: [
                .init(cx: 0.662, cy: 0.318, rx: 0.042, ry: 0.040)
            ])
        ]
    ),
    .init(name: "08_cat_window", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(name: "09_dog_sleep_lamp", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(
        name: "10_cabin_pines", ext: "jpg", densityDivisor: 0.48,
        erasers: [
            .init(cx: 0.565, cy: 0.285, rx: 0.048, ry: 0.148), // static chimney smoke
            .init(cx: 0.576, cy: 0.152, rx: 0.025, ry: 0.023), // upper smoke tip
            .init(cx: 0.550, cy: 0.403, rx: 0.020, ry: 0.034), // smoke just above the chimney
            .init(cx: 0.468, cy: 0.258, rx: 0.076, ry: 0.050), // static cloud
            .init(cx: 0.465, cy: 0.285, rx: 0.066, ry: 0.015), // lower cloud edge
            .init(cx: 0.520, cy: 0.281, rx: 0.012, ry: 0.014)  // right cloud tip
        ],
        sprites: [
            .init(name: "sprite_cloud_10", ellipses: [
                .init(cx: 0.468, cy: 0.258, rx: 0.076, ry: 0.050),
                .init(cx: 0.465, cy: 0.285, rx: 0.066, ry: 0.015),
                .init(cx: 0.520, cy: 0.281, rx: 0.012, ry: 0.014)
            ])
        ]
    ),
    .init(name: "11_bicycle_canal", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(name: "12_cat_vinyl", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(
        name: "13_hammock_pines", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.542, cy: 0.288, rx: 0.058, ry: 0.036), // static cloud
            .init(cx: 0.458, cy: 0.348, rx: 0.020, ry: 0.024)  // static butterfly
        ],
        sprites: [
            .init(name: "sprite_cloud_13", ellipses: [
                .init(cx: 0.542, cy: 0.288, rx: 0.058, ry: 0.036)
            ]),
            .init(name: "sprite_butterfly_13", ellipses: [
                .init(cx: 0.458, cy: 0.348, rx: 0.020, ry: 0.024)
            ])
        ]
    ),
    .init(
        name: "14_dog_autumn_path", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.483, cy: 0.335, rx: 0.020, ry: 0.038), // static falling leaf 1
            .init(cx: 0.558, cy: 0.400, rx: 0.020, ry: 0.036), // static falling leaf 2
            .init(cx: 0.568, cy: 0.562, rx: 0.020, ry: 0.035), // static falling leaf 3
            .init(cx: 0.568, cy: 0.710, rx: 0.017, ry: 0.026)  // static falling leaf 4 (clear of path)
        ],
        sprites: [
            .init(name: "sprite_leaf_1", ellipses: [
                .init(cx: 0.483, cy: 0.335, rx: 0.020, ry: 0.038)
            ]),
            .init(name: "sprite_leaf_2", ellipses: [
                .init(cx: 0.558, cy: 0.400, rx: 0.020, ry: 0.036)
            ]),
            .init(name: "sprite_leaf_3", ellipses: [
                .init(cx: 0.568, cy: 0.562, rx: 0.020, ry: 0.035)
            ])
        ]
    ),
    .init(name: "15_vintage_tram", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(name: "16_bookshelf_cat", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(
        name: "17_lighthouse_sailboat", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.624, cy: 0.291, rx: 0.156, ry: 0.084), // static cloud
            .init(cx: 0.582, cy: 0.440, rx: 0.045, ry: 0.040)  // static seabirds
        ],
        sprites: [
            .init(name: "sprite_cloud_17", ellipses: [
                .init(cx: 0.624, cy: 0.291, rx: 0.156, ry: 0.084)
            ]),
            .init(name: "sprite_birds_17", ellipses: [
                .init(cx: 0.582, cy: 0.440, rx: 0.045, ry: 0.040)
            ])
        ]
    ),
    .init(name: "18_fox_forest", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(name: "19_balcony_telescope", ext: "png", densityDivisor: 0.32, erasers: [], sprites: []),
    .init(
        name: "20_park_bench_leaves", ext: "png", densityDivisor: 0.32,
        erasers: [
            .init(cx: 0.508, cy: 0.412, rx: 0.018, ry: 0.032), // static falling leaf 1
            .init(cx: 0.493, cy: 0.474, rx: 0.014, ry: 0.022), // static falling leaf 2
            .init(cx: 0.594, cy: 0.494, rx: 0.022, ry: 0.032), // static falling leaf 3
            .init(cx: 0.665, cy: 0.585, rx: 0.018, ry: 0.032), // static falling leaf 4
            .init(cx: 0.636, cy: 0.672, rx: 0.018, ry: 0.028)  // static falling leaf 5
        ],
        sprites: [
            .init(name: "sprite_leaf_4", ellipses: [
                .init(cx: 0.594, cy: 0.494, rx: 0.022, ry: 0.032)
            ])
        ]
    )
]

func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)
}

func ellipseWeight(u: Double, v: Double, e: EraseEllipse) -> Double {
    let dx = (u - e.cx) / e.rx
    let dy = (v - e.cy) / e.ry
    let d2 = dx * dx + dy * dy
    let mask = smoothstep(1.0, 0.14, d2)
    return smoothstep(0.05, 0.35, mask)
}

func writeAlphaTemplatePNG(alphaGrid: [UInt8], width: Int, height: Int, to url: URL) throws -> Int {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let rgba = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        fputs("Failed to create output CGContext for \(url.lastPathComponent)\n", stderr)
        exit(1)
    }
    for i in 0..<(width * height) {
        let idx = i * 4
        rgba[idx] = 0
        rgba[idx + 1] = 0
        rgba[idx + 2] = 0
        rgba[idx + 3] = alphaGrid[i]
    }
    guard let outCG = ctx.makeImage() else {
        fputs("Failed to create output image for \(url.lastPathComponent)\n", stderr)
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: outCG)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(url.lastPathComponent)\n", stderr)
        exit(1)
    }
    try pngData.write(to: url)
    return pngData.count
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: swift prepare-empty-scenes.swift <raw_dir> <out_dir>\n", stderr)
    exit(1)
}

let inDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let targetWidth = 1280
let targetHeight = 720

for spec in sceneSpecs {
    let srcURL = inDir.appendingPathComponent("\(spec.name).\(spec.ext)")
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

    var rawAlpha = [Double](repeating: 0, count: targetWidth * targetHeight)
    var plateAlpha = [UInt8](repeating: 0, count: targetWidth * targetHeight)

    for y in 0..<targetHeight {
        let v = (Double(y) + 0.5) / Double(targetHeight)
        for x in 0..<targetWidth {
            let u = (Double(x) + 0.5) / Double(targetWidth)
            let px = y * targetWidth + x
            let idx = px * 4
            let r = Double(rgba[idx]) / 255.0
            let g = Double(rgba[idx + 1]) / 255.0
            let b = Double(rgba[idx + 2]) / 255.0
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            let base = max(0.0, min(1.0, (0.97 - luma) / spec.densityDivisor))
            rawAlpha[px] = base

            var remaining = base
            for e in spec.erasers {
                remaining *= (1.0 - ellipseWeight(u: u, v: v, e: e))
            }
            plateAlpha[px] = UInt8(max(0, min(255, Int((remaining * 255.0).rounded()))))
        }
    }

    let plateURL = outDir.appendingPathComponent("\(spec.name).png")
    let plateBytes = try writeAlphaTemplatePNG(alphaGrid: plateAlpha, width: targetWidth, height: targetHeight, to: plateURL)
    print("Wrote \(plateURL.lastPathComponent) (\(plateBytes / 1024) KB, density \(spec.densityDivisor))")

    // Extract native graphite sprites from the un-erased rawAlpha buffer so they match the base artwork 1:1.
    for sp in spec.sprites {
        var minX = targetWidth, maxX = -1, minY = targetHeight, maxY = -1
        var fullSprite = [UInt8](repeating: 0, count: targetWidth * targetHeight)

        for y in 0..<targetHeight {
            let v = (Double(y) + 0.5) / Double(targetHeight)
            for x in 0..<targetWidth {
                let u = (Double(x) + 0.5) / Double(targetWidth)
                var keep = 0.0
                for e in sp.ellipses {
                    keep = max(keep, ellipseWeight(u: u, v: v, e: e))
                }
                if keep <= 0.001 { continue }
                let px = y * targetWidth + x
                let a = UInt8(max(0, min(255, Int((rawAlpha[px] * keep * 255.0).rounded()))))
                if a > 0 {
                    fullSprite[px] = a
                    if a >= 6 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else {
            fputs("Empty sprite extracted for \(sp.name) from \(spec.name)\n", stderr)
            exit(1)
        }

        let pad = 3
        let cropX0 = max(0, minX - pad)
        let cropY0 = max(0, minY - pad)
        let cropX1 = min(targetWidth - 1, maxX + pad)
        let cropY1 = min(targetHeight - 1, maxY + pad)
        let cw = cropX1 - cropX0 + 1
        let ch = cropY1 - cropY0 + 1

        var cropped = [UInt8](repeating: 0, count: cw * ch)
        for cy in 0..<ch {
            let sy = cropY0 + cy
            for cx in 0..<cw {
                cropped[cy * cw + cx] = fullSprite[sy * targetWidth + (cropX0 + cx)]
            }
        }

        let spURL = outDir.appendingPathComponent("\(sp.name).png")
        let spBytes = try writeAlphaTemplatePNG(alphaGrid: cropped, width: cw, height: ch, to: spURL)
        print("  Sprite \(spURL.lastPathComponent) (\(cw)x\(ch), \(max(1, spBytes / 1024)) KB)")
    }
}
