import SwiftUI
import AppKit

/// A template illustration with local Metal distortion and Canvas details.
struct EmptyStateIllustrationView: View {
    private static let calmSpeedScale: Double = 0.5
    static let maxWidth: CGFloat = 368
    static let aspectRatio: CGFloat = 16.0 / 9.0
    private static let defaultOpacity: Double = 0.85
    private static let artwork = NSCache<NSString, Artwork>()

    private final class Artwork {
        let image: NSImage
        let opticalBounds: CGRect

        init(image: NSImage, opticalBounds: CGRect) {
            self.image = image
            self.opticalBounds = opticalBounds
        }
    }

    let scene: EmptyStateScene

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
#if PISA_TESTS
    @Environment(\.emptySceneTimeForTest) private var testTime
#else
    private var testTime: TimeInterval? { nil }
#endif
    @State private var isAppActive = NSApplication.shared.isActive
    @State private var resumedAt: Date?
    @State private var elapsedBeforePause: TimeInterval = 0

    private var shouldAnimate: Bool {
        !reduceMotion && appearsActive && isAppActive && testTime == nil
    }

    var body: some View {
        let spec = EmptySceneAnimationSpec.spec(for: scene)
        let artwork = Self.loadArtwork(for: scene)
        let ink = artwork?.opticalBounds
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { context in
            let elapsed = (testTime ?? self.elapsed(at: context.date)) * Self.calmSpeedScale
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    if let artwork {
                        Image(nsImage: artwork.image)
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .foregroundStyle(PisaDesign.Colors.mutedInk.opacity(Self.defaultOpacity))
                            .modifier(
                                GentleSwayShaderModifier(
                                    size: size,
                                    time: Float(elapsed),
                                    zones: spec.zones,
                                    enabled: spec.hasActiveZones
                                )
                            )
                    }

                    Canvas { ctx, canvasSize in
                        spec.drawOverlays(
                            in: &ctx,
                            size: canvasSize,
                            time: elapsed,
                            ink: PisaDesign.Colors.mutedInk
                        )
                    }
                }
                .offset(x: size.width * (0.5 - (ink?.midX ?? 0.5)),
                        y: size.height * (0.5 - (ink?.midY ?? 0.5)))
            }
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .frame(maxWidth: Self.maxWidth)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: shouldAnimate, initial: true) { _, animating in
            let now = Date()
            if animating {
                resumedAt = now
            } else {
                elapsedBeforePause = elapsed(at: now)
                resumedAt = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isAppActive = false
        }
    }

    private func elapsed(at date: Date) -> TimeInterval {
        elapsedBeforePause + (resumedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    static func opticalBounds(for scene: EmptyStateScene) -> CGRect {
        loadArtwork(for: scene)?.opticalBounds ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    private static func loadArtwork(for scene: EmptyStateScene) -> Artwork? {
        let key = scene.resourceName as NSString
        if let cached = artwork.object(forKey: key) { return cached }
        guard let url = Bundle.main.url(forResource: scene.resourceName, withExtension: "png", subdirectory: "EmptyScenes"),
              let image = NSImage(contentsOf: url) else { return nil }
        let ink = templateInkBounds(of: image)
        let top = min(ink.minY, EmptySceneAnimationSpec.spec(for: scene).upperOpticalEdge ?? ink.minY)
        let bounds = CGRect(x: ink.minX, y: top, width: ink.width, height: ink.maxY - top)
        image.isTemplate = true
        let loaded = Artwork(image: image, opticalBounds: bounds)
        artwork.setObject(loaded, forKey: key)
        return loaded
    }

    private static func templateInkBounds(of image: NSImage) -> CGRect {
        let fullImage = CGRect(x: 0, y: 0, width: 1, height: 1)
        let width = Int(maxWidth)
        let height = Int(maxWidth / aspectRatio)
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return fullImage }
        bitmap.interpolationQuality = .high
        bitmap.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Ignore faint compression specks and rows containing only isolated edge pixels.
        var ink = CGRect.null
        for y in 0..<height {
            var first = width
            var last = 0
            var count = 0
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 26 {
                first = min(first, x)
                last = x
                count += 1
            }
            if count >= 3 {
                ink = ink.union(CGRect(x: first, y: y, width: last - first + 1, height: 1))
            }
        }
        guard !ink.isNull else { return fullImage }
        return ink.applying(CGAffineTransform(scaleX: 1 / CGFloat(width), y: 1 / CGFloat(height)))
    }
}

private struct GentleSwayShaderModifier: ViewModifier {
    let size: CGSize
    let time: Float
    let zones: [EmptySceneDistortionZone]
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            let z0 = zones.indices.contains(0) ? zones[0] : .empty
            let z1 = zones.indices.contains(1) ? zones[1] : .empty
            let z2 = zones.indices.contains(2) ? zones[2] : .empty
            content.distortionEffect(
                ShaderLibrary.pisaGentleSway(
                    .float2(Float(size.width), Float(size.height)),
                    .float(time),
                    .float4(z0.cx, z0.cy, z0.rx, z0.ry),
                    .float4(z0.ampX, z0.ampY, z0.speed, z0.phase),
                    .float3(z0.pinAxis, z0.pinA, z0.pinB),
                    .float4(z1.cx, z1.cy, z1.rx, z1.ry),
                    .float4(z1.ampX, z1.ampY, z1.speed, z1.phase),
                    .float3(z1.pinAxis, z1.pinA, z1.pinB),
                    .float4(z2.cx, z2.cy, z2.rx, z2.ry),
                    .float4(z2.ampX, z2.ampY, z2.speed, z2.phase),
                    .float3(z2.pinAxis, z2.pinA, z2.pinB)
                ),
                maxSampleOffset: CGSize(width: 14, height: 14)
            )
        } else {
            content
        }
    }
}

