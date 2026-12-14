import SwiftUI
import AppKit

/// A template illustration with local Metal distortion, native graphite sprite layers,
/// and subtle atmospheric Canvas details.
struct EmptyStateIllustrationView: View {
    private static let calmSpeedScale: Double = 0.5
    static let maxWidth: CGFloat = 552
    static let aspectRatio: CGFloat = 16.0 / 9.0
    private static let defaultOpacity: Double = 0.85
    private static let platePixelWidth: CGFloat = 1280
    private static let platePixelHeight: CGFloat = 720
    private static let artwork = NSCache<NSString, Artwork>()
    private static let sprites = NSCache<NSString, SpriteAsset>()

    private final class Artwork {
        let image: NSImage
        let opticalBounds: CGRect

        init(image: NSImage, opticalBounds: CGRect) {
            self.image = image
            self.opticalBounds = opticalBounds
        }
    }

    private final class SpriteAsset {
        let image: NSImage
        let normalizedSize: CGSize

        init(image: NSImage, normalizedSize: CGSize) {
            self.image = image
            self.normalizedSize = normalizedSize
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
        let spriteNames = spec.requiredSprites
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
                    } symbols: {
                        ForEach(spriteNames, id: \.self) { spriteName in
                            if let sprite = Self.loadSprite(named: spriteName) {
                                Image(nsImage: sprite.image)
                                    .renderingMode(.template)
                                    .resizable()
                                    .frame(
                                        width: sprite.normalizedSize.width * size.width,
                                        height: sprite.normalizedSize.height * size.height
                                    )
                                    .foregroundStyle(PisaDesign.Colors.mutedInk.opacity(Self.defaultOpacity))
                                    .tag(spriteName)
                            }
                        }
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

    private static func loadSprite(named name: String) -> SpriteAsset? {
        let key = name as NSString
        if let cached = sprites.object(forKey: key) { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "EmptyScenes"),
              let image = NSImage(contentsOf: url),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        image.isTemplate = true
        let normSize = CGSize(
            width: CGFloat(cg.width) / platePixelWidth,
            height: CGFloat(cg.height) / platePixelHeight
        )
        let asset = SpriteAsset(image: image, normalizedSize: normSize)
        sprites.setObject(asset, forKey: key)
        return asset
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
                maxSampleOffset: CGSize(width: 22, height: 22)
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

private struct SpriteCloudSpec {
    let sprite: String
    let y, xMin, xMax, scale, speed, phase: Double
    let clipped: Bool
}

private struct SpriteBirdsSpec {
    let sprite: String
    let xMin, xMax, y, speed, phase: Double
    let scale: Double
    let clipped: Bool
}

private struct SteamSpec {
    let u, v: Double
    let count: Int
    let height, amp: Double
}

private struct RippleSpec {
    let u, v, phase: Double
    let scale: Double

    init(u: Double, v: Double, phase: Double, scale: Double = 1.0) {
        self.u = u
        self.v = v
        self.phase = phase
        self.scale = scale
    }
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
    let tiltX: Double

    init(u: Double, v: Double, spread: Double, len: Double, tiltX: Double = 0) {
        self.u = u
        self.v = v
        self.spread = spread
        self.len = len
        self.tiltX = tiltX
    }
}

private struct ClipRectSpec {
    let x0, y0, x1, y1, radius: Double
}

private struct DustMotesSpec {
    let x0, x1, y0, y1: Double
    let count: Int
    let seed: Double
}

private struct SpriteFallingLeavesSpec {
    let sprites: [String]
    let x0, x1, y0, y1: Double
    let count: Int
    let driftX: Double
    let scale: Double
}

private struct VinylSpinSpec {
    let u, v, rx, ry: Double
}

private struct LighthouseBeamSpec {
    let u, v, length, halfAngle: Double
}

private struct ShootingStarSpec {
    let x0, y0, x1, y1, period, offset: Double
    let clipped: Bool
}

private struct HaloGlowSpec {
    let u, v, radius, speed, phase: Double
}

private struct SpriteButterflySpec {
    let sprite: String
    let u, v, ampX, ampY: Double
}

private struct EmptySceneAnimationSpec {
    var zones: [EmptySceneDistortionZone] = []
    var clip: ClipRectSpec? = nil
    var spriteClouds: [SpriteCloudSpec] = []
    var spriteBirds: [SpriteBirdsSpec] = []
    var seaGlints: (x0: Double, x1: Double, y0: Double, y1: Double)? = nil
    var steam: [SteamSpec] = []
    var smokeOrigin: (u: Double, v: Double)? = nil
    var ripples: [RippleSpec] = []
    var rain: RainSpec? = nil
    var draftLines: DraftLinesSpec? = nil
    var stars: [StarSpec] = []
    var lampCone: LampConeSpec? = nil
    var dustMotes: DustMotesSpec? = nil
    var fallingLeaves: SpriteFallingLeavesSpec? = nil
    var vinylSpin: VinylSpinSpec? = nil
    var lighthouseBeam: LighthouseBeamSpec? = nil
    var shootingStar: ShootingStarSpec? = nil
    var haloGlows: [HaloGlowSpec] = []
    var butterfly: SpriteButterflySpec? = nil

    var requiredSprites: [String] {
        var names: [String] = []
        func appendUnique(_ name: String) {
            if !names.contains(name) { names.append(name) }
        }
        for c in spriteClouds { appendUnique(c.sprite) }
        for b in spriteBirds { appendUnique(b.sprite) }
        if let fl = fallingLeaves {
            for s in fl.sprites { appendUnique(s) }
        }
        if let bf = butterfly { appendUnique(bf.sprite) }
        return names
    }

    // The highest moving details can extend into the transparent part of the template.
    // Include the moving details when centering the artwork inside its box.
    var upperOpticalEdge: CGFloat? {
        let cloud = spriteClouds.map { $0.y - $0.scale * 0.055 }.min()
        let star = stars.map { $0.v - $0.size / 304 }.min()
        let smoke = smokeOrigin.map { $0.v - 0.295 }
        let rainTop = rain.map { $0.y0 + 0.017 }
        return [cloud, star, smoke, rainTop].compactMap { $0 }.min().map { CGFloat($0) }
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
                spriteClouds: [.init(sprite: "sprite_cloud_01", y: 0.250, xMin: 0.28, xMax: 0.66, scale: 1.0, speed: 0.013, phase: 0.48, clipped: false)],
                steam: [.init(u: 0.338, v: 0.610, count: 2, height: 28, amp: 2.4)]
            )

        case .trainSea:
            return Self(
                zones: [
                    .init(cx: 0.490, cy: 0.495, rx: 0.135, ry: 0.062, ampX: 0.0105, ampY: 0.0016, speed: 1.50, phase: 0.0, pinAxis: 1, pinA: 0.562, pinB: 0.505)
                ],
                clip: .init(x0: 0.350, y0: 0.168, x1: 0.651, y1: 0.568, radius: 22),
                spriteClouds: [.init(sprite: "sprite_cloud_02", y: 0.245, xMin: 0.36, xMax: 0.64, scale: 1.0, speed: 0.020, phase: 0.74, clipped: true)],
                spriteBirds: [.init(sprite: "sprite_birds_02", xMin: 0.37, xMax: 0.62, y: 0.305, speed: 0.026, phase: 0.76, scale: 1.0, clipped: true)],
                seaGlints: (0.365, 0.635, 0.425, 0.550)
            )

        case .dogMountains:
            return Self(
                zones: [
                    .init(cx: 0.335, cy: 0.742, rx: 0.052, ry: 0.036, ampX: 0.0035, ampY: 0.0085, speed: 1.75, phase: 0.4, pinAxis: 3, pinA: 0.382, pinB: 0.305),
                    .init(cx: 0.405, cy: 0.555, rx: 0.052, ry: 0.105, ampX: 0.0018, ampY: 0.0062, speed: 1.20, phase: 0.0, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.285, cy: 0.440, rx: 0.052, ry: 0.105, ampX: 0.0055, ampY: 0.0008, speed: 0.85, phase: 0.6, pinAxis: 1, pinA: 0.560, pinB: 0.360)
                ],
                spriteClouds: [.init(sprite: "sprite_cloud_03", y: 0.238, xMin: 0.34, xMax: 0.76, scale: 1.0, speed: 0.013, phase: 0.63, clipped: false)]
            )

        case .lakeBoatCat:
            return Self(
                zones: [
                    .init(cx: 0.595, cy: 0.755, rx: 0.108, ry: 0.086, ampX: 0.0055, ampY: 0.0110, speed: 1.15, phase: 0.0, pinAxis: 4, pinA: 0.495, pinB: 0.545),
                    .init(cx: 0.506, cy: 0.595, rx: 0.032, ry: 0.058, ampX: 0.0014, ampY: 0.0046, speed: 1.25, phase: 1.2, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.245, cy: 0.335, rx: 0.085, ry: 0.090, ampX: 0.0045, ampY: 0.0008, speed: 0.75, phase: 0.3, pinAxis: 1, pinA: 0.41, pinB: 0.26)
                ],
                spriteClouds: [.init(sprite: "sprite_cloud_04", y: 0.218, xMin: 0.30, xMax: 0.76, scale: 1.0, speed: 0.013, phase: 0.68, clipped: false)],
                ripples: [
                    .init(u: 0.33, v: 0.535, phase: 0.0),
                    .init(u: 0.67, v: 0.548, phase: 0.35),
                    .init(u: 0.43, v: 0.585, phase: 0.70)
                ]
            )

        case .cafeRain:
            return Self(
                zones: [
                    .init(cx: 0.642, cy: 0.340, rx: 0.100, ry: 0.130, ampX: 0.0085, ampY: 0.0028, speed: 0.92, phase: 0.2, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                steam: [.init(u: 0.439, v: 0.626, count: 2, height: 28, amp: 2.4)],
                rain: .init(x0: 0.356, x1: 0.705, y0: 0.195, y1: 0.655, count: 14),
                lampCone: .init(u: 0.500, v: 0.378, spread: 36, len: 68)
            )

        case .catLaptop:
            return Self(
                zones: [
                    .init(cx: 0.675, cy: 0.545, rx: 0.075, ry: 0.088, ampX: 0.0018, ampY: 0.0078, speed: 1.18, phase: 0.0, pinAxis: 4, pinA: 0.628, pinB: 0.665),
                    .init(cx: 0.672, cy: 0.655, rx: 0.075, ry: 0.036, ampX: 0.0038, ampY: 0.0052, speed: 0.90, phase: 1.5, pinAxis: 4, pinA: 0.626, pinB: 0.655),
                    .init(cx: 0.253, cy: 0.495, rx: 0.045, ry: 0.045, ampX: 0.0040, ampY: 0.0012, speed: 0.95, phase: 0.7, pinAxis: 1, pinA: 0.542, pinB: 0.465)
                ],
                draftLines: .init(x: 0.425, y: 0.382, w: 0.105, gap: 0.028, count: 4)
            )

        case .twoCatsRoof:
            return Self(
                zones: [
                    .init(cx: 0.504, cy: 0.785, rx: 0.072, ry: 0.072, ampX: 0.0105, ampY: 0.0018, speed: 0.95, phase: 0.0, pinAxis: 2, pinA: 0.720, pinB: 0.765),
                    .init(cx: 0.496, cy: 0.605, rx: 0.082, ry: 0.090, ampX: 0.0014, ampY: 0.0048, speed: 1.15, phase: 0.5, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                spriteBirds: [.init(sprite: "sprite_birds_07", xMin: 0.34, xMax: 0.74, y: 0.315, speed: 0.022, phase: 0.20, scale: 1.0, clipped: false)],
                stars: [
                    .init(u: 0.548, v: 0.235, speed: 1.05, phase: 0.0, size: 4.0),
                    .init(u: 0.635, v: 0.215, speed: 0.88, phase: 2.1, size: 3.4),
                    .init(u: 0.425, v: 0.255, speed: 0.92, phase: 4.0, size: 3.0)
                ]
            )

        case .catWindow:
            return Self(
                zones: [
                    .init(cx: 0.295, cy: 0.565, rx: 0.068, ry: 0.195, ampX: 0.0135, ampY: 0.0048, speed: 1.05, phase: 0.0, pinAxis: 3, pinA: 0.352, pinB: 0.280),
                    .init(cx: 0.452, cy: 0.790, rx: 0.026, ry: 0.055, ampX: 0.0105, ampY: 0.0014, speed: 0.95, phase: 1.1, pinAxis: 2, pinA: 0.742, pinB: 0.785),
                    .init(cx: 0.452, cy: 0.640, rx: 0.036, ry: 0.068, ampX: 0.0012, ampY: 0.0046, speed: 1.15, phase: 0.0, pinAxis: 1, pinA: 0.705, pinB: 0.610)
                ],
                clip: .init(x0: 0.420, y0: 0.210, x1: 0.618, y1: 0.460, radius: 2),
                stars: [
                    .init(u: 0.493, v: 0.278, speed: 1.00, phase: 0.0, size: 3.8),
                    .init(u: 0.592, v: 0.368, speed: 0.85, phase: 2.3, size: 3.4),
                    .init(u: 0.458, v: 0.345, speed: 0.92, phase: 4.1, size: 2.6)
                ],
                shootingStar: .init(x0: 0.445, y0: 0.228, x1: 0.595, y1: 0.335, period: 11.5, offset: 3.2, clipped: true)
            )

        case .dogSleepLamp:
            return Self(
                zones: [
                    .init(cx: 0.465, cy: 0.505, rx: 0.115, ry: 0.075, ampX: 0.0016, ampY: 0.0088, speed: 1.12, phase: 0.0, pinAxis: 1, pinA: 0.615, pinB: 0.480),
                    .init(cx: 0.545, cy: 0.620, rx: 0.058, ry: 0.035, ampX: 0.0045, ampY: 0.0028, speed: 0.80, phase: 1.2, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                lampCone: .init(u: 0.556, v: 0.256, spread: 42, len: 88, tiltX: -0.045),
                dustMotes: .init(x0: 0.44, x1: 0.57, y0: 0.28, y1: 0.44, count: 4, seed: 1.3)
            )

        case .cabinPines:
            return Self(
                zones: [
                    .init(cx: 0.335, cy: 0.325, rx: 0.090, ry: 0.160, ampX: 0.0085, ampY: 0.0014, speed: 0.82, phase: 0.0, pinAxis: 1, pinA: 0.500, pinB: 0.315),
                    .init(cx: 0.678, cy: 0.335, rx: 0.080, ry: 0.150, ampX: 0.0080, ampY: 0.0014, speed: 0.82, phase: 0.6, pinAxis: 1, pinA: 0.500, pinB: 0.325)
                ],
                spriteClouds: [.init(sprite: "sprite_cloud_10", y: 0.256, xMin: 0.32, xMax: 0.70, scale: 1.0, speed: 0.013, phase: 0.40, clipped: false)],
                smokeOrigin: (0.554, 0.432)
            )

        case .bicycleCanal:
            return Self(
                zones: [
                    .init(cx: 0.482, cy: 0.375, rx: 0.046, ry: 0.068, ampX: 0.0068, ampY: 0.0014, speed: 1.05, phase: 0.0, pinAxis: 1, pinA: 0.442, pinB: 0.345),
                    .init(cx: 0.688, cy: 0.502, rx: 0.058, ry: 0.028, ampX: 0.0032, ampY: 0.0055, speed: 1.35, phase: 0.8, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.770, cy: 0.340, rx: 0.028, ry: 0.055, ampX: 0.0035, ampY: 0.0008, speed: 0.82, phase: 1.4, pinAxis: 1, pinA: 0.405, pinB: 0.300)
                ],
                seaGlints: (0.58, 0.77, 0.535, 0.640),
                ripples: [
                    .init(u: 0.662, v: 0.498, phase: 0.0, scale: 0.72),
                    .init(u: 0.713, v: 0.522, phase: 0.45, scale: 0.72),
                    .init(u: 0.625, v: 0.585, phase: 0.82, scale: 0.85)
                ]
            )

        case .catVinyl:
            return Self(
                zones: [
                    .init(cx: 0.642, cy: 0.388, rx: 0.072, ry: 0.108, ampX: 0.0062, ampY: 0.0018, speed: 0.90, phase: 0.0, pinAxis: 1, pinA: 0.496, pinB: 0.330),
                    .init(cx: 0.305, cy: 0.655, rx: 0.044, ry: 0.032, ampX: 0.0042, ampY: 0.0052, speed: 1.05, phase: 0.9, pinAxis: 3, pinA: 0.352, pinB: 0.285),
                    .init(cx: 0.432, cy: 0.325, rx: 0.048, ry: 0.065, ampX: 0.0018, ampY: 0.0038, speed: 1.25, phase: 0.4, pinAxis: 1, pinA: 0.398, pinB: 0.300)
                ],
                dustMotes: .init(x0: 0.46, x1: 0.60, y0: 0.36, y1: 0.50, count: 3, seed: 2.7),
                vinylSpin: .init(u: 0.520, v: 0.560, rx: 0.076, ry: 0.034)
            )

        case .hammockPines:
            return Self(
                zones: [
                    .init(cx: 0.500, cy: 0.605, rx: 0.132, ry: 0.125, ampX: 0.0042, ampY: 0.0095, speed: 0.92, phase: 0.0, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.342, cy: 0.295, rx: 0.088, ry: 0.165, ampX: 0.0068, ampY: 0.0012, speed: 0.80, phase: 0.0, pinAxis: 1, pinA: 0.450, pinB: 0.240),
                    .init(cx: 0.658, cy: 0.305, rx: 0.088, ry: 0.165, ampX: 0.0068, ampY: 0.0012, speed: 0.80, phase: 0.9, pinAxis: 1, pinA: 0.455, pinB: 0.245)
                ],
                spriteClouds: [.init(sprite: "sprite_cloud_13", y: 0.286, xMin: 0.41, xMax: 0.59, scale: 1.0, speed: 0.015, phase: 0.68, clipped: false)],
                butterfly: .init(sprite: "sprite_butterfly_13", u: 0.480, v: 0.362, ampX: 0.042, ampY: 0.022)
            )

        case .dogAutumnPath:
            return Self(
                zones: [
                    .init(cx: 0.565, cy: 0.195, rx: 0.125, ry: 0.115, ampX: 0.0055, ampY: 0.0075, speed: 0.92, phase: 0.0, pinAxis: 3, pinA: 0.688, pinB: 0.515),
                    .init(cx: 0.392, cy: 0.790, rx: 0.032, ry: 0.024, ampX: 0.0025, ampY: 0.0075, speed: 2.30, phase: 0.2, pinAxis: 3, pinA: 0.422, pinB: 0.372),
                    .init(cx: 0.485, cy: 0.615, rx: 0.055, ry: 0.115, ampX: 0.0018, ampY: 0.0052, speed: 1.35, phase: 0.6, pinAxis: 1, pinA: 0.760, pinB: 0.560)
                ],
                fallingLeaves: .init(
                    sprites: ["sprite_leaf_1", "sprite_leaf_2", "sprite_leaf_3", "sprite_leaf_4"],
                    x0: 0.47, x1: 0.61, y0: 0.26, y1: 0.75, count: 4, driftX: -0.026, scale: 0.96
                )
            )

        case .vintageTram:
            return Self(
                zones: [
                    .init(cx: 0.676, cy: 0.555, rx: 0.026, ry: 0.062, ampX: 0.0042, ampY: 0.0012, speed: 0.90, phase: 0.0, pinAxis: 1, pinA: 0.620, pinB: 0.520),
                    .init(cx: 0.370, cy: 0.435, rx: 0.022, ry: 0.042, ampX: 0.0038, ampY: 0.0014, speed: 1.05, phase: 0.7, pinAxis: 0, pinA: 0, pinB: 0),
                    .init(cx: 0.575, cy: 0.310, rx: 0.055, ry: 0.022, ampX: 0.0006, ampY: 0.0028, speed: 1.15, phase: 1.3, pinAxis: 0, pinA: 0, pinB: 0)
                ],
                dustMotes: .init(x0: 0.31, x1: 0.42, y0: 0.28, y1: 0.44, count: 3, seed: 4.1),
                haloGlows: [
                    .init(u: 0.345, v: 0.322, radius: 19, speed: 1.15, phase: 0.0),
                    .init(u: 0.470, v: 0.658, radius: 11, speed: 0.95, phase: 1.6)
                ]
            )

        case .bookshelfCat:
            return Self(
                zones: [
                    .init(cx: 0.455, cy: 0.280, rx: 0.105, ry: 0.068, ampX: 0.0016, ampY: 0.0085, speed: 1.15, phase: 0.0, pinAxis: 1, pinA: 0.352, pinB: 0.260),
                    .init(cx: 0.665, cy: 0.755, rx: 0.055, ry: 0.135, ampX: 0.0115, ampY: 0.0022, speed: 0.88, phase: 0.4, pinAxis: 2, pinA: 0.635, pinB: 0.720),
                    .init(cx: 0.642, cy: 0.275, rx: 0.065, ry: 0.072, ampX: 0.0055, ampY: 0.0016, speed: 0.96, phase: 0.8, pinAxis: 1, pinA: 0.350, pinB: 0.250)
                ],
                dustMotes: .init(x0: 0.30, x1: 0.71, y0: 0.18, y1: 0.72, count: 4, seed: 5.5)
            )

        case .lighthouseSailboat:
            return Self(
                zones: [
                    .init(cx: 0.708, cy: 0.540, rx: 0.042, ry: 0.078, ampX: 0.0058, ampY: 0.0052, speed: 1.05, phase: 0.0, pinAxis: 1, pinA: 0.615, pinB: 0.515),
                    .init(cx: 0.285, cy: 0.585, rx: 0.068, ry: 0.080, ampX: 0.0075, ampY: 0.0018, speed: 1.20, phase: 0.6, pinAxis: 1, pinA: 0.665, pinB: 0.545)
                ],
                spriteClouds: [.init(sprite: "sprite_cloud_17", y: 0.290, xMin: 0.49, xMax: 0.76, scale: 1.0, speed: 0.012, phase: 0.50, clipped: false)],
                spriteBirds: [.init(sprite: "sprite_birds_17", xMin: 0.49, xMax: 0.75, y: 0.435, speed: 0.020, phase: 0.62, scale: 1.0, clipped: false)],
                seaGlints: (0.53, 0.78, 0.60, 0.76),
                ripples: [
                    .init(u: 0.600, v: 0.728, phase: 0.15, scale: 0.75),
                    .init(u: 0.495, v: 0.755, phase: 0.62, scale: 0.80)
                ],
                lighthouseBeam: .init(u: 0.390, v: 0.282, length: 145, halfAngle: 0.13)
            )

        case .foxForest:
            return Self(
                zones: [
                    .init(cx: 0.490, cy: 0.475, rx: 0.062, ry: 0.095, ampX: 0.0018, ampY: 0.0068, speed: 1.18, phase: 0.0, pinAxis: 1, pinA: 0.585, pinB: 0.440),
                    .init(cx: 0.345, cy: 0.625, rx: 0.072, ry: 0.130, ampX: 0.0072, ampY: 0.0022, speed: 0.88, phase: 0.2, pinAxis: 3, pinA: 0.415, pinB: 0.315),
                    .init(cx: 0.655, cy: 0.620, rx: 0.072, ry: 0.145, ampX: 0.0072, ampY: 0.0022, speed: 0.88, phase: 1.2, pinAxis: 4, pinA: 0.585, pinB: 0.685)
                ],
                dustMotes: .init(x0: 0.31, x1: 0.69, y0: 0.22, y1: 0.66, count: 5, seed: 7.2)
            )

        case .balconyTelescope:
            return Self(
                zones: [
                    .init(cx: 0.338, cy: 0.515, rx: 0.048, ry: 0.120, ampX: 0.0068, ampY: 0.0016, speed: 0.92, phase: 0.0, pinAxis: 1, pinA: 0.638, pinB: 0.460)
                ],
                stars: [
                    .init(u: 0.471, v: 0.190, speed: 1.05, phase: 0.0, size: 3.6),
                    .init(u: 0.418, v: 0.248, speed: 0.88, phase: 1.8, size: 3.8),
                    .init(u: 0.552, v: 0.371, speed: 0.96, phase: 3.1, size: 3.4),
                    .init(u: 0.640, v: 0.159, speed: 0.82, phase: 4.4, size: 3.2),
                    .init(u: 0.681, v: 0.343, speed: 1.12, phase: 2.5, size: 2.8),
                    .init(u: 0.351, v: 0.208, speed: 0.90, phase: 5.2, size: 2.8)
                ],
                shootingStar: .init(x0: 0.39, y0: 0.145, x1: 0.67, y1: 0.265, period: 10.0, offset: 2.0, clipped: false)
            )

        case .parkBenchLeaves:
            return Self(
                zones: [
                    .init(cx: 0.545, cy: 0.275, rx: 0.175, ry: 0.155, ampX: 0.0065, ampY: 0.0072, speed: 0.86, phase: 0.0, pinAxis: 4, pinA: 0.340, pinB: 0.500),
                    .init(cx: 0.410, cy: 0.685, rx: 0.022, ry: 0.028, ampX: 0.0042, ampY: 0.0012, speed: 1.05, phase: 0.9, pinAxis: 2, pinA: 0.655, pinB: 0.688)
                ],
                fallingLeaves: .init(
                    sprites: ["sprite_leaf_4", "sprite_leaf_1", "sprite_leaf_2", "sprite_leaf_3"],
                    x0: 0.47, x1: 0.68, y0: 0.36, y1: 0.77, count: 5, driftX: 0.030, scale: 0.88
                )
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

        // 1. Native graphite cloud sprites drifting across the sky
        for cl in spriteClouds {
            guard let symbol = ctx.resolveSymbol(id: cl.sprite) else { continue }
            ctx.drawLayer { layer in
                if cl.clipped, let clip { layer.clip(to: clipPath(clip)) }
                let u = (t * cl.speed + cl.phase).truncatingRemainder(dividingBy: 1.0)
                let cx = (cl.xMin + u * (cl.xMax - cl.xMin)) * w
                let cy = cl.y * h + sin(t * 0.45) * 1.4 * scaleFactor
                let fade = min(min(u / 0.16, (1.0 - u) / 0.16), 1.0)
                layer.opacity = fade
                layer.translateBy(x: cx, y: cy)
                if abs(cl.scale - 1.0) > 0.001 {
                    layer.scaleBy(x: cl.scale, y: cl.scale)
                }
                layer.draw(symbol, at: .zero, anchor: .center)
            }
        }

        // 2. Native graphite distant bird sprites gliding softly
        for bg in spriteBirds {
            guard let symbol = ctx.resolveSymbol(id: bg.sprite) else { continue }
            ctx.drawLayer { layer in
                if bg.clipped, let clip { layer.clip(to: clipPath(clip)) }
                let u = (t * bg.speed + bg.phase).truncatingRemainder(dividingBy: 1.0)
                let cx = (bg.xMax - u * (bg.xMax - bg.xMin)) * w
                let cy = bg.y * h + sin(t * 1.3 + bg.phase * 4.0) * 2.6 * scaleFactor
                let fade = min(min(u / 0.16, (1.0 - u) / 0.16), 1.0)
                let wingBreath = 0.88 + 0.12 * sin(t * 3.2)
                layer.opacity = fade
                layer.translateBy(x: cx, y: cy)
                layer.scaleBy(x: bg.scale, y: bg.scale * wingBreath)
                layer.draw(symbol, at: .zero, anchor: .center)
            }
        }

        // 3. Water / sea glints
        if let sg = seaGlints {
            ctx.drawLayer { layer in
                if let clip { layer.clip(to: clipPath(clip)) }
                for i in 0..<6 {
                    let u = (t * 0.11 + Double(i) * 0.17).truncatingRemainder(dividingBy: 1.0)
                    let x = (sg.x1 - u * (sg.x1 - sg.x0)) * w
                    let y = (sg.y0 + (Double(i) * 0.23).truncatingRemainder(dividingBy: 1.0) * (sg.y1 - sg.y0)) * h
                    let alpha = sin(u * .pi) * 0.32
                    var p = Path()
                    p.move(to: CGPoint(x: x - 8.0 * scaleFactor, y: y))
                    p.addLine(to: CGPoint(x: x + 8.0 * scaleFactor, y: y))
                    layer.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 0.78, lineCap: .round))
                }
            }
        }

        // 4. Ultra-delicate whisper steam wisps (only on the 2 coffee scenes, soft tapered ends)
        for st in steam {
            for i in 0..<st.count {
                let phase = (t * 0.26 + Double(i) / Double(st.count)).truncatingRemainder(dividingBy: 1.0)
                let alpha = sin(phase * .pi) * 0.26
                let bx = (st.u + (Double(i) - Double(st.count - 1) / 2.0) * 0.011) * w
                let by = st.v * h - phase * (st.height * scaleFactor * 0.72)
                let topY = by - st.height * scaleFactor
                var p = Path()
                for k in 0...12 {
                    let f = Double(k) / 12.0
                    let x = bx + sin(f * 4.8 + t * 1.6 + Double(i) * 2.4) * st.amp * scaleFactor
                    let y = by - f * st.height * scaleFactor
                    if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(
                    p,
                    with: .linearGradient(
                        Gradient(colors: [ink.opacity(0.0), ink.opacity(alpha), ink.opacity(0.0)]),
                        startPoint: CGPoint(x: bx, y: by),
                        endPoint: CGPoint(x: bx, y: topY)
                    ),
                    style: StrokeStyle(lineWidth: 0.70, lineCap: .round)
                )
            }
        }

        // 5. Gentle chimney smoke ribbon (softly dissolved at top and bottom)
        if let sm = smokeOrigin {
            for r in 0..<2 {
                let phase = (t * 0.19 + Double(r) * 0.5).truncatingRemainder(dividingBy: 1.0)
                let alpha = sin(phase * .pi) * 0.38
                let sx = sm.u * w
                let sy = sm.v * h
                var p = Path()
                for k in 0...22 {
                    let f = Double(k) / 22.0
                    let rise = phase * 0.26 + f * 0.74
                    let x = sx + rise * 26 * scaleFactor + sin(rise * 7.8 - t * 1.5 + Double(r) * 2.4) * (3.5 + rise * 11) * scaleFactor
                    let y = sy - rise * (h * 0.30)
                    if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(
                    p,
                    with: .linearGradient(
                        Gradient(colors: [ink.opacity(0.0), ink.opacity(alpha), ink.opacity(0.0)]),
                        startPoint: CGPoint(x: sx, y: sy),
                        endPoint: CGPoint(x: sx + 26 * scaleFactor, y: sy - h * 0.30)
                    ),
                    style: StrokeStyle(lineWidth: 0.82, lineCap: .round)
                )
            }
        }

        // 6. Hand-drawn broken graphite water ripple arcs (no geometric closed ovals)
        for rp in ripples {
            let u = (t * 0.24 + rp.phase).truncatingRemainder(dividingBy: 1.0)
            let alpha = sin(u * .pi) * 0.34
            let cx = rp.u * w
            let cy = rp.v * h
            let rx = (11 + u * 34) * rp.scale * scaleFactor
            let ry = (2.1 + u * 5.0) * rp.scale * scaleFactor
            let segments: [(Double, Double, Double)] = [
                (-0.35, 0.55, 1.00),
                (1.15, 2.05, 0.96),
                (2.75, 3.65, 1.02),
                (4.35, 5.25, 0.97)
            ]
            for (a0, a1, rScale) in segments {
                var arc = Path()
                for step in 0...8 {
                    let frac = Double(step) / 8.0
                    let a = a0 + frac * (a1 - a0)
                    let pt = CGPoint(x: cx + cos(a) * rx * rScale, y: cy + sin(a) * ry * rScale)
                    if step == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
                }
                ctx.stroke(arc, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 0.72, lineCap: .round))
            }
        }

        // 7. Cozy cafe rain
        if let rn = rain {
            ctx.drawLayer { layer in
                let rect = CGRect(x: rn.x0 * w, y: rn.y0 * h, width: (rn.x1 - rn.x0) * w, height: (rn.y1 - rn.y0) * h)
                layer.clip(to: Path(rect))
                for i in 0..<rn.count {
                    let dur = 2.6 + Double(i % 4) * 0.45
                    let u = ((t + Double(i) * 0.67).truncatingRemainder(dividingBy: dur)) / dur
                    let alpha = sin(u * .pi) * 0.48
                    let startX = rn.x0 + 0.04 + (Double(i) * 0.137).truncatingRemainder(dividingBy: 1.0) * (rn.x1 - rn.x0 + 0.06)
                    let x = startX * w - u * 44 * scaleFactor
                    let y = (rn.y0 - 0.04) * h + u * ((rn.y1 - rn.y0 + 0.08) * h)
                    let len = (14 + Double(i % 3) * 6) * scaleFactor
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x - len * 0.42, y: y + len))
                    layer.stroke(p, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: i % 3 == 0 ? 0.90 : 0.74, lineCap: .round))
                }
            }
        }

        // 8. Live writing draft lines on laptop screen
        if let dl = draftLines {
            let widths = [0.46, 0.94, 0.80, 0.64, 0.72]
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
                    ctx.stroke(p, with: .color(ink.opacity(0.62 * fadeAll)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
                    curX = x1 + 3.5 * scaleFactor
                    curY = y
                }
            }
            let curOp = (0.2 + 0.68 * (0.5 + 0.5 * sin(t * 3.8))) * fadeAll
            var cp = Path()
            cp.move(to: CGPoint(x: curX, y: curY - 4 * scaleFactor))
            cp.addLine(to: CGPoint(x: curX, y: curY + 4 * scaleFactor))
            ctx.stroke(cp, with: .color(ink.opacity(curOp)), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
        }

        // 9. Soft twinkling starlight glow (no rigid geometric crosses)
        for st in stars {
            let pulse = 0.5 + 0.5 * sin(t * st.speed + st.phase)
            let sx = st.u * w
            let sy = st.v * h
            let haloR = st.size * scaleFactor * (0.75 + 0.55 * pulse)
            let haloAlpha = 0.10 + 0.24 * pulse
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - haloR, y: sy - haloR, width: haloR * 2, height: haloR * 2)),
                with: .radialGradient(
                    Gradient(colors: [ink.opacity(haloAlpha), ink.opacity(0.0)]),
                    center: CGPoint(x: sx, y: sy),
                    startRadius: 0,
                    endRadius: haloR
                )
            )
            let coreR = (0.85 + 0.55 * pulse) * scaleFactor
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - coreR, y: sy - coreR, width: coreR * 2, height: coreR * 2)),
                with: .color(ink.opacity(0.22 + 0.48 * pulse))
            )
            let rayLen = st.size * scaleFactor * (0.65 + 0.65 * pulse)
            let rayAlpha = 0.14 + 0.34 * pulse
            for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
                var ray = Path()
                let endPt = CGPoint(x: sx + dx * rayLen, y: sy + dy * rayLen)
                ray.move(to: CGPoint(x: sx, y: sy))
                ray.addLine(to: endPt)
                ctx.stroke(
                    ray,
                    with: .linearGradient(
                        Gradient(colors: [ink.opacity(rayAlpha), ink.opacity(0.0)]),
                        startPoint: CGPoint(x: sx, y: sy),
                        endPoint: endPt
                    ),
                    style: StrokeStyle(lineWidth: 0.62, lineCap: .round)
                )
            }
        }

