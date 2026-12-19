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

func drawWordmark(in ctx: CGContext, leftX: CGFloat, logoY: CGFloat, inkPrimary: NSColor) {
    let logoHeight: CGFloat = 28
    let logoWidth = logoHeight * (580.0 / 600.0)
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
}

func drawScreenshotCard(
    in ctx: CGContext,
    image: CGImage,
    cardRect: CGRect,
    supersample: Int,
    borderAlpha: CGFloat
) {
    let cardRadius: CGFloat = 12.0
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    // Soft drop shadow (CGContext shadow offset y is in default device space; negative goes down)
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

    // Clipped screenshot (flip locally so CGContext.draw renders right-side up in flipped user space)
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    ctx.translateBy(x: cardRect.minX, y: cardRect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: cardRect.width, height: cardRect.height))
    ctx.restoreGState()

    // Thin 1px border
    ctx.saveGState()
    ctx.setStrokeColor(color(0x000000, alpha: borderAlpha).cgColor)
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

func withCardCanvas(render: (CGContext, CGFloat, CGFloat, Int) -> Void) -> CGImage {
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

    ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
    ctx.scaleBy(x: CGFloat(supersample), y: -CGFloat(supersample))
    ctx.interpolationQuality = .high

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    color(0xFFFFFF).setFill()
    NSBezierPath.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

    render(ctx, CGFloat(targetWidth), CGFloat(targetHeight), supersample)

    NSGraphicsContext.restoreGraphicsState()

    guard let hiResImage = ctx.makeImage() else {
        exitWithError("Failed to create supersampled image")
    }
    return downscale(hiResImage, to: targetWidth, height: targetHeight, colorSpace: srgb)
}

func renderHomeCard(meetingPath: String, outputPath: String) {
    let meetingImage = loadCGImage(at: meetingPath)
    let finalImage = withCardCanvas { ctx, _, _, supersample in
        let leftX: CGFloat = 48
        let inkPrimary = color(0x111111)
        let inkSecondary = color(0x525252)
        let inkMuted = color(0x737373)

        drawWordmark(in: ctx, leftX: leftX, logoY: 92, inkPrimary: inkPrimary)

        let headlineStyle = NSMutableParagraphStyle()
        headlineStyle.minimumLineHeight = 56
        headlineStyle.maximumLineHeight = 56
        let headlineAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 48, weight: .bold),
            .foregroundColor: inkPrimary,
            .kern: -48.0 * 0.03,
            .paragraphStyle: headlineStyle,
        ]
        let headlineText = "Запись встреч\nна\u{00A0}Mac для\u{00A0}вас\nи\u{00A0}вашего ИИ"
        NSAttributedString(string: headlineText, attributes: headlineAttrs).draw(
            with: CGRect(x: leftX, y: 180, width: 470, height: 180),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let subStyle = NSMutableParagraphStyle()
        subStyle.minimumLineHeight = 28
        subStyle.maximumLineHeight = 28
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 19, weight: .regular),
            .foregroundColor: inkSecondary,
            .paragraphStyle: subStyle,
        ]
        let subText = "Сделано нами для таких\u{00A0}же, как\u{00A0}мы. Пишет без\u{00A0}бота, не\u{00A0}ломает сленг, хранит слепки голосов на\u{00A0}Mac и\u{00A0}отдаёт встречи ИИ\u{2011}агентам по\u{00A0}MCP."
        NSAttributedString(string: subText, attributes: subAttrs).draw(
            with: CGRect(x: leftX, y: 368, width: 465, height: 120),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let footerY: CGFloat = 490
        NSAttributedString(
            string: "getpisa.app/ru",
            attributes: [.font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: inkPrimary]
        ).draw(at: CGPoint(x: leftX, y: footerY))

        let metaStyle = NSMutableParagraphStyle()
        metaStyle.minimumLineHeight = 22
        metaStyle.maximumLineHeight = 22
        NSAttributedString(
            string: "Распознаёт локальными моделями на\u{00A0}вашем Mac и\u{00A0}не\u{00A0}покидает контур компании\u{00A0}— понравится вашей\u{00A0}ИБ",
            attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .regular), .foregroundColor: inkMuted, .paragraphStyle: metaStyle]
        ).draw(
            with: CGRect(x: leftX, y: footerY + 27, width: 460, height: 60),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        drawScreenshotCard(
            in: ctx,
            image: meetingImage,
            cardRect: CGRect(x: 550, y: 131, width: 604, height: 367),
            supersample: supersample,
            borderAlpha: 0.08
        )
    }
    savePNG(finalImage, to: outputPath)
    print("Rendered \(outputPath) (\(finalImage.width)x\(finalImage.height))")
}