private struct EmptySceneDistortionZone {
    let cx, cy, rx, ry: Float
    let ampX, ampY, speed, phase: Float
    let pinAxis, pinA, pinB: Float

    static let empty = Self(cx: 0, cy: 0, rx: 0, ry: 0, ampX: 0, ampY: 0, speed: 1, phase: 0, pinAxis: 0, pinA: 0, pinB: 0)
}

private struct CloudSpec {
    let y, xMin, xMax, scale, speed, phase: Double
    let clipped: Bool
}

private struct BirdSpec {
    let xMin, xMax, y, speed, phase: Double
    let count: Int
    let clipped: Bool
}

private struct SteamSpec {
    let u, v: Double
    let count: Int
    let height, amp: Double
}

private struct RippleSpec {
    let u, v, phase: Double
}

private struct StarSpec {
    let u, v, speed, phase, size: Double
}

private struct RainSpec {
    let x0, x1, y0, y1: Double
    let count: Int
}

private struct DraftLinesSpec {
    let x, y, w, gap: Double
    let count: Int
}

private struct LampConeSpec {
    let u, v, spread, len: Double
}

private struct ClipRectSpec {
    let x0, y0, x1, y1, radius: Double
}

private struct EmptySceneAnimationSpec {
    let zones: [EmptySceneDistortionZone]
    let clip: ClipRectSpec?
    let clouds: [CloudSpec]
    let birds: [BirdSpec]
    let seaGlints: (x0: Double, x1: Double, y0: Double, y1: Double)?
    let steam: [SteamSpec]
    let smokeOrigin: (u: Double, v: Double)?
    let ripples: [RippleSpec]
    let rain: RainSpec?
    let draftLines: DraftLinesSpec?
    let stars: [StarSpec]
    let lampCone: LampConeSpec?

    // The highest moving details can extend into the transparent part of the template.
    // Include the moving details when centering the artwork inside its box.
    var upperOpticalEdge: CGFloat? {
        let cloud = clouds.map { $0.y - $0.scale * 0.051 }.min()
        let stars = stars.map { $0.v - $0.size / 304 }.min()
        let smoke = smokeOrigin.map { $0.v - 0.295 }
        let rain = rain.map { $0.y0 + 0.017 }
        return [cloud, stars, smoke, rain].compactMap { $0 }.min().map { CGFloat($0) }
    }

    var hasActiveZones: Bool {
        zones.contains { $0.rx > 0.0001 && $0.ry > 0.0001 }
    }

