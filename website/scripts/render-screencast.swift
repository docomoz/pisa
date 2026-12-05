import Foundation
import CoreGraphics
import ImageIO
import AVFoundation
import VideoToolbox

// MARK: - Layout & Configuration

struct RectJSON: Decodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var center: CGPoint {
        CGPoint(x: x + width / 2.0, y: y + height / 2.0)
    }

    func offset(dx: Double, dy: Double) -> RectJSON {
        RectJSON(x: x + dx, y: y + dy, width: width, height: height)
    }
}

struct LayoutConfig: Decodable {
    let windowWidth: Double
    let windowHeight: Double
    let dialogWidth: Double
    let dialogHeight: Double
    let main: [String: RectJSON]
    let voices: [String: RectJSON]
    let terms: [String: RectJSON]
}

// MARK: - Math & Easing

@inline(__always)
func clamp(_ v: Double, min lo: Double, max hi: Double) -> Double {
    Swift.max(lo, Swift.min(hi, v))
}

@inline(__always)
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}

@inline(__always)
func lerpPoint(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    CGPoint(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t))
}

@inline(__always)
func smootherstep(_ x: Double) -> Double {
    let t = clamp(x, min: 0.0, max: 1.0)
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
}

@inline(__always)
func easeOutCubic(_ x: Double) -> Double {
    let t = clamp(x, min: 0.0, max: 1.0)
    let inv = 1.0 - t
    return 1.0 - inv * inv * inv
}

@inline(__always)
func springScale(_ x: Double) -> Double {
    let t = clamp(x, min: 0.0, max: 1.0)
    if t >= 1.0 { return 1.0 }
    // Subtle 0.96 -> 1.0 spring curve with gentle settle
    let settle = 1.0 - exp(-7.5 * t) * cos(1.35 * Double.pi * t)
    return 0.96 + 0.04 * clamp(settle, min: 0.0, max: 1.15)
}

// MARK: - Scene Types

struct CameraState {
    var zoom: Double
    var focusX: Double
    var focusY: Double

    static func interpolate(_ a: CameraState, _ b: CameraState, progress: Double) -> CameraState {
        let e = smootherstep(progress)
        return CameraState(
            zoom: lerp(a.zoom, b.zoom, e),
            focusX: lerp(a.focusX, b.focusX, e),
            focusY: lerp(a.focusY, b.focusY, e)
        )
    }
}

struct SheetOverlay {
    var imageName: String
    var alpha: Double
    var scale: Double
}

struct ClickEvent {
    var time: Double
    var position: CGPoint
}

struct FrameScene {
    var baseImage: String
    var crossfadeImage: String?
    var crossfadeAlpha: Double
    var sheet: SheetOverlay?
    var camera: CameraState
    var cursorPosition: CGPoint
    var cursorAlpha: Double
    var cursorScale: Double
    var activeClicks: [(position: CGPoint, progress: Double)]
}

// MARK: - Choreography

final class Choreography {
    let layout: LayoutConfig
    let sheetX: Double
    let sheetY: Double

    let playBtn: CGPoint
    let sidebarSearch: CGPoint
    let firstSearchCard: CGPoint
    let transcriptNextMatch: CGPoint
    let voiceLabelButton: CGPoint
    let termLabelButton: CGPoint

    let voicesNameField: CGPoint
    let voicesApplyButton: CGPoint
    let termsReplacementField: CGPoint
    let termsReplaceAllButton: CGPoint

    let clickEvents: [ClickEvent]

    init(layout: LayoutConfig) throws {
        self.layout = layout
        self.sheetX = (layout.windowWidth - layout.dialogWidth) / 2.0
        self.sheetY = (layout.windowHeight - layout.dialogHeight) / 2.0

        func req(_ dict: [String: RectJSON], _ key: String, dx: Double = 0, dy: Double = 0) throws -> CGPoint {
            guard let rect = dict[key] else {
                throw NSError(domain: "render-screencast", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Missing key '\(key)' in layout.json"
                ])
            }
            return rect.offset(dx: dx, dy: dy).center
        }