        // 10. Warm breathing lamp light cone
        if let lc = lampCone {
            let glow = 0.10 + 0.22 * (0.5 + 0.5 * sin(t * 1.15))
            let lx = lc.u * w
            let ly = lc.v * h
            for k in [-1.0, -0.35, 0.35, 1.0] {
                var p = Path()
                p.move(to: CGPoint(x: lx + k * lc.spread * 0.24 * scaleFactor, y: ly))
                p.addLine(to: CGPoint(x: lx + lc.tiltX * w + k * lc.spread * scaleFactor, y: ly + lc.len * scaleFactor))
                ctx.stroke(p, with: .color(ink.opacity(glow)), style: StrokeStyle(lineWidth: 0.78, lineCap: .round, dash: [4, 4]))
            }
        }

        // 11. Softly drifting dust motes / woodland fireflies
        if let dm = dustMotes {
            for i in 0..<dm.count {
                let fi = Double(i)
                let baseU = dm.x0 + ((fi * 0.37 + dm.seed * 0.19).truncatingRemainder(dividingBy: 1.0)) * (dm.x1 - dm.x0)
                let baseV = dm.y0 + ((fi * 0.53 + dm.seed * 0.31).truncatingRemainder(dividingBy: 1.0)) * (dm.y1 - dm.y0)
                let dx = sin(t * (0.65 + fi * 0.11) + fi * 1.9 + dm.seed) * 9.0 * scaleFactor
                let dy = cos(t * (0.52 + fi * 0.09) + fi * 2.7 + dm.seed) * 7.0 * scaleFactor
                let pulse = 0.5 + 0.5 * sin(t * (1.1 + fi * 0.23) + fi * 2.1)
                let r = (1.15 + 0.75 * pulse) * scaleFactor
                let rect = CGRect(x: baseU * w + dx - r, y: baseV * h + dy - r, width: r * 2, height: r * 2)
                ctx.fill(Path(ellipseIn: rect), with: .color(ink.opacity(0.14 + 0.36 * pulse)))
            }
        }

