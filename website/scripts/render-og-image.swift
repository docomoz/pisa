import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func exitWithError(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func loadCGImage(at path: String) -> CGImage {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        exitWithError("Failed to load image at \(path)")
    }
    return image
}

func drawPisaMark(in ctx: CGContext, origin: CGPoint, height: CGFloat, fill: NSColor) {
    // Geometry from website/dist/assets/mark.svg (viewBox 0 0 1024 1024)
    let bars: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat)] = [
        (222, 594, 92, 150),
        (344, 464, 92, 310),
        (466, 214, 92, 600),
        (588, 489, 92, 285),
        (710, 539, 92, 230),
    ]
    let minX: CGFloat = 222
    let minY: CGFloat = 214
    let rawHeight: CGFloat = 600
    let s = height / rawHeight

    ctx.saveGState()
    ctx.setFillColor(fill.cgColor)
    for bar in bars {
        let rect = CGRect(
            x: origin.x + (bar.x - minX) * s,
            y: origin.y + (bar.y - minY) * s,
            width: bar.w * s,
            height: bar.h * s
        )
        let radius = rect.width / 2.0
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.fillPath()
    }
    ctx.restoreGState()
}

func downscale(_ image: CGImage, to width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage {
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        exitWithError("Failed to create downscale CGContext")
    }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let result = ctx.makeImage() else {
        exitWithError("Failed to produce downscaled image")
    }
    return result
}

func savePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        exitWithError("Failed to create PNG destination at \(path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        exitWithError("Failed to write PNG at \(path)")
    }
}

guard CommandLine.arguments.count == 3 else {
    exitWithError("Usage: render-og-image.swift <meeting_png> <output_png>")
}

let meetingPath = CommandLine.arguments[1]
let outputPath = CommandLine.arguments[2]
let meetingImage = loadCGImage(at: meetingPath)

let targetWidth = 1200
let targetHeight = 630
let supersample = 2
let pixelWidth = targetWidth * supersample
let pixelHeight = targetHeight * supersample

guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
    exitWithError("Failed to create sRGB color space")
}

let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
guard let ctx = CGContext(
    data: nil,
    width: pixelWidth,
    height: pixelHeight,
    bitsPerComponent: 8,
    bytesPerRow: pixelWidth * 4,
    space: srgb,
    bitmapInfo: bitmapInfo.rawValue
) else {
    exitWithError("Failed to create supersampled CGContext")
}

// Top-left logical coordinate system (1200 x 630)
ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
ctx.scaleBy(x: CGFloat(supersample), y: -CGFloat(supersample))
ctx.interpolationQuality = .high

let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsCtx

// 1. White background
color(0xFFFFFF).setFill()
NSBezierPath.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

let leftX: CGFloat = 48
let inkPrimary = color(0x111111)
let inkSecondary = color(0x525252)
let inkMuted = color(0x737373)

// 2. Brand mark + wordmark
let logoHeight: CGFloat = 28
let logoWidth = logoHeight * (580.0 / 600.0)
let logoY: CGFloat = 92
drawPisaMark(in: ctx, origin: CGPoint(x: leftX, y: logoY), height: logoHeight, fill: inkPrimary)

let wordmarkFont = NSFont.systemFont(ofSize: 28, weight: .bold)
let wordmarkAttrs: [NSAttributedString.Key: Any] = [
    .font: wordmarkFont,
    .foregroundColor: inkPrimary,
    .kern: -0.56,
]
let wordmark = NSAttributedString(string: "Pisa", attributes: wordmarkAttrs)
let wordmarkSize = wordmark.size()
let logoCenterY = logoY + logoHeight / 2.0
let wordmarkY = logoCenterY - wordmarkSize.height / 2.0 - 1.0
wordmark.draw(at: CGPoint(x: leftX + logoWidth + 11.0, y: wordmarkY))

// 3. Headline
let headlineStyle = NSMutableParagraphStyle()
headlineStyle.minimumLineHeight = 56
headlineStyle.maximumLineHeight = 56