        self.playBtn = try req(layout.main, "playButton")
        self.sidebarSearch = try req(layout.main, "sidebarSearch")
        self.firstSearchCard = try req(layout.main, "firstSearchCard")
        self.transcriptNextMatch = try req(layout.main, "transcriptNextMatch")
        self.voiceLabelButton = try req(layout.main, "voiceLabelButton")
        self.termLabelButton = try req(layout.main, "termLabelButton")

        self.voicesNameField = try req(layout.voices, "nameField", dx: sheetX, dy: sheetY)
        self.voicesApplyButton = try req(layout.voices, "applyButton", dx: sheetX, dy: sheetY)
        self.termsReplacementField = try req(layout.terms, "replacementField", dx: sheetX, dy: sheetY)
        self.termsReplaceAllButton = try req(layout.terms, "replaceAllButton", dx: sheetX, dy: sheetY)

        self.clickEvents = [
            ClickEvent(time: 0.8, position: playBtn),
            ClickEvent(time: 6.5, position: sidebarSearch),
            ClickEvent(time: 9.7, position: firstSearchCard),
            ClickEvent(time: 11.6, position: transcriptNextMatch),
            ClickEvent(time: 14.0, position: voiceLabelButton),
            ClickEvent(time: 15.2, position: voicesNameField),
            ClickEvent(time: 17.3, position: voicesApplyButton),
            ClickEvent(time: 20.8, position: termLabelButton),
            ClickEvent(time: 22.0, position: termsReplacementField),
            ClickEvent(time: 24.5, position: termsReplaceAllButton),
        ]
    }

    func camera(at t: Double) -> CameraState {
        let full = CameraState(zoom: 1.0, focusX: 740, focusY: 450)
        let cPlayer = CameraState(zoom: 1.22, focusX: 874, focusY: 395)
        let cSearch = CameraState(zoom: 1.23, focusX: 602, focusY: 420)
        let cSearchOpen = CameraState(zoom: 1.23, focusX: 602, focusY: 425)
        let cVoices = CameraState(zoom: 1.34, focusX: 760, focusY: 370)
        let cTermsTop = CameraState(zoom: 1.34, focusX: 740, focusY: 390)
        let cTermsApplied = CameraState(zoom: 1.34, focusX: 740, focusY: 455)

        switch t {
        case ..<0.9:
            return full
        case 0.9..<2.2:
            return .interpolate(full, cPlayer, progress: (t - 0.9) / 1.3)
        case 2.2..<5.4:
            return cPlayer
        case 5.4..<6.5:
            return .interpolate(cPlayer, cSearch, progress: (t - 5.4) / 1.1)
        case 6.5..<9.7:
            return cSearch
        case 9.7..<10.6:
            return .interpolate(cSearch, cSearchOpen, progress: (t - 9.7) / 0.9)
        case 10.6..<13.2:
            return cSearchOpen
        case 13.2..<14.0:
            return .interpolate(cSearchOpen, full, progress: (t - 13.2) / 0.8)
        case 14.0..<14.3:
            return full
        case 14.3..<15.2:
            return .interpolate(full, cVoices, progress: (t - 14.3) / 0.9)
        case 15.2..<19.8:
            return cVoices
        case 19.8..<20.4:
            return .interpolate(cVoices, full, progress: (t - 19.8) / 0.6)
        case 20.4..<21.1:
            return full
        case 21.1..<22.0:
            return .interpolate(full, cTermsTop, progress: (t - 21.1) / 0.9)
        case 22.0..<24.5:
            return cTermsTop
        case 24.5..<25.2:
            return .interpolate(cTermsTop, cTermsApplied, progress: (t - 24.5) / 0.7)
        case 25.2..<26.8:
            return cTermsApplied
        case 26.8..<27.6:
            return .interpolate(cTermsApplied, full, progress: (t - 26.8) / 0.8)
        default:
            return full
        }
    }

    func background(at t: Double) -> (base: String, crossfade: String?, alpha: Double) {
        if t < 0.8 { return ("main_idle.png", nil, 0) }
        if t < 1.9 { return ("main_play_01.png", nil, 0) }
        if t < 3.0 { return ("main_play_02.png", nil, 0) }
        if t < 4.3 { return ("main_play_03.png", nil, 0) }
        if t < 6.8 { return ("main_play_04.png", nil, 0) }
        if t < 7.1 { return ("search_step_1.png", nil, 0) }
        if t < 7.4 { return ("search_step_2.png", nil, 0) }
        if t < 7.7 { return ("search_step_3.png", nil, 0) }
        if t < 8.0 { return ("search_step_4.png", nil, 0) }
        if t < 8.3 { return ("search_step_5.png", nil, 0) }
        if t < 8.6 { return ("search_step_6.png", nil, 0) }
        if t < 9.7 { return ("search_step_7.png", nil, 0) }
        if t < 11.6 { return ("search_open_1.png", nil, 0) }
        if t < 13.2 { return ("search_open_2.png", nil, 0) }
        if t < 13.4 {
            return ("search_open_2.png", "main_idle.png", smootherstep((t - 13.2) / 0.2))
        }
        return ("main_idle.png", nil, 0)
    }

    func sheet(at t: Double) -> SheetOverlay? {
        // Chapter 3: Voices (14.0 .. 20.08)
        if t >= 14.0 && t < 20.08 {
            let alpha: Double
            let scale: Double
            if t < 14.28 {
                let p = (t - 14.0) / 0.28
                alpha = clamp(smootherstep(p * 1.15), min: 0, max: 1)
                scale = springScale(p)
            } else if t >= 19.8 {
                let p = 1.0 - smootherstep((t - 19.8) / 0.28)
                alpha = p
                scale = 0.96 + 0.04 * p
            } else {
                alpha = 1.0
                scale = 1.0
            }

            let imageName: String
            if t < 15.35 { imageName = "voices_step_0.png" }
            else if t < 15.63 { imageName = "voices_step_1.png" }
            else if t < 15.91 { imageName = "voices_step_2.png" }
            else if t < 16.19 { imageName = "voices_step_3.png" }
            else if t < 17.3 { imageName = "voices_step_4.png" }
            else { imageName = "voices_applied.png" }

            return SheetOverlay(imageName: imageName, alpha: alpha, scale: scale)
        }

        // Chapter 4: Terms (20.8 .. 27.08)
        if t >= 20.8 && t < 27.08 {
            let alpha: Double
            let scale: Double
            if t < 21.08 {
                let p = (t - 20.8) / 0.28
                alpha = clamp(smootherstep(p * 1.15), min: 0, max: 1)
                scale = springScale(p)
            } else if t >= 26.8 {
                let p = 1.0 - smootherstep((t - 26.8) / 0.28)
                alpha = p
                scale = 0.96 + 0.04 * p
            } else {
                alpha = 1.0
                scale = 1.0
            }

            let imageName: String
            if t < 22.15 { imageName = "terms_step_0.png" }
            else if t < 22.37 { imageName = "terms_step_1.png" }
            else if t < 22.59 { imageName = "terms_step_2.png" }
            else if t < 22.81 { imageName = "terms_step_3.png" }
            else if t < 23.03 { imageName = "terms_step_4.png" }
            else if t < 23.25 { imageName = "terms_step_5.png" }
            else if t < 23.47 { imageName = "terms_step_6.png" }
            else if t < 24.5 { imageName = "terms_step_7.png" }
            else { imageName = "terms_applied.png" }

            return SheetOverlay(imageName: imageName, alpha: alpha, scale: scale)
        }

        return nil
    }

    func cursor(at t: Double) -> (position: CGPoint, alpha: Double, scale: Double) {
        let entryPos = CGPoint(x: 470, y: 340)
        let parkPos = CGPoint(x: 720, y: 243)
        let exitPos = CGPoint(x: 740, y: 450)

        let alpha: Double
        if t < 0.25 {
            alpha = 0.0
        } else if t < 0.45 {
            alpha = smootherstep((t - 0.25) / 0.20)
        } else if t < 27.3 {
            alpha = 1.0
        } else if t < 27.8 {
            alpha = 1.0 - smootherstep((t - 27.3) / 0.50)
        } else {
            alpha = 0.0
        }

        let pos: CGPoint
        switch t {
        case ..<0.25:
            pos = entryPos
        case 0.25..<0.8:
            pos = lerpPoint(entryPos, playBtn, smootherstep((t - 0.25) / 0.55))
        case 0.8..<0.9:
            pos = playBtn
        case 0.9..<2.0:
            pos = lerpPoint(playBtn, parkPos, smootherstep((t - 0.9) / 1.1))
        case 2.0..<5.4:
            pos = parkPos
        case 5.4..<6.5:
            pos = lerpPoint(parkPos, sidebarSearch, smootherstep((t - 5.4) / 1.1))
        case 6.5..<8.9:
            pos = sidebarSearch
        case 8.9..<9.7:
            pos = lerpPoint(sidebarSearch, firstSearchCard, smootherstep((t - 8.9) / 0.8))
        case 9.7..<10.8:
            pos = firstSearchCard
        case 10.8..<11.6:
            pos = lerpPoint(firstSearchCard, transcriptNextMatch, smootherstep((t - 10.8) / 0.8))
        case 11.6..<13.2:
            pos = transcriptNextMatch
        case 13.2..<14.0:
            pos = lerpPoint(transcriptNextMatch, voiceLabelButton, smootherstep((t - 13.2) / 0.8))
        case 14.0..<14.3:
            pos = voiceLabelButton
        case 14.3..<15.2:
            pos = lerpPoint(voiceLabelButton, voicesNameField, smootherstep((t - 14.3) / 0.9))
        case 15.2..<16.5:
            pos = voicesNameField
        case 16.5..<17.3:
            pos = lerpPoint(voicesNameField, voicesApplyButton, smootherstep((t - 16.5) / 0.8))
        case 17.3..<19.8:
            pos = voicesApplyButton
        case 19.8..<20.8:
            pos = lerpPoint(voicesApplyButton, termLabelButton, smootherstep((t - 19.8) / 1.0))
        case 20.8..<21.1:
            pos = termLabelButton
        case 21.1..<22.0:
            pos = lerpPoint(termLabelButton, termsReplacementField, smootherstep((t - 21.1) / 0.9))
        case 22.0..<23.7:
            pos = termsReplacementField
        case 23.7..<24.5:
            pos = lerpPoint(termsReplacementField, termsReplaceAllButton, smootherstep((t - 23.7) / 0.8))
        case 24.5..<26.8:
            pos = termsReplaceAllButton
        case 26.8..<27.8:
            pos = lerpPoint(termsReplaceAllButton, exitPos, smootherstep((t - 26.8) / 1.0))
        default:
            pos = exitPos
        }

        // Tactile click compression (1.0 -> 0.86 -> 1.0 over 0.14s)
        var clickScale = 1.0
        for ev in clickEvents {
            let dt = t - ev.time
            if dt >= -0.04 && dt <= 0.10 {
                let u = (dt + 0.04) / 0.14
                clickScale = 1.0 - 0.14 * sin(u * Double.pi)
                break
            }
        }

        return (pos, alpha, clickScale)
    }

    func scene(at t: Double) -> FrameScene {
        let bg = background(at: t)
        let cam = camera(at: t)
        let sh = sheet(at: t)
        let cur = cursor(at: t)

        var rings: [(CGPoint, Double)] = []
        for ev in clickEvents {
            let dt = t - ev.time
            if dt >= 0.0 && dt <= 0.32 {
                rings.append((ev.position, dt / 0.32))
            }
        }

        return FrameScene(
            baseImage: bg.base,
            crossfadeImage: bg.crossfade,
            crossfadeAlpha: bg.alpha,
            sheet: sh,
            camera: cam,
            cursorPosition: cur.position,
            cursorAlpha: cur.alpha,
            cursorScale: cur.scale,
            activeClicks: rings
        )
    }
}