        // 12. Native carved graphite autumn leaf sprites drifting and gently tumbling
        if let fl = fallingLeaves, !fl.sprites.isEmpty {
            for i in 0..<fl.count {
                let spriteName = fl.sprites[i % fl.sprites.count]
                guard let symbol = ctx.resolveSymbol(id: spriteName) else { continue }
                let fi = Double(i)
                let dur = 5.6 + Double(i % 3) * 1.15
                let u = ((t + fi * 1.43).truncatingRemainder(dividingBy: dur)) / dur
                let fade = min(min(u / 0.16, (1.0 - u) / 0.22), 1.0)
                let startU = fl.x0 + ((fi * 0.29 + 0.10).truncatingRemainder(dividingBy: 1.0)) * (fl.x1 - fl.x0)
                let sway = sin(u * .pi * 2.4 + fi * 1.7) * 14.0 * scaleFactor
                let cx = (startU + u * fl.driftX) * w + sway
                let cy = (fl.y0 + u * (fl.y1 - fl.y0)) * h
                let angle = sin(u * .pi * 2.4 + fi * 1.7) * 0.55 + Double(i % 2 == 0 ? 1 : -1) * 0.18
                let flutter = 0.76 + 0.24 * cos(u * .pi * 3.0 + fi * 2.1)
                ctx.drawLayer { layer in
                    layer.opacity = fade
                    layer.translateBy(x: cx, y: cy)
                    layer.rotate(by: .radians(angle))
                    layer.scaleBy(x: fl.scale * flutter, y: fl.scale)
                    layer.draw(symbol, at: .zero, anchor: .center)
                }
            }
        }