struct ManifestCard: Decodable {
    let screenshot: String
    let output: String
    let kicker: String
    let title: String
    let subtitle: String
    let footerUrl: String
    let footerNote: String
}

func resolvePath(_ path: String, relativeTo baseDir: URL) -> String {
    if path.hasPrefix("/") { return path }
    return baseDir.appendingPathComponent(path).path
}

func renderManifestCard(_ card: ManifestCard, relativeTo baseDir: URL) {
    let screenshotPath = resolvePath(card.screenshot, relativeTo: baseDir)
    let outputPath = resolvePath(card.output, relativeTo: baseDir)
    let screenshotImage = loadCGImage(at: screenshotPath)

    let finalImage = withCardCanvas { ctx, _, _, supersample in
        let leftX: CGFloat = 48
        let inkPrimary = color(0x111111)
        let inkSecondary = color(0x525252)
        let inkMuted = color(0x737373)

        drawWordmark(in: ctx, leftX: leftX, logoY: 76, inkPrimary: inkPrimary)

        NSAttributedString(
            string: card.kicker,
            attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: inkMuted]
        ).draw(at: CGPoint(x: leftX, y: 132))

        let titleStyle = NSMutableParagraphStyle()
        titleStyle.minimumLineHeight = 50
        titleStyle.maximumLineHeight = 50
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 42, weight: .bold),
            .foregroundColor: inkPrimary,
            .kern: -1.2,
            .paragraphStyle: titleStyle,
        ]
        let titleWidth: CGFloat = 476
        let titleY: CGFloat = 166
        let titleAttr = NSAttributedString(string: card.title, attributes: titleAttrs)
        let titleBounds = titleAttr.boundingRect(
            with: CGSize(width: titleWidth, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let titleHeight = ceil(titleBounds.height)
        titleAttr.draw(
            with: CGRect(x: leftX, y: titleY, width: titleWidth, height: titleHeight + 4),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let subtitleY = titleY + titleHeight + 20
        let subStyle = NSMutableParagraphStyle()
        subStyle.minimumLineHeight = 27
        subStyle.maximumLineHeight = 27
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 19, weight: .regular),
            .foregroundColor: inkSecondary,
            .paragraphStyle: subStyle,
        ]
        let subWidth: CGFloat = 468
        let subAttr = NSAttributedString(string: card.subtitle, attributes: subAttrs)
        let subBounds = subAttr.boundingRect(
            with: CGSize(width: subWidth, height: 300),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let subHeight = ceil(subBounds.height)
        let footerY: CGFloat = 508
        if subtitleY + subHeight + 20 > footerY {
            exitWithError("Text overflow for \(card.output): subtitleBottom=\(subtitleY + subHeight) exceeds footer limit \(footerY - 20)")
        }
        subAttr.draw(
            with: CGRect(x: leftX, y: subtitleY, width: subWidth, height: subHeight + 4),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        NSAttributedString(
            string: card.footerUrl,
            attributes: [.font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: inkPrimary]
        ).draw(at: CGPoint(x: leftX, y: footerY))

        NSAttributedString(
            string: card.footerNote,
            attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .regular), .foregroundColor: inkMuted]
        ).draw(at: CGPoint(x: leftX, y: footerY + 27))

        // AspectFit screenshot inside right-side slot without stretching
        let slot = CGRect(x: 548, y: 76, width: 604, height: 478)
        let imgW = CGFloat(screenshotImage.width)
        let imgH = CGFloat(screenshotImage.height)
        let scale = min(slot.width / imgW, slot.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: slot.minX + (slot.width - drawW) / 2.0,
            y: slot.minY + (slot.height - drawH) / 2.0,
            width: drawW,
            height: drawH
        )
        drawScreenshotCard(
            in: ctx,
            image: screenshotImage,
            cardRect: drawRect,
            supersample: supersample,
            borderAlpha: 0.09
        )
    }
    savePNG(finalImage, to: outputPath)
    print("Rendered \(outputPath) (\(finalImage.width)x\(finalImage.height))")
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--manifest" {
    let manifestPath = CommandLine.arguments[2]
    let manifestURL = URL(fileURLWithPath: manifestPath)
    let data = try Data(contentsOf: manifestURL)
    let cards = try JSONDecoder().decode([ManifestCard].self, from: data)
    let baseDir = manifestURL.deletingLastPathComponent()
    for card in cards {
        renderManifestCard(card, relativeTo: baseDir)
    }
} else if CommandLine.arguments.count == 3 {
    renderHomeCard(meetingPath: CommandLine.arguments[1], outputPath: CommandLine.arguments[2])
} else {
    exitWithError("Usage: render-og-image.swift <meeting_png> <output_png> | --manifest <manifest.json>")
}