// MARK: - Renderer

final class FrameRenderer {
    let outW: Double = 1920.0
    let outH: Double = 1168.0
    let layout: LayoutConfig
    let images: [String: CGImage]
    let colorSpace: CGColorSpace

    init(layout: LayoutConfig, images: [String: CGImage], colorSpace: CGColorSpace) {
        self.layout = layout
        self.images = images
        self.colorSpace = colorSpace
    }

    private func image(_ name: String) throws -> CGImage {
        guard let img = images[name] else {
            throw NSError(domain: "render-screencast", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Missing image '\(name)' in frames directory"
            ])
        }
        return img
    }

    func render(_ scene: FrameScene, into ctx: CGContext) throws {
        let winW = layout.windowWidth
        let winH = layout.windowHeight

        // Clamp visible rect strictly within [0..winW, 0..winH]
        let zoom = max(1.0, scene.camera.zoom)
        let visW = winW / zoom
        let visH = winH / zoom
        let focusX = clamp(scene.camera.focusX, min: visW / 2.0, max: winW - visW / 2.0)
        let focusY = clamp(scene.camera.focusY, min: visH / 2.0, max: winH - visH / 2.0)

        let visMinX = focusX - visW / 2.0
        let visMinY = focusY - visH / 2.0

        let scaleX = outW / visW
        let scaleY = outH / visH

        func toCGRect(_ r: CGRect) -> CGRect {
            let cgX = (r.minX - visMinX) * scaleX
            let cgY = outH - (r.maxY - visMinY) * scaleY
            return CGRect(x: cgX, y: cgY, width: r.width * scaleX, height: r.height * scaleY)
        }

        func toCGPoint(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: (p.x - visMinX) * scaleX,
                y: outH - (p.y - visMinY) * scaleY
            )
        }

        // Clear background
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        let fullWindowCGRect = toCGRect(CGRect(x: 0, y: 0, width: winW, height: winH))

        // 1. Base window image
        let baseImg = try image(scene.baseImage)
        ctx.draw(baseImg, in: fullWindowCGRect)

        // Optional crossfade
        if let cfName = scene.crossfadeImage, scene.crossfadeAlpha > 0.001 {
            let cfImg = try image(cfName)
            ctx.saveGState()
            ctx.setAlpha(scene.crossfadeAlpha)
            ctx.draw(cfImg, in: fullWindowCGRect)
            ctx.restoreGState()
        }

        // 2. Modal sheet (with dim backdrop + macOS shadow + rounded mask)
        if let sh = scene.sheet, sh.alpha > 0.001 {
            // Backdrop dim
            ctx.saveGState()
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.22 * sh.alpha])!)
            ctx.fill(fullWindowCGRect)
            ctx.restoreGState()

            let sw = layout.dialogWidth * sh.scale
            let shH = layout.dialogHeight * sh.scale
            let sx = (winW - sw) / 2.0
            let sy = (winH - shH) / 2.0
            let sheetCGRect = toCGRect(CGRect(x: sx, y: sy, width: sw, height: shH))
            let cornerRadius = 16.0 * scaleX * sh.scale
            let sheetPath = CGPath(roundedRect: sheetCGRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

            ctx.saveGState()
            ctx.setAlpha(sh.alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            // Shadow pass (dy = 14pt downward -> negative Y in CGContext bottom-up coordinates)
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -14.0 * scaleY),
                blur: 36.0 * scaleY,
                color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.24])!
            )
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
            ctx.addPath(sheetPath)
            ctx.fillPath()
            ctx.restoreGState()

            // Clipped sheet image pass (without shadow)
            ctx.saveGState()
            ctx.addPath(sheetPath)
            ctx.clip()
            let sheetImg = try image(sh.imageName)
            ctx.draw(sheetImg, in: sheetCGRect)
            ctx.restoreGState()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        // 3. Click rings
        for ring in scene.activeClicks {
            let p = easeOutCubic(ring.progress)
            let radiusPt = lerp(6.0, 24.0, p)
            let ringAlpha = (1.0 - p) * 0.78
            let center = toCGPoint(ring.position)
            let rx = radiusPt * scaleX
            let ry = radiusPt * scaleY
            let ovalRect = CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2.0, height: ry * 2.0)

            ctx.saveGState()
            // Subtle green fill
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.16, 0.56, 0.24, ringAlpha * 0.18])!)
            ctx.fillEllipse(in: ovalRect)
            // Crisp green/dark ring stroke
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.14, 0.50, 0.22, ringAlpha])!)
            ctx.setLineWidth(2.4 * scaleX)
            ctx.strokeEllipse(in: ovalRect)
            ctx.restoreGState()
        }

        // 4. Vector macOS cursor
        if scene.cursorAlpha > 0.001 {
            let tip = toCGPoint(scene.cursorPosition)
            ctx.saveGState()
            ctx.setAlpha(scene.cursorAlpha)
            ctx.translateBy(x: tip.x, y: tip.y)
            // Flip Y locally so +y goes down in top-left pointer coordinates
            ctx.scaleBy(x: scaleX * scene.cursorScale, y: -scaleY * scene.cursorScale)

            // Classic macOS arrow (~26pt tall, tip at (0,0))
            let arrow = CGMutablePath()
            arrow.move(to: CGPoint(x: 0.0, y: 0.0))
            arrow.addLine(to: CGPoint(x: 0.0, y: 21.8))
            arrow.addLine(to: CGPoint(x: 5.5, y: 16.8))
            arrow.addLine(to: CGPoint(x: 9.6, y: 25.4))
            arrow.addLine(to: CGPoint(x: 12.7, y: 24.0))
            arrow.addLine(to: CGPoint(x: 8.6, y: 15.4))
            arrow.addLine(to: CGPoint(x: 15.6, y: 15.4))
            arrow.closeSubpath()

            // Soft cursor shadow (positive Y in flipped local space = downward)
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 1.5 * scaleX, height: -2.6 * scaleY),
                blur: 4.5 * scaleY,
                color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.36])!
            )
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
            ctx.setLineWidth(2.6)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(arrow)
            ctx.strokePath()
            ctx.restoreGState()

            // Crisp white outline + solid dark arrow fill
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
            ctx.setLineWidth(2.6)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(arrow)
            ctx.strokePath()

            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.06, 0.07, 0.08, 1])!)
            ctx.addPath(arrow)
            ctx.fillPath()

            ctx.restoreGState()
        }
    }
}