        // 13. Subtle rotating specular sheen on the spinning vinyl platter
        if let vs = vinylSpin {
            let cx = vs.u * w
            let cy = vs.v * h
            let rx = vs.rx * w
            let ry = vs.ry * h
            for arcIdx in 0..<2 {
                let baseAngle = t * 1.35 + Double(arcIdx) * .pi
                let radiusScale = arcIdx == 0 ? 0.72 : 0.48
                var arc = Path()
                for step in 0...14 {
                    let frac = Double(step) / 14.0
                    let a = baseAngle + frac * 0.62
                    let pt = CGPoint(x: cx + cos(a) * rx * radiusScale, y: cy + sin(a) * ry * radiusScale)
                    if step == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
                }
                let shimmer = 0.24 + 0.16 * (0.5 + 0.5 * sin(baseAngle * 2.0))
                ctx.stroke(arc, with: .color(ink.opacity(shimmer)), style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
            }
            let dotA = t * 1.35 + 0.8
            let dr = 1.3 * scaleFactor
            let dotRect = CGRect(
                x: cx + cos(dotA) * rx * 0.86 - dr,
                y: cy + sin(dotA) * ry * 0.86 - dr,
                width: dr * 2,
                height: dr * 2
            )
            ctx.fill(Path(ellipseIn: dotRect), with: .color(ink.opacity(0.36)))
        }

        // 14. Slow sweeping translucent lighthouse light beam
        if let lb = lighthouseBeam {
            let ox = lb.u * w
            let oy = lb.v * h
            let sweep = sin(t * 0.55)
            let centerAngle = -0.06 + sweep * 0.24
            let len = lb.length * scaleFactor
            let beamAlpha = 0.08 + 0.10 * (1.0 - abs(sweep) * 0.5)

            var cone = Path()
            cone.move(to: CGPoint(x: ox, y: oy))
            cone.addLine(to: CGPoint(x: ox + cos(centerAngle - lb.halfAngle) * len, y: oy + sin(centerAngle - lb.halfAngle) * len))
            cone.addLine(to: CGPoint(x: ox + cos(centerAngle + lb.halfAngle) * len, y: oy + sin(centerAngle + lb.halfAngle) * len))
            cone.closeSubpath()
            ctx.fill(
                cone,
                with: .linearGradient(
                    Gradient(colors: [ink.opacity(beamAlpha), ink.opacity(0.0)]),
                    startPoint: CGPoint(x: ox, y: oy),
                    endPoint: CGPoint(x: ox + cos(centerAngle) * len, y: oy + sin(centerAngle) * len)
                )
            )

            for sign in [-1.0, 1.0] {
                var ray = Path()
                let a = centerAngle + sign * lb.halfAngle * 0.82
                ray.move(to: CGPoint(x: ox + cos(a) * 8 * scaleFactor, y: oy + sin(a) * 8 * scaleFactor))
                ray.addLine(to: CGPoint(x: ox + cos(a) * len * 0.72, y: oy + sin(a) * len * 0.72))
                ctx.stroke(ray, with: .color(ink.opacity(beamAlpha * 1.4)), style: StrokeStyle(lineWidth: 0.70, lineCap: .round, dash: [4, 5]))
            }
            let lr = 5.5 * scaleFactor * (0.9 + 0.2 * (0.5 + 0.5 * sin(t * 1.1)))
            ctx.fill(Path(ellipseIn: CGRect(x: ox - lr, y: oy - lr, width: lr * 2, height: lr * 2)), with: .color(ink.opacity(0.16)))
        }

        // 15. Rare delicate shooting star
        if let ss = shootingStar {
            let phase = (t + ss.offset).truncatingRemainder(dividingBy: ss.period)
            let activeDur = 1.25
            if phase < activeDur {
                ctx.drawLayer { layer in
                    if ss.clipped, let clip { layer.clip(to: clipPath(clip)) }
                    let u = phase / activeDur
                    let fade = sin(u * .pi)
                    let hx = (ss.x0 + u * (ss.x1 - ss.x0)) * w
                    let hy = (ss.y0 + u * (ss.y1 - ss.y0)) * h
                    let tailFrac = max(0.0, u - 0.24)
                    let tx = (ss.x0 + tailFrac * (ss.x1 - ss.x0)) * w
                    let ty = (ss.y0 + tailFrac * (ss.y1 - ss.y0)) * h
                    var streak = Path()
                    streak.move(to: CGPoint(x: tx, y: ty))
                    streak.addLine(to: CGPoint(x: hx, y: hy))
                    layer.stroke(
                        streak,
                        with: .linearGradient(
                            Gradient(colors: [ink.opacity(0.0), ink.opacity(0.62 * fade)]),
                            startPoint: CGPoint(x: tx, y: ty),
                            endPoint: CGPoint(x: hx, y: hy)
                        ),
                        style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                    )
                    let hr = 1.45 * scaleFactor
                    layer.fill(Path(ellipseIn: CGRect(x: hx - hr, y: hy - hr, width: hr * 2, height: hr * 2)), with: .color(ink.opacity(0.70 * fade)))
                }
            }
        }

        // 16. Soft breathing lantern / streetlamp halo glow
        for hg in haloGlows {
            let pulse = 0.5 + 0.5 * sin(t * hg.speed + hg.phase)
            let cx = hg.u * w
            let cy = hg.v * h
            let r = hg.radius * scaleFactor * (0.88 + 0.22 * pulse)
            let alpha = 0.09 + 0.11 * pulse
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(colors: [ink.opacity(alpha), ink.opacity(0.0)]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endRadius: r
                )
            )
            let ringR = r * 0.72
            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - ringR, y: cy - ringR, width: ringR * 2, height: ringR * 2)),
                with: .color(ink.opacity(alpha * 1.1)),
                style: StrokeStyle(lineWidth: 0.70, dash: [3, 4])
            )
        }

        // 17. Native graphite butterfly sprite fluttering gently above the hammock
        if let bf = butterfly, let symbol = ctx.resolveSymbol(id: bf.sprite) {
            let bx = (bf.u + sin(t * 0.55) * bf.ampX) * w
            let by = (bf.v + sin(t * 1.10) * bf.ampY) * h
            let wingFlap = 0.62 + 0.38 * abs(sin(t * 3.8))
            let bank = cos(t * 0.55) * 0.16
            ctx.drawLayer { layer in
                layer.translateBy(x: bx, y: by)
                layer.rotate(by: .radians(bank))
                layer.scaleBy(x: wingFlap, y: 1.0)
                layer.draw(symbol, at: .zero, anchor: .center)
            }
        }
    }
}