    static func spec(for scene: EmptyStateScene) -> Self {
        switch scene {
        case .balconyPisa:
            return Self(
                zones: [
                    .init(cx: 0.345, cy: 0.315, rx: 0.058, ry: 0.100, ampX: 0.0072, ampY: 0.0012, speed: 0.85, phase: 0.0, pinAxis: 1, pinA: 0.425, pinB: 0.240),
                    .init(cx: 0.634, cy: 0.500, rx: 0.044, ry: 0.038, ampX: 0.0024, ampY: 0.0058, speed: 2.20, phase: 0.3, pinAxis: 1, pinA: 0.542, pinB: 0.485),
                    .init(cx: 0.485, cy: 0.665, rx: 0.068, ry: 0.045, ampX: 0.0012, ampY: 0.0042, speed: 1.05, phase: 1.1, pinAxis: 1, pinA: 0.715, pinB: 0.640)
                ],
                clip: nil,
                clouds: [.init(y: 0.245, xMin: 0.24, xMax: 0.66, scale: 1.0, speed: 0.014, phase: 0.48, clipped: false)],
                birds: [.init(xMin: 0.48, xMax: 0.74, y: 0.29, speed: 0.024, phase: 0.2, count: 2, clipped: false)],
                seaGlints: nil,
                steam: [.init(u: 0.338, v: 0.610, count: 3, height: 34, amp: 3.4)],
                smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil, stars: [], lampCone: nil
            )
        case .trainSea:
            return Self(
                zones: [
                    .init(cx: 0.445, cy: 0.558, rx: 0.135, ry: 0.062, ampX: 0.0110, ampY: 0.0018, speed: 1.55, phase: 0.0, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                clip: .init(x0: 0.305, y0: 0.185, x1: 0.692, y1: 0.635, radius: 18),
                clouds: [.init(y: 0.325, xMin: 0.31, xMax: 0.66, scale: 0.92, speed: 0.024, phase: 0.35, clipped: true)],
                birds: [.init(xMin: 0.33, xMax: 0.67, y: 0.31, speed: 0.036, phase: 0.65, count: 2, clipped: true)],
                seaGlints: (0.32, 0.62, 0.515, 0.615),
                steam: [.init(u: 0.428, v: 0.680, count: 3, height: 34, amp: 3.2)],
                smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil, stars: [], lampCone: nil
            )
        case .dogMountains:
            return Self(
                zones: [
                    .init(cx: 0.332, cy: 0.815, rx: 0.058, ry: 0.036, ampX: 0.0030, ampY: 0.0082, speed: 1.65, phase: 0.4, pinAxis: 3, pinA: 0.368, pinB: 0.295),
                    .init(cx: 0.415, cy: 0.640, rx: 0.052, ry: 0.098, ampX: 0.0020, ampY: 0.0065, speed: 1.25, phase: 0.0, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.295, cy: 0.420, rx: 0.075, ry: 0.105, ampX: 0.0052, ampY: 0.0008, speed: 0.78, phase: 0.6, pinAxis: 1, pinA: 0.52, pinB: 0.34)
                ],
                clip: nil,
                clouds: [.init(y: 0.232, xMin: 0.30, xMax: 0.76, scale: 1.12, speed: 0.015, phase: 0.62, clipped: false)],
                birds: [], seaGlints: nil,
                steam: [.init(u: 0.521, v: 0.730, count: 3, height: 32, amp: 3.0)],
                smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil, stars: [], lampCone: nil
            )
        case .lakeBoatCat:
            return Self(
                zones: [
                    .init(cx: 0.595, cy: 0.755, rx: 0.108, ry: 0.086, ampX: 0.0055, ampY: 0.0110, speed: 1.15, phase: 0.0, pinAxis: 4, pinA: 0.495, pinB: 0.545),
                    .init(cx: 0.506, cy: 0.595, rx: 0.032, ry: 0.058, ampX: 0.0014, ampY: 0.0046, speed: 1.25, phase: 1.2, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.245, cy: 0.335, rx: 0.085, ry: 0.090, ampX: 0.0045, ampY: 0.0008, speed: 0.75, phase: 0.3, pinAxis: 1, pinA: 0.41, pinB: 0.26)
                ],
                clip: nil,
                clouds: [.init(y: 0.218, xMin: 0.25, xMax: 0.76, scale: 1.15, speed: 0.014, phase: 0.68, clipped: false)],
                birds: [.init(xMin: 0.24, xMax: 0.76, y: 0.28, speed: 0.022, phase: 0.15, count: 2, clipped: false)],
                seaGlints: nil, steam: [], smokeOrigin: nil,
                ripples: [
                    .init(u: 0.33, v: 0.535, phase: 0.0),
                    .init(u: 0.67, v: 0.548, phase: 0.35),
                    .init(u: 0.43, v: 0.585, phase: 0.70)
                ],
                rain: nil, draftLines: nil, stars: [], lampCone: nil
            )
        case .cafeRain:
            return Self(
                zones: [
                    .init(cx: 0.642, cy: 0.340, rx: 0.100, ry: 0.130, ampX: 0.0085, ampY: 0.0028, speed: 0.92, phase: 0.2, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                clip: nil, clouds: [], birds: [], seaGlints: nil,
                steam: [.init(u: 0.439, v: 0.626, count: 3, height: 34, amp: 3.2)],
                smokeOrigin: nil, ripples: [],
                rain: .init(x0: 0.356, x1: 0.705, y0: 0.195, y1: 0.655, count: 14),
                draftLines: nil, stars: [],
                lampCone: .init(u: 0.500, v: 0.378, spread: 36, len: 68)
            )
        case .catLaptop:
            return Self(
                zones: [
                    .init(cx: 0.720, cy: 0.590, rx: 0.085, ry: 0.095, ampX: 0.0020, ampY: 0.0085, speed: 1.25, phase: 0.0, pinAxis: 4, pinA: 0.640, pinB: 0.688),
                    .init(cx: 0.725, cy: 0.752, rx: 0.092, ry: 0.048, ampX: 0.0042, ampY: 0.0068, speed: 0.90, phase: 1.5, pinAxis: 2, pinA: 0.735, pinB: 0.768)
                ],
                clip: nil, clouds: [], birds: [], seaGlints: nil,
                steam: [.init(u: 0.258, v: 0.562, count: 2, height: 28, amp: 2.6)],
                smokeOrigin: nil, ripples: [], rain: nil,
                draftLines: .init(x: 0.422, y: 0.382, w: 0.135, gap: 0.024, count: 5),
                stars: [], lampCone: nil
            )
        case .twoCatsRoof:
            return Self(
                zones: [
                    .init(cx: 0.504, cy: 0.785, rx: 0.072, ry: 0.072, ampX: 0.0105, ampY: 0.0018, speed: 0.95, phase: 0.0, pinAxis: 2, pinA: 0.720, pinB: 0.765),
                    .init(cx: 0.496, cy: 0.605, rx: 0.082, ry: 0.090, ampX: 0.0014, ampY: 0.0048, speed: 1.15, phase: 0.5, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                clip: nil, clouds: [],
                birds: [.init(xMin: 0.30, xMax: 0.74, y: 0.305, speed: 0.025, phase: 0.75, count: 2, clipped: false)],
                seaGlints: nil, steam: [], smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil,
                stars: [
                    .init(u: 0.548, v: 0.235, speed: 1.05, phase: 0.0, size: 4.5),
                    .init(u: 0.635, v: 0.215, speed: 0.88, phase: 2.1, size: 3.8),
                    .init(u: 0.425, v: 0.255, speed: 0.92, phase: 4.0, size: 3.2)
                ],
                lampCone: nil
            )
        case .catWindow:
            return Self(
                zones: [
                    .init(cx: 0.285, cy: 0.505, rx: 0.090, ry: 0.195, ampX: 0.0135, ampY: 0.0052, speed: 1.08, phase: 0.0, pinAxis: 3, pinA: 0.346, pinB: 0.288),
                    .init(cx: 0.472, cy: 0.805, rx: 0.038, ry: 0.078, ampX: 0.0110, ampY: 0.0014, speed: 0.92, phase: 1.1, pinAxis: 2, pinA: 0.725, pinB: 0.790),
                    .init(cx: 0.468, cy: 0.625, rx: 0.044, ry: 0.088, ampX: 0.0012, ampY: 0.0048, speed: 1.18, phase: 0.0, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                clip: nil, clouds: [], birds: [], seaGlints: nil,
                steam: [.init(u: 0.545, v: 0.642, count: 2, height: 30, amp: 2.8)],
                smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil,
                stars: [
                    .init(u: 0.439, v: 0.415, speed: 1.0, phase: 0.0, size: 4.4),
                    .init(u: 0.563, v: 0.285, speed: 0.85, phase: 2.3, size: 3.8)
                ],
                lampCone: nil
            )
        case .dogSleepLamp:
            return Self(
                zones: [
                    .init(cx: 0.492, cy: 0.545, rx: 0.125, ry: 0.095, ampX: 0.0018, ampY: 0.0092, speed: 1.18, phase: 0.0, pinAxis: 1, pinA: 0.655, pinB: 0.580),
                    .init(cx: 0.545, cy: 0.695, rx: 0.078, ry: 0.036, ampX: 0.0055, ampY: 0.0032, speed: 0.82, phase: 1.2, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                clip: nil, clouds: [], birds: [], seaGlints: nil,
                steam: [.init(u: 0.726, v: 0.608, count: 3, height: 32, amp: 3.0)],
                smokeOrigin: nil, ripples: [], rain: nil, draftLines: nil, stars: [],
                lampCone: .init(u: 0.614, v: 0.312, spread: 40, len: 76)
            )
        case .cabinPines:
            return Self(
                zones: [
                    .init(cx: 0.335, cy: 0.325, rx: 0.090, ry: 0.160, ampX: 0.0085, ampY: 0.0014, speed: 0.82, phase: 0.0, pinAxis: 1, pinA: 0.500, pinB: 0.315),
                    .init(cx: 0.678, cy: 0.335, rx: 0.080, ry: 0.150, ampX: 0.0080, ampY: 0.0014, speed: 0.82, phase: 0.6, pinAxis: 1, pinA: 0.500, pinB: 0.325)
                ],
                clip: nil,
                clouds: [.init(y: 0.245, xMin: 0.30, xMax: 0.72, scale: 0.96, speed: 0.015, phase: 0.42, clipped: false)],
                birds: [], seaGlints: nil, steam: [],
                smokeOrigin: (0.554, 0.432),
                ripples: [], rain: nil, draftLines: nil, stars: [], lampCone: nil
            )
        }
    }

    func drawOverlays(in ctx: inout GraphicsContext, size: CGSize, time t: Double, ink: Color) {
        let w = size.width
        let h = size.height
        let scaleFactor = w / 540.0

        func clipPath(_ c: ClipRectSpec) -> Path {
            let rect = CGRect(x: c.x0 * w, y: c.y0 * h, width: (c.x1 - c.x0) * w, height: (c.y1 - c.y0) * h)
            return Path(roundedRect: rect, cornerRadius: c.radius * scaleFactor)
        }

        // 1. Drifting monoline clouds
        for cl in clouds {
            ctx.drawLayer { layer in
                if cl.clipped, let clip { layer.clip(to: clipPath(clip)) }
                let u = (t * cl.speed + cl.phase).truncatingRemainder(dividingBy: 1.0)
                let cx = (cl.xMin + u * (cl.xMax - cl.xMin)) * w
                let cy = cl.y * h + sin(t * 0.5) * 1.5
                let fade = min(min(u / 0.14, (1.0 - u) / 0.14), 1.0)
                let s = cl.scale * scaleFactor
                var path = Path()
                path.move(to: CGPoint(x: cx - 34 * s, y: cy + 8 * s))
                path.addCurve(to: CGPoint(x: cx - 18 * s, y: cy - 3 * s),
                              control1: CGPoint(x: cx - 36 * s, y: cy - 1 * s),
                              control2: CGPoint(x: cx - 26 * s, y: cy - 6 * s))
                path.addCurve(to: CGPoint(x: cx + 12 * s, y: cy - 8 * s),
                              control1: CGPoint(x: cx - 15 * s, y: cy - 16 * s),
                              control2: CGPoint(x: cx + 4 * s, y: cy - 19 * s))
                path.addCurve(to: CGPoint(x: cx + 32 * s, y: cy + 8 * s),
                              control1: CGPoint(x: cx + 22 * s, y: cy - 11 * s),
                              control2: CGPoint(x: cx + 33 * s, y: cy - 2 * s))
                path.closeSubpath()
                layer.stroke(path, with: .color(ink.opacity(0.68 * fade)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
            }
        }

        // 2. Gliding birds
        for bg in birds {
            ctx.drawLayer { layer in
                if bg.clipped, let clip { layer.clip(to: clipPath(clip)) }
                for i in 0..<bg.count {
                    let u = (t * bg.speed + bg.phase + Double(i) * 0.12).truncatingRemainder(dividingBy: 1.0)
                    let x = (bg.xMax - u * (bg.xMax - bg.xMin)) * w
                    let y = (bg.y + Double(i) * 0.032) * h + sin(t * 1.5 + Double(i) * 2.0) * 3.0
                    let fade = min(min(u / 0.14, (1.0 - u) / 0.14), 1.0)
                    let sz = (6.5 - Double(i) * 1.2) * scaleFactor
                    let tipY = sin(t * 3.6 + Double(i) * 1.8) * sz * 0.45
                    var p = Path()
                    p.move(to: CGPoint(x: x - sz, y: y + tipY))
                    p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - sz * 0.45, y: y - sz * 0.45))
                    p.addQuadCurve(to: CGPoint(x: x + sz, y: y + tipY), control: CGPoint(x: x + sz * 0.45, y: y - sz * 0.45))
                    layer.stroke(p, with: .color(ink.opacity(0.68 * fade)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
                }
            }
        }

        // 3. Sea glints
        if let sg = seaGlints {
            ctx.drawLayer { layer in
                if let clip { layer.clip(to: clipPath(clip)) }
                for i in 0..<6 {
                    let u = (t * 0.11 + Double(i) * 0.17).truncatingRemainder(dividingBy: 1.0)
                    let x = (sg.x1 - u * (sg.x1 - sg.x0)) * w
                    let y = (sg.y0 + (Double(i) * 0.23).truncatingRemainder(dividingBy: 1.0) * (sg.y1 - sg.y0)) * h
                    let alpha = sin(u * .pi) * 0.42
                    var p = Path()
                    p.move(to: CGPoint(x: x - 9 * scaleFactor, y: y))
                    p.addLine(to: CGPoint(x: x + 9 * scaleFactor, y: y))
                    layer.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                }
            }
        }

        // 4. Steam wisps
        for st in steam {
            for i in 0..<st.count {
                let phase = (t * 0.30 + Double(i) / Double(st.count)).truncatingRemainder(dividingBy: 1.0)
                let alpha = sin(phase * .pi) * 0.65
                let bx = (st.u + (Double(i) - Double(st.count - 1) / 2.0) * 0.011) * w
                let by = st.v * h - phase * (st.height * scaleFactor * 0.78)
                var p = Path()
                for k in 0...12 {
                    let f = Double(k) / 12.0
                    let x = bx + sin(f * 5.2 + t * 1.9 + Double(i) * 2.2) * st.amp * scaleFactor
                    let y = by - f * st.height * scaleFactor
                    if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
            }
        }

        // 5. Chimney smoke ribbon
        if let sm = smokeOrigin {
            for r in 0..<3 {
                let phase = (t * 0.21 + Double(r) / 3.0).truncatingRemainder(dividingBy: 1.0)
                let alpha = sin(phase * .pi) * 0.64
                let sx = sm.u * w
                let sy = sm.v * h
                var p = Path()
                for k in 0...22 {
                    let f = Double(k) / 22.0
                    let rise = phase * 0.26 + f * 0.74
                    let x = sx + rise * 26 * scaleFactor + sin(rise * 8.2 - t * 1.7 + Double(r) * 2.1) * (4 + rise * 12) * scaleFactor
                    let y = sy - rise * (h * 0.32)
                    if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            }
        }

        // 6. Lake ripples
        for rp in ripples {
            let u = (t * 0.24 + rp.phase).truncatingRemainder(dividingBy: 1.0)
            let alpha = sin(u * .pi) * 0.50
            let rx = (10 + u * 34) * scaleFactor
            let ry = (2.0 + u * 5.2) * scaleFactor
            let rect = CGRect(x: rp.u * w - rx, y: rp.v * h - ry, width: rx * 2, height: ry * 2)
            ctx.stroke(Path(ellipseIn: rect), with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 0.95))
        }

        // 7. Cozy cafe rain
        if let rn = rain {
            ctx.drawLayer { layer in
                let rect = CGRect(x: rn.x0 * w, y: rn.y0 * h, width: (rn.x1 - rn.x0) * w, height: (rn.y1 - rn.y0) * h)
                layer.clip(to: Path(rect))
                for i in 0..<rn.count {
                    let dur = 2.6 + Double(i % 4) * 0.45
                    let u = ((t + Double(i) * 0.67).truncatingRemainder(dividingBy: dur)) / dur
                    let alpha = sin(u * .pi) * 0.56
                    let startX = rn.x0 + 0.04 + (Double(i) * 0.137).truncatingRemainder(dividingBy: 1.0) * (rn.x1 - rn.x0 + 0.06)
                    let x = startX * w - u * 44 * scaleFactor
                    let y = (rn.y0 - 0.04) * h + u * ((rn.y1 - rn.y0 + 0.08) * h)
                    let len = (14 + Double(i % 3) * 6) * scaleFactor
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x - len * 0.42, y: y + len))
                    layer.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: i % 3 == 0 ? 1.05 : 0.85, lineCap: .round))
                }
            }
        }

        // 8. Live writing draft lines on laptop screen
        if let dl = draftLines {
            let widths = [0.42, 0.92, 0.78, 0.88, 0.62]
            let cycle = (t * 0.55).truncatingRemainder(dividingBy: Double(dl.count) + 1.8)
            let fadeAll = cycle > Double(dl.count) + 0.9 ? max(0, 1.0 - (cycle - (Double(dl.count) + 0.9)) / 0.8) : 1.0
            var curX = dl.x * w
            var curY = dl.y * h
            for i in 0..<dl.count {
                let pVal = max(0, min(1, cycle - Double(i) * 0.88))
                let y = (dl.y + Double(i) * dl.gap) * h
                let x0 = dl.x * w
                let x1 = x0 + dl.w * w * widths[i % widths.count] * pVal
                if pVal > 0.02 {
                    var p = Path()
                    p.move(to: CGPoint(x: x0, y: y))
                    p.addLine(to: CGPoint(x: x1, y: y))
                    ctx.stroke(p, with: .color(ink.opacity(0.65 * fadeAll)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                    curX = x1 + 3.5 * scaleFactor
                    curY = y
                }
            }
            let curOp = (0.2 + 0.7 * (0.5 + 0.5 * sin(t * 3.8))) * fadeAll
            var cp = Path()
            cp.move(to: CGPoint(x: curX, y: curY - 4 * scaleFactor))
            cp.addLine(to: CGPoint(x: curX, y: curY + 4 * scaleFactor))
            ctx.stroke(cp, with: .color(ink.opacity(curOp)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }

        // 9. Twinkling 4-point stars
        for st in stars {
            let pulse = 0.5 + 0.5 * sin(t * st.speed + st.phase)
            let r = st.size * scaleFactor * (0.4 + 0.7 * pulse)
            let alpha = 0.18 + 0.60 * pulse
            let sx = st.u * w
            let sy = st.v * h
            var p = Path()
            p.move(to: CGPoint(x: sx - r, y: sy))
            p.addLine(to: CGPoint(x: sx + r, y: sy))
            p.move(to: CGPoint(x: sx, y: sy - r))
            p.addLine(to: CGPoint(x: sx, y: sy + r))
            ctx.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 0.95, lineCap: .round))
        }

        // 10. Warm breathing lamp light cone
        if let lc = lampCone {
            let glow = 0.12 + 0.24 * (0.5 + 0.5 * sin(t * 1.15))
            let lx = lc.u * w
            let ly = lc.v * h
            for k in [-1.0, -0.35, 0.35, 1.0] {
                var p = Path()
                p.move(to: CGPoint(x: lx + k * lc.spread * 0.28 * scaleFactor, y: ly))
                p.addLine(to: CGPoint(x: lx + k * lc.spread * scaleFactor, y: ly + lc.len * scaleFactor))
                ctx.stroke(p, with: .color(ink.opacity(glow)), style: StrokeStyle(lineWidth: 0.85, lineCap: .round, dash: [4, 4]))
            }
        }
    }
}