let headlineFont = NSFont.systemFont(ofSize: 48, weight: .bold)
let headlineAttrs: [NSAttributedString.Key: Any] = [
    .font: headlineFont,
    .foregroundColor: inkPrimary,
    .kern: -48.0 * 0.03,
    .paragraphStyle: headlineStyle,
]
let headlineText = "Запись встреч\nна\u{00A0}Mac для\u{00A0}вас\nи\u{00A0}вашего ИИ"
let headlineAttr = NSAttributedString(string: headlineText, attributes: headlineAttrs)
headlineAttr.draw(
    with: CGRect(x: leftX, y: 180, width: 470, height: 180),
    options: [.usesLineFragmentOrigin, .usesFontLeading]
)

// 4. Subtitle
let subStyle = NSMutableParagraphStyle()
subStyle.minimumLineHeight = 28
subStyle.maximumLineHeight = 28

let subFont = NSFont.systemFont(ofSize: 19, weight: .regular)
let subAttrs: [NSAttributedString.Key: Any] = [
    .font: subFont,
    .foregroundColor: inkSecondary,
    .paragraphStyle: subStyle,
]
let subText = "Сделано нами для таких\u{00A0}же, как\u{00A0}мы. Пишет без\u{00A0}бота, не\u{00A0}ломает сленг, хранит слепки голосов на\u{00A0}Mac и\u{00A0}отдаёт встречи ИИ\u{2011}агентам по\u{00A0}MCP."
let subAttr = NSAttributedString(string: subText, attributes: subAttrs)
subAttr.draw(
    with: CGRect(x: leftX, y: 368, width: 465, height: 120),
    options: [.usesLineFragmentOrigin, .usesFontLeading]
)

// 5. Footer
let footerY: CGFloat = 490
let domainFont = NSFont.systemFont(ofSize: 18, weight: .semibold)
let metaFont = NSFont.systemFont(ofSize: 16, weight: .regular)
let domainAttr = NSAttributedString(
    string: "getpisa.app",
    attributes: [.font: domainFont, .foregroundColor: inkPrimary]
)
let metaStyle = NSMutableParagraphStyle()
metaStyle.minimumLineHeight = 22
metaStyle.maximumLineHeight = 22
let metaAttr = NSAttributedString(
    string: "Распознаёт локальными моделями на\u{00A0}вашем Mac и\u{00A0}не\u{00A0}покидает контур компании\u{00A0}— понравится вашей\u{00A0}ИБ",
    attributes: [.font: metaFont, .foregroundColor: inkMuted, .paragraphStyle: metaStyle]
)
domainAttr.draw(at: CGPoint(x: leftX, y: footerY))
metaAttr.draw(
    with: CGRect(x: leftX, y: footerY + 27, width: 460, height: 60),
    options: [.usesLineFragmentOrigin, .usesFontLeading]
)

// 6. Screenshot card on the right
let cardRect = CGRect(x: 550, y: 131, width: 604, height: 367)
let cardRadius: CGFloat = 12.0
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

// Soft drop shadow (note: CGContext shadow offset y is in default device space, negative goes down)
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -10.0 * CGFloat(supersample)),
    blur: 28.0 * CGFloat(supersample),
    color: color(0x000000, alpha: 0.14).cgColor
)
ctx.setFillColor(color(0xFFFFFF).cgColor)
ctx.addPath(cardPath)
ctx.fillPath()
ctx.restoreGState()

// Clipped meeting screenshot (flip back locally because CGContext.draw draws images right-side up in unflipped user space)
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()
ctx.translateBy(x: cardRect.minX, y: cardRect.maxY)
ctx.scaleBy(x: 1, y: -1)
ctx.draw(meetingImage, in: CGRect(x: 0, y: 0, width: cardRect.width, height: cardRect.height))
ctx.restoreGState()

// Thin 1px border
ctx.saveGState()
ctx.setStrokeColor(color(0x000000, alpha: 0.08).cgColor)
ctx.setLineWidth(1.0)
let borderRect = cardRect.insetBy(dx: 0.5, dy: 0.5)
let borderPath = CGPath(
    roundedRect: borderRect,
    cornerWidth: cardRadius - 0.5,
    cornerHeight: cardRadius - 0.5,
    transform: nil
)
ctx.addPath(borderPath)
ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

guard let hiResImage = ctx.makeImage() else {
    exitWithError("Failed to create supersampled image")
}
let finalImage = downscale(hiResImage, to: targetWidth, height: targetHeight, colorSpace: srgb)
savePNG(finalImage, to: outputPath)
print("Rendered \(outputPath) (\(finalImage.width)x\(finalImage.height))")