// MARK: - Helpers

func loadImages(from dirURL: URL) throws -> [String: CGImage] {
    let fm = FileManager.default
    let items = try fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)
    var dict: [String: CGImage] = [:]
    for url in items where url.pathExtension.lowercased() == "png" {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw NSError(domain: "render-screencast", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Failed to decode PNG: \(url.path)"
            ])
        }
        dict[url.lastPathComponent] = img
    }
    return dict
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "render-screencast", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create PNG destination: \(url.path)"
        ])
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "render-screencast", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Failed to finalize PNG: \(url.path)"
        ])
    }
}

// MARK: - Main

func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    var positional: [String] = []
    var checkDirPath: String? = nil

    var i = 0
    while i < args.count {
        if args[i] == "--check-dir" {
            guard i + 1 < args.count else {
                fputs("Error: --check-dir requires a directory argument\n", stderr)
                exit(1)
            }
            checkDirPath = args[i + 1]
            i += 2
        } else if args[i] == "-h" || args[i] == "--help" {
            print("Usage: render-screencast <frames_dir> <output_mp4> [--check-dir <dir>]")
            exit(0)
        } else {
            positional.append(args[i])
            i += 1
        }
    }

    guard positional.count == 2 else {
        fputs("Usage: render-screencast <frames_dir> <output_mp4> [--check-dir <dir>]\n", stderr)
        exit(1)
    }

    let framesDirURL = URL(fileURLWithPath: positional[0], isDirectory: true)
    let outputURL = URL(fileURLWithPath: positional[1], isDirectory: false)
    let checkDirURL = checkDirPath.map { URL(fileURLWithPath: $0, isDirectory: true) }

    let startTime = Date()

    // Load layout.json
    let layoutURL = framesDirURL.appendingPathComponent("layout.json")
    let layoutData = try Data(contentsOf: layoutURL)
    let layout = try JSONDecoder().decode(LayoutConfig.self, from: layoutData)

    // Load all PNGs once
    let images = try loadImages(from: framesDirURL)
    print("Loaded \(images.count) PNG frames from \(framesDirURL.path)")

    let choreography = try Choreography(layout: layout)
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        fatalError("Unable to create sRGB color space")
    }
    let renderer = FrameRenderer(layout: layout, images: images, colorSpace: srgb)

    let fm = FileManager.default
    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fm.fileExists(atPath: outputURL.path) {
        try fm.removeItem(at: outputURL)
    }

    if let checkDirURL = checkDirURL {
        try fm.createDirectory(at: checkDirURL, withIntermediateDirectories: true)
    }

    // Configure AVAssetWriter
    let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = true

    let width = 1920
    let height = 1168
    let fps: Int32 = 30
    let totalFrames = 840 // 28.0s * 30fps

    let videoSettings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 950_000,
            AVVideoMaxKeyFrameIntervalKey: 60,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: true
        ]
    ]

    let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    writerInput.expectsMediaDataInRealTime = false

    let bufferAttrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]

    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: writerInput,
        sourcePixelBufferAttributes: bufferAttrs
    )

    guard writer.canAdd(writerInput) else {
        throw NSError(domain: "render-screencast", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "AVAssetWriter cannot add video input"
        ])
    }
    writer.add(writerInput)

    guard writer.startWriting() else {
        throw writer.error ?? NSError(domain: "render-screencast", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "AVAssetWriter failed to start writing"
        ])
    }
    writer.startSession(atSourceTime: .zero)

    guard let pool = adaptor.pixelBufferPool else {
        throw NSError(domain: "render-screencast", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "Missing CVPixelBufferPool"
        ])
    }

    let checkTimes: [(index: Int, frame: Int, name: String)] = [
        (1, Int((3.2 * 30.0).rounded()), "check_01.png"),
        (2, Int((9.2 * 30.0).rounded()), "check_02.png"),
        (3, Int((12.0 * 30.0).rounded()), "check_03.png"),
        (4, Int((16.4 * 30.0).rounded()), "check_04.png"),
        (5, Int((18.2 * 30.0).rounded()), "check_05.png"),
        (6, Int((23.8 * 30.0).rounded()), "check_06.png"),
        (7, Int((25.6 * 30.0).rounded()), "check_07.png"),
        (8, Int((27.9 * 30.0).rounded()), "check_08.png"),
    ]
    let checkByFrame = Dictionary(uniqueKeysWithValues: checkTimes.map { ($0.frame, $0.name) })

    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    for frameIdx in 0..<totalFrames {
        while !writerInput.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }

        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
        guard status == kCVReturnSuccess, let pb = pixelBufferOut else {
            throw NSError(domain: "render-screencast", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "CVPixelBufferPoolCreatePixelBuffer failed: \(status)"
            ])
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pb),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: srgb,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "render-screencast", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create CGContext"
            ])
        }
        ctx.interpolationQuality = .high

        let t = Double(frameIdx) / Double(fps)
        let scene = choreography.scene(at: t)
        try renderer.render(scene, into: ctx)

        if let checkDirURL = checkDirURL, let checkName = checkByFrame[frameIdx] {
            if let img = ctx.makeImage() {
                try savePNG(img, to: checkDirURL.appendingPathComponent(checkName))
            }
        }

        let pts = CMTime(value: Int64(frameIdx), timescale: fps)
        guard adaptor.append(pb, withPresentationTime: pts) else {
            throw writer.error ?? NSError(domain: "render-screencast", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "Failed to append pixel buffer at frame \(frameIdx)"
            ])
        }
    }

    writerInput.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(totalFrames), timescale: fps))

    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting {
        sem.signal()
    }
    sem.wait()

    if writer.status != .completed {
        throw writer.error ?? NSError(domain: "render-screencast", code: 13, userInfo: [
            NSLocalizedDescriptionKey: "AVAssetWriter finished with status \(writer.status.rawValue)"
        ])
    }

    let elapsed = Date().timeIntervalSince(startTime)
    let fileSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
    print(String(format: "Rendered %d frames (%.1fs) -> %@ (%lld bytes, %.2f MB) in %.2fs",
                 totalFrames, Double(totalFrames) / Double(fps),
                 outputURL.path, fileSize, Double(fileSize) / (1024.0 * 1024.0), elapsed))
}

do {
    try main()
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
