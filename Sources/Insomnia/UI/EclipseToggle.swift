import SwiftUI

/// The light and dark switch in the Dock window's sidebar, after Sergi Zal's
/// "dark / light toggle": a moon rolls across the track and eclipses the sun.
/// Light is the moon resting beside the sun; dark is totality, a black moon
/// inside its corona with stars around it.
///
/// Everything is drawn from two numbers SwiftUI animates: `progress`, where the
/// moon is (0 light, 1 dark), and `day`, how much daylight there is (1 light,
/// 0 dark), which keeps rising after the moon has parked. Nothing runs between
/// changes, so a settled switch costs no CPU.
struct EclipseToggle: View {
    let isDark: Bool
    var prepare: () -> Void = {}
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            // The moon goes all the way; it leans again on the next visit.
            withAnimation(EclipseMotion.slide) { hovering = false }
            action()
        } label: {
            face
                .frame(width: EclipseGeometry.size.width, height: EclipseGeometry.size.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { prepare() }
            withAnimation(EclipseMotion.peek) { hovering = inside }
        }
        .accessibilityRepresentation {
            Toggle("Dark appearance", isOn: Binding(get: { isDark }, set: { _ in action() }))
        }
    }

    @ViewBuilder private var face: some View {
        if reduceMotion {
            // Reduce Motion: the two resting faces crossfade, nothing slides.
            EclipseFace(progress: isDark ? 1 : 0, day: isDark ? 0 : 1)
                .id(isDark)
                .transition(.opacity)
                .animation(Motion.reduced, value: isDark)
        } else {
            EclipseRoll(progress: EclipseGeometry.progress(isDark: isDark, hovering: hovering), isDark: isDark)
                .animation(EclipseMotion.slide, value: isDark)
        }
    }
}

enum EclipseMotion {
    /// The roll from one side to the other. No bounce: past the far end the
    /// moon would uncover the sun again.
    static let slideDuration: TimeInterval = 0.65
    static let slide: Animation = .smooth(duration: slideDuration)

    /// Where `slide` has the moon after `seconds`, for a change made by a
    /// click, which finds it leaning. `smooth` is a critically damped spring.
    static func slid(toDark: Bool, after seconds: TimeInterval) -> Double {
        let turns = 2 * .pi / slideDuration * max(seconds, 0)
        let left = (1 + turns) * exp(-turns)
        return toDark ? 1 - (1 - EclipseGeometry.lightPeek) * left : (1 - EclipseGeometry.darkPeek) * left
    }

    /// The moon leaning toward the other side under the pointer.
    static let peek: Animation = .spring(response: 0.45, dampingFraction: 0.68)
    /// Night falls as the sun is covered; morning comes a little slower. The
    /// window's old look fades out on the same curve.
    static func daylight(toDark: Bool) -> Animation {
        toDark ? .easeInOut(duration: 0.5).delay(0.1) : .easeInOut(duration: 0.6)
    }
    static func sparksDuration(toDark: Bool) -> TimeInterval { toDark ? 2.8 : 1.4 }
}

enum EclipseGeometry {
    static let size = CGSize(width: 112, height: 53)
    static let moonRadius = size.height * 0.885 / 2
    static let sunRadius = size.height * 0.835 / 2
    static let sunCenter = CGPoint(x: size.width - size.height / 2, y: size.height / 2)
    static let travel = size.width - size.height
    /// How far the moon leans on hover, from either end.
    static let lightPeek = 0.24
    static let darkPeek = 0.17

    static func progress(isDark: Bool, hovering: Bool) -> Double {
        isDark ? (hovering ? 1 - darkPeek : 1) : (hovering ? lightPeek : 0)
    }

    static func moonCenter(_ progress: Double) -> CGPoint {
        CGPoint(x: size.height / 2 + travel * progress, y: size.height / 2)
    }

    /// Centre to centre, in moon radii: 0 at totality.
    static func separation(_ progress: Double) -> Double {
        Double(sunCenter.x - moonCenter(progress).x) / Double(moonRadius)
    }

    /// How hot the sun looks, 0 ember to 1 full day.
    static func warmth(separation: Double, day: Double) -> Double {
        0.8 * day + 0.2 * smoothstep(0, 0.62, separation)
    }

    static func smoothstep(_ low: Double, _ high: Double, _ x: Double) -> Double {
        let t = min(max((x - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - Colour

/// Linear blends between a few sRGB stops, for colours that follow `progress`.
struct EclipseRamp {
    typealias Stop = (at: Double, rgb: SIMD3<Double>)
    let stops: [Stop]

    init(stops: [Stop]) { self.stops = stops }

    init(bytes: [(at: Double, red: Double, green: Double, blue: Double)]) {
        stops = bytes.map { ($0.at, SIMD3($0.red, $0.green, $0.blue) / 255) }
    }

    func rgb(_ x: Double) -> SIMD3<Double> {
        guard let first = stops.first, let last = stops.last else { return .zero }
        if x <= first.at { return first.rgb }
        for (a, b) in zip(stops, stops.dropFirst()) where x <= b.at {
            return a.rgb + (b.rgb - a.rgb) * ((x - a.at) / (b.at - a.at))
        }
        return last.rgb
    }

    func color(_ x: Double, opacity: Double = 1) -> Color {
        let c = rgb(x)
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: opacity)
    }

    /// The sun by warmth: an ember sliver, then amber, then pale yellow.
    static let sunCore = EclipseRamp(bytes: [
        (0, 161, 76, 34), (0.1, 200, 118, 60), (0.2, 236, 170, 92), (0.25, 242, 188, 105), (0.38, 251, 216, 126),
        (0.49, 254, 227, 146), (0.58, 255, 239, 164), (0.76, 255, 242, 195), (0.92, 255, 255, 219), (1, 255, 255, 241),
    ])
    static let sunRim = EclipseRamp(bytes: [
        (0, 150, 64, 28), (0.2, 209, 126, 62), (0.25, 240, 159, 85), (0.38, 249, 184, 96),
        (0.58, 255, 211, 133), (0.76, 251, 216, 153), (0.92, 252, 237, 168), (1, 253, 248, 172),
    ])
    static let glow = EclipseRamp(bytes: [
        (0, 120, 50, 20), (0.25, 200, 130, 75), (0.5, 245, 195, 150), (0.76, 250, 215, 185), (1, 255, 249, 231),
    ])
    /// The track floor by daylight: night, dusk blue, then paper.
    static let track = EclipseRamp(bytes: [
        (0, 12, 14, 18), (0.22, 42, 46, 64), (0.36, 62, 68, 90), (0.48, 84, 92, 120),
        (0.7, 132, 142, 168), (0.9, 196, 200, 212), (1, 226, 226, 224),
    ])
    /// The light falling on the moon's near side, by daylight.
    static let moonAmbient = EclipseRamp(bytes: [
        (0, 27, 28, 34), (0.22, 44, 47, 65), (0.48, 78, 83, 108), (0.7, 128, 139, 166),
        (0.9, 176, 179, 188), (1, 206, 206, 203),
    ])
    /// A spark by age: gold at the sun, then pink, violet and blue.
    static let spark = EclipseRamp(stops: [
        (0.0, [1.0, 0.88, 0.55]), (0.22, [1.0, 0.66, 0.34]),
        (0.45, [0.95, 0.42, 0.40]), (0.65, [0.78, 0.38, 0.66]),
        (0.85, [0.50, 0.42, 0.86]), (1.0, [0.42, 0.50, 0.92]),
    ])
}

// MARK: - Face

/// Carries the moon's place each frame and lets the daylight in
/// `EclipseFace` run on its own, slower curve.
struct EclipseRoll: View, Animatable {
    var progress: Double
    let isDark: Bool

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        EclipseFace(progress: progress, day: isDark ? 0 : 1)
            .animation(EclipseMotion.daylight(toDark: isDark), value: isDark)
    }
}

struct EclipseFace: View, Animatable {
    let progress: Double
    var day: Double
    @Environment(\.displayScale) private var displayScale

    nonisolated var animatableData: Double {
        get { day }
        set { day = newValue }
    }

    /// Room around the track for the glow and the stars.
    static let bleed = CGSize(width: 54, height: 50)

    var body: some View {
        let size = EclipseGeometry.size
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay {
                Canvas { context, _ in
                    context.translateBy(x: Self.bleed.width, y: Self.bleed.height)
                    draw(in: &context)
                }
                .frame(width: size.width + Self.bleed.width * 2, height: size.height + Self.bleed.height * 2)
                .allowsHitTesting(false)
            }
    }

    private func draw(in context: inout GraphicsContext) {
        typealias G = EclipseGeometry
        let separation = abs(G.separation(progress))
        let night = 1 - day
        let warmth = G.warmth(separation: separation, day: day)
        let shown = G.smoothstep(0, 0.55, separation)
        let moon = G.moonCenter(progress)
        let bounds = CGRect(origin: .zero, size: G.size)
        let capsule = Path(roundedRect: bounds, cornerRadius: bounds.height / 2, style: .circular)
        let left = CGPoint(x: 0, y: 0), right = CGPoint(x: bounds.maxX, y: 0)

        drawStars(in: &context, opacity: G.smoothstep(0.6, 1, night))
        // The sun's light on the panel around the track.
        drawGlow(in: &context, warmth: warmth, radius: 74, opacity: shown * (0.62 + 0.3 * day))
        // The outer lip of the recess, lit from the sun's end.
        let lip = EclipseRamp.glow.color(min(warmth + 0.12, 1), opacity: shown * 0.75)
        context.drawLayer { edge in
            edge.addFilter(.blur(radius: 0.5))
            edge.stroke(Path(roundedRect: bounds.insetBy(dx: -0.7, dy: -0.7), cornerRadius: bounds.height / 2 + 0.7, style: .circular),
                        with: .linearGradient(Gradient(stops: [
                            .init(color: .white.opacity(0.10 * day + 0.02), location: 0.1),
                            .init(color: lip.opacity(0.35), location: 0.5),
                            .init(color: lip, location: 0.95),
                        ]), startPoint: left, endPoint: right), lineWidth: 1.5)
        }

        context.drawLayer { track in
            track.clip(to: capsule)
            track.fill(capsule, with: .color(EclipseRamp.track.color(day)))
            drawGlow(in: &track, warmth: warmth, radius: 100, opacity: shown * (0.6 + 0.4 * day))
            // The recess: a soft shadow under the upper left edge that the
            // sun washes out toward its own end.
            track.drawLayer { shade in
                shade.addFilter(.blur(radius: 1.5))
                let brown = Color(.sRGB, red: 0.42, green: 0.26, blue: 0.08)
                shade.fill(Self.recess(bounds, dx: 1.7, dy: 2.5), with: .linearGradient(Gradient(stops: [
                    .init(color: .black.opacity(0.42 * day + 0.34 * night), location: 0),
                    .init(color: .black.opacity(0.36 * day + 0.34 * night), location: 0.2),
                    .init(color: brown.opacity(0.27 * day), location: 0.5),
                    .init(color: brown.opacity(0), location: 0.85),
                ]), startPoint: left, endPoint: right), style: FillStyle(eoFill: true))
                shade.fill(Self.recess(bounds, dx: 1.7, dy: 2.5), with: .color(.black.opacity(0.30 * night * (1 - 0.6 * shown))),
                           style: FillStyle(eoFill: true))
            }
            // Its lower edge faces the light.
            track.drawLayer { shine in
                shine.addFilter(.blur(radius: 1.2))
                shine.fill(Self.recess(bounds, dx: -1.0, dy: -2.6), with: .linearGradient(Gradient(stops: [
                    .init(color: .white.opacity(0.15 * day), location: 0.1),
                    .init(color: .white.opacity(0.75 * day), location: 0.5),
                    .init(color: .white.opacity(0.95 * day), location: 1),
                ]), startPoint: left, endPoint: right), style: FillStyle(eoFill: true))
            }
            drawSun(in: &track, warmth: warmth, opacity: G.smoothstep(0, 0.05, separation))
        }

        Self.drawCorona(in: &context, at: moon, strength: G.smoothstep(0.22, 0, separation) * night)
        // The moon's own shadow on the floor.
        context.drawLayer { shade in
            shade.clip(to: capsule)
            shade.addFilter(.blur(radius: 2.4))
            shade.fill(Self.circle(CGPoint(x: moon.x + 0.4, y: moon.y + 1.2), G.moonRadius),
                       with: .color(Color(.sRGB, red: 0.16, green: 0.10, blue: 0.04).opacity(0.30 * day)))
        }
        if let image = MoonRenderer.shared.image(progress: progress, day: day, scale: displayScale) {
            context.draw(Image(decorative: image, scale: displayScale),
                         in: Self.circle(moon, G.moonRadius).boundingRect)
        }
    }

    /// Everything outside the track's shape moved by (dx, dy): what is left
    /// inside the track is a crescent along the opposite edge.
    private static func recess(_ bounds: CGRect, dx: CGFloat, dy: CGFloat) -> Path {
        var ring = Path(bounds.insetBy(dx: -14, dy: -14))
        ring.addPath(Path(roundedRect: bounds.offsetBy(dx: dx, dy: dy), cornerRadius: bounds.height / 2, style: .circular))
        return ring
    }

    private func drawGlow(in context: inout GraphicsContext, warmth: Double, radius: CGFloat, opacity: Double) {
        guard opacity > 0.001 else { return }
        let sun = EclipseGeometry.sunCenter
        context.fill(Self.circle(sun, radius), with: .radialGradient(
            Gradient(stops: [
                .init(color: EclipseRamp.glow.color(warmth, opacity: opacity), location: 0),
                .init(color: EclipseRamp.glow.color(warmth, opacity: opacity * 0.70), location: 0.2),
                .init(color: EclipseRamp.glow.color(warmth, opacity: opacity * 0.34), location: 0.5),
                .init(color: EclipseRamp.glow.color(warmth, opacity: opacity * 0.08), location: 0.78),
                .init(color: EclipseRamp.glow.color(warmth, opacity: 0), location: 1),
            ]), center: sun, startRadius: EclipseGeometry.sunRadius, endRadius: radius))
    }

    private func drawSun(in context: inout GraphicsContext, warmth: Double, opacity: Double) {
        guard opacity > 0 else { return }
        let sun = EclipseGeometry.sunCenter
        let radius = EclipseGeometry.sunRadius
        let core = EclipseRamp.sunCore, rim = EclipseRamp.sunRim
        func edge(_ amount: Double) -> Color {
            let c = core.rgb(warmth) + (rim.rgb(warmth) - core.rgb(warmth)) * amount
            return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: opacity)
        }
        context.fill(Self.circle(sun, radius), with: .radialGradient(
            Gradient(stops: [
                .init(color: edge(0), location: 0), .init(color: edge(0.06), location: 0.5),
                .init(color: edge(0.28), location: 0.8), .init(color: edge(0.62), location: 0.93),
                .init(color: edge(1), location: 1),
            ]), center: sun, startRadius: 0, endRadius: radius))
    }

    static func drawCorona(in context: inout GraphicsContext, at center: CGPoint, strength: Double) {
        guard strength > 0.001 else { return }
        let radius = EclipseGeometry.moonRadius
        let light = Color(.sRGB, red: 1, green: 0.97, blue: 0.93)
        // Hollow, so it can also be drawn over the moon.
        context.drawLayer { halo in
            var outside = Path(CGRect(x: center.x - 60, y: center.y - 60, width: 120, height: 120))
            outside.addPath(circle(center, radius - 0.6))
            halo.clip(to: outside, style: FillStyle(eoFill: true))
            halo.fill(circle(center, radius + 16), with: .radialGradient(
                Gradient(stops: [
                    .init(color: light.opacity(0.20 * strength), location: 0),
                    .init(color: light.opacity(0.07 * strength), location: 0.25),
                    .init(color: light.opacity(0.02 * strength), location: 0.6),
                    .init(color: light.opacity(0), location: 1),
                ]), center: center, startRadius: radius, endRadius: radius + 16))
        }
        context.drawLayer { ring in
            ring.addFilter(.blur(radius: 0.5))
            ring.stroke(circle(center, radius + 0.1), with: .color(light.opacity(0.52 * strength)), lineWidth: 1.1)
        }
    }

    private func drawStars(in context: inout GraphicsContext, opacity: Double) {
        guard opacity > 0.001 else { return }
        for star in Self.stars {
            context.fill(Self.circle(star.center, star.radius),
                         with: .color(star.color.opacity(star.brightness * opacity)))
        }
    }

    private struct Star {
        let center: CGPoint
        let radius: CGFloat
        let brightness: Double
        let color: Color
    }

    /// Fixed places around the track, none on it.
    private static let stars: [Star] = {
        var random = EclipseRandom(seed: 41)
        let area = CGRect(origin: .zero, size: EclipseGeometry.size).insetBy(dx: -bleed.width + 4, dy: -bleed.height + 12)
        let keepOut = CGRect(origin: .zero, size: EclipseGeometry.size).insetBy(dx: -4, dy: -4)
        var stars: [Star] = []
        while stars.count < 26 {
            let point = CGPoint(x: random.next(in: area.minX...area.maxX), y: random.next(in: area.minY...area.maxY))
            guard !keepOut.contains(point) else { continue }
            let size = random.next(in: 0...1)
            stars.append(Star(center: point, radius: 0.25 + 0.35 * size * size, brightness: 0.2 + 0.55 * size,
                              color: random.next(in: 0...1) < 0.35 ? Color(.sRGB, red: 0.68, green: 0.80, blue: 1) : .white))
        }
        return stars
    }()

    static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

// MARK: - Sparks

/// The swirl a change throws across the window: out from the sun and cooling
/// from gold to blue when night falls, back in and warming when day returns.
struct EclipseSparks: View, Animatable {
    /// 0 at the click, 1 when the last spark is gone.
    var time: Double
    /// The middle of the sun.
    let origin: CGPoint
    let inward: Bool

    nonisolated var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            guard time > 0, time < 1 else { return }
            let seconds = time * EclipseMotion.sparksDuration(toDark: !inward)
            for (look, line) in lines(seconds: seconds, in: CGRect(origin: .zero, size: size)) {
                context.stroke(line, with: .color(EclipseRamp.spark.color(look.heat, opacity: look.opacity)),
                               style: StrokeStyle(lineWidth: look.width, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// How a spark is drawn, in a few steps of each: sparks that look alike
    /// share one path, which keeps a frame to a few dozen strokes.
    struct Look: Hashable {
        private let heatStep: Int
        private let opacityStep: Int
        private let widthStep: Int

        init(heat: Double, opacity: Double, width: Double) {
            heatStep = Int((min(max(heat, 0), 1) * 12).rounded())
            opacityStep = Int((min(max(opacity, 0), 1) * 4).rounded())
            widthStep = Int((width * 3).rounded())
        }

        var heat: Double { Double(heatStep) / 12 }
        var opacity: Double { Double(opacityStep) / 4 * 0.95 }
        var width: Double { Double(widthStep) / 3 }
        var isVisible: Bool { opacityStep > 0 && widthStep > 0 }
    }

    /// Every spark in sight, by look.
    func lines(seconds: TimeInterval, in window: CGRect) -> [Look: Path] {
        // They pass over the track and behind the moon and the sun.
        let progress = EclipseMotion.slid(toDark: !inward, after: seconds)
        let moon = CGPoint(x: origin.x - EclipseGeometry.travel * (1 - progress), y: origin.y)
        func isHidden(_ point: CGPoint) -> Bool {
            !window.contains(point)
                || hypot(point.x - moon.x, point.y - moon.y) < EclipseGeometry.moonRadius
                || hypot(point.x - origin.x, point.y - origin.y) < EclipseGeometry.sunRadius
        }
        var lines: [Look: Path] = [:]
        for spark in Self.sparks {
            // Out, the burst starts as the moon closes over the sun. In, the
            // same flight runs backward and faster, already spread out at the
            // click, each spark ending as it reaches the sun.
            let age = inward ? spark.lead - 2 * seconds : seconds - Self.burst - spark.delay
            guard age > 0, inward || age < spark.life else { continue }
            let old = min(age / spark.life, 1)
            let opacity = inward
                ? min(seconds / 0.12, 1) * min(age / 0.35, 1)
                : min(age / 0.05, 1) * min((1 - old) / 0.3, 1)
            // Out, all cool together. In, they warm to orange but not to
            // gold, which would vanish on the light window.
            let heat = inward ? max(1 - seconds, 0.36) + spark.tint : age / 1.75 + spark.tint
            let look = Look(heat: heat, opacity: opacity, width: spark.width * (1.1 - 0.35 * old))
            guard look.isVisible else { continue }
            let tip = spark.position(age, from: origin)
            guard !isHidden(tip) else { continue }
            let tail = spark.position(max(age - (inward ? 0.05 : 0.03 + 0.025 * min(age, 1)), 0), from: origin)
            guard !isHidden(tail) else { continue }
            lines[look, default: Path()].move(to: tail)
            lines[look, default: Path()].addLine(to: tip)
        }
        return lines
    }

    /// The square around the sun that holds every spark, so the rest of the
    /// window is not redrawn for them.
    static let side: CGFloat = 460

    /// Seconds from the click to the burst.
    static let burst: TimeInterval = 0.32

    struct Spark {
        /// Seconds from the burst to the last spark's end.
        static let flight: TimeInterval = 2.4
        let angle: Double
        let reach: Double
        let swirl: Double
        let delay: Double
        let life: Double
        let width: Double
        let tint: Double
        /// How far into its flight a returning spark is at the click.
        let lead: Double

        /// Thrown off the rim, then drifting out on a counterclockwise spiral.
        func position(_ age: TimeInterval, from origin: CGPoint) -> CGPoint {
            let thrown = (7 + 0.09 * reach) * (1 - exp(-7 * age))
            let radius = Double(EclipseGeometry.moonRadius) + thrown + 0.9 * reach * age / Self.flight
            let turn = angle - swirl * age
            return CGPoint(x: origin.x + radius * cos(turn), y: origin.y + radius * sin(turn))
        }
    }

    static let sparks: [Spark] = {
        var random = EclipseRandom(seed: 7)
        return (0..<650).map { _ in
            let delay = random.next(in: 0...0.32)
            return Spark(angle: random.next(in: 0...(2 * .pi)), reach: 20 + 160 * pow(random.next(in: 0...1), 0.7),
                         swirl: random.next(in: 0.85...1.25), delay: delay,
                         life: random.next(in: 1.7...(Spark.flight - delay)), width: random.next(in: 0.45...0.95),
                         tint: random.next(in: -0.10...0.10), lead: random.next(in: 1.1...2.7))
        }
    }()
}

/// The blue of dusk or dawn over the whole window, gone before the sparks are.
struct EclipseTwilight: View, Animatable {
    var time: Double

    nonisolated var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    var body: some View {
        let strength = EclipseGeometry.smoothstep(0, 0.14, time) * (1 - EclipseGeometry.smoothstep(0.14, 0.5, time))
        Color(.sRGB, red: 0.33, green: 0.38, blue: 0.62, opacity: 0.30 * strength)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One change in flight, drawn over the window by `ControlCenterView`.
struct EclipseEvent: Identifiable {
    let id = UUID()
    let toDark: Bool
    /// The window as it looked before the change, faded out over the new look.
    let before: NSImage?
}

/// Runs `content` from 0 to 1 once, then calls `done`.
struct EclipseClock<Content: View>: View {
    let duration: TimeInterval
    var done: () -> Void = {}
    @ViewBuilder let content: (Double) -> Content
    @State private var time = 0.0

    var body: some View {
        content(time)
            .onAppear { withAnimation(.linear(duration: duration)) { time = 1 } completion: { done() } }
    }
}

/// The corona flaring as the last of the sun goes, over the switch.
struct EclipseFlare: View, Animatable {
    var time: Double

    nonisolated var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    var body: some View {
        Canvas { context, _ in
            let strength = EclipseGeometry.smoothstep(0.17, 0.23, time) * (1 - EclipseGeometry.smoothstep(0.3, 1, time))
            context.translateBy(x: EclipseFace.bleed.width, y: EclipseFace.bleed.height)
            EclipseFace.drawCorona(in: &context, at: EclipseGeometry.sunCenter, strength: 1.5 * strength)
        }
        .frame(width: EclipseGeometry.size.width + EclipseFace.bleed.width * 2,
               height: EclipseGeometry.size.height + EclipseFace.bleed.height * 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The old look of the window, fading away as dusk or dawn.
struct EclipseDusk: View {
    let image: NSImage
    let toDark: Bool
    @State private var opacity = 1.0

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .opacity(opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { withAnimation(EclipseMotion.daylight(toDark: toDark)) { opacity = 0 } }
    }
}

/// Where the sidebar leaves room for the switch. `ControlCenterView` draws it
/// there from the top layer, above the fading old look.
struct EclipseAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension NSView {
    /// What the view shows right now. `isDraft` draws a quarter of the
    /// pixels or fewer: enough for a picture that is already fading, and
    /// quick enough for a click in the middle of a change.
    func picture(isDraft: Bool = false) -> NSImage? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let rep = isDraft
            ? NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width / 2), pixelsHigh: Int(bounds.height / 2),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            : bitmapImageRepForCachingDisplay(in: bounds)
        guard let rep else { return nil }
        rep.size = bounds.size
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Moon

/// Draws the moon as a lit sphere, so its maria and craters roll with it and
/// the sun's light crosses it as the two close.
@MainActor
final class MoonRenderer {
    static let shared = MoonRenderer()

    private let map = MoonMap()
    private var last: (key: SIMD3<Double>, image: CGImage)?

    func image(progress: Double, day: Double, scale: CGFloat) -> CGImage? {
        let key = SIMD3(progress, day, Double(scale))
        if let last, last.key == key { return last.image }
        guard let image = render(progress: progress, day: day, scale: scale) else { return nil }
        last = (key, image)
        return image
    }

    private func render(progress: Double, day: Double, scale: CGFloat) -> CGImage? {
        typealias G = EclipseGeometry
        let side = max(Int((G.moonRadius * 2 * scale).rounded()), 2)
        // A sliver of sun in the dark blinds: the moon in front of it goes black.
        let separation = G.separation(progress)
        let blinded = 0.85 * G.smoothstep(0, 0.3, abs(separation)) * (1 - G.smoothstep(0, 0.25, day))
        let ambient = EclipseRamp.moonAmbient.rgb(day) * (1 - blinded)
        // Rolling without slipping: the turn is the distance over the radius.
        let roll = -Double(G.travel * progress / G.moonRadius)
        // The sun sits a little behind the moon, so only its near limb is lit.
        // The nearer the two, the further behind, until only the rim is lit.
        let behind = 0.9 + pow(max(2.5 - abs(separation), 0), 1.6)
        let reach = (separation * separation + behind * behind).squareRoot()
        let sunX = separation / reach, sunZ = -behind / reach
        let sun = EclipseRamp.sunCore.rgb(G.warmth(separation: abs(separation), day: day))
        let bright = min(day * 1.4, 1)
        let warm = sun * (1 - bright) + SIMD3(1.0, 0.99, 0.965) * bright
        let sunlight = G.smoothstep(0, 0.6, abs(separation)) * (0.3 + 0.7 * G.smoothstep(0, 0.3, day))

        // Craters need light to show.
        let relief = 0.35 + 0.5 * day

        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let radius = Double(side) / 2
        for row in 0..<side {
            let y = (Double(row) + 0.5 - radius) / radius
            for column in 0..<side {
                let x = (Double(column) + 0.5 - radius) / radius
                let square = x * x + y * y
                let coverage = min(max((1 - square.squareRoot()) * radius + 0.5, 0), 1)
                guard coverage > 0 else { continue }
                let z = max(1 - square, 0).squareRoot()
                var ground = map.sample(x: x, y: y, z: z, roll: roll)
                ground.slopeX *= relief
                ground.slopeY *= relief
                // Bumps tilt the surface toward or away from each light.
                let toSun = x * sunX + z * sunZ - ground.slopeX * 0.4
                let lit = G.smoothstep(-0.05, 0.46, toSun) * sunlight
                let fill = 0.89 + 0.12 * z - 0.04 * y - 0.24 * max(y, 0) + 0.06 * x + (ground.slopeX + ground.slopeY) * 0.55
                let near = ambient * (ground.albedo * max(fill, 0))
                // Brown where the light only grazes, cream where it lands.
                let graze = SIMD3(0.86, 0.76, 0.64) * (1 - lit) + SIMD3(repeating: 1) * lit
                let far = warm * graze * (0.72 + 0.30 * ground.albedo - ground.slopeX * 0.5)
                var color = near + (far - near) * lit
                color = color.clamped(lowerBound: .zero, upperBound: .one) * (coverage * 255)
                let index = (row * side + column) * 4
                pixels[index] = UInt8(color.x)
                pixels[index + 1] = UInt8(color.y)
                pixels[index + 2] = UInt8(color.z)
                pixels[index + 3] = UInt8(coverage * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The moon's surface, made once: brightness, and the slope of the ground
/// east and south, on a longitude by latitude grid.
private struct MoonMap {
    struct Ground {
        var albedo = 0.0
        var slopeX = 0.0
        var slopeY = 0.0
    }

    private static let width = 320
    private static let height = 160
    private let cells: [Ground]

    init() {
        let width = Self.width, height = Self.height
        var random = EclipseRandom(seed: 1969)
        let craters: [(center: SIMD3<Double>, radius: Double)] = (0..<44).map { index in
            let y = random.next(in: -0.92...0.92), turn = random.next(in: 0...(2 * .pi))
            let flat = (1 - y * y).squareRoot()
            let radius = index < 7 ? random.next(in: 0.08...0.13) : random.next(in: 0.025...0.055)
            return ([flat * cos(turn), y, flat * sin(turn)], radius)
        }
        var albedo = [Double](repeating: 0, count: width * height)
        var level = albedo
        for row in 0..<height {
            let latitude = (Double(row) + 0.5) / Double(height) * .pi - .pi / 2
            for column in 0..<width {
                let longitude = Double(column) / Double(width) * 2 * .pi
                let point = SIMD3(cos(latitude) * sin(longitude), sin(latitude), cos(latitude) * cos(longitude))
                let seas = EclipseGeometry.smoothstep(0.45, 0.65, Self.noise(point * 2.6 + 11, octaves: 3))
                let grain = Self.noise(point * 7 + 31, octaves: 3)
                var bright = 0.97 - 0.24 * seas + (grain - 0.5) * 0.10
                var ground = grain * 0.005
                for crater in craters {
                    let offset = point - crater.center
                    let away = (offset * offset).sum().squareRoot() / crater.radius
                    guard away < 1.5 else { continue }
                    let bowl = away < 1 ? away * away - 1 : 0
                    let rim = exp(-pow((away - 1) / 0.2, 2))
                    ground += crater.radius * (0.17 * bowl + 0.10 * rim)
                    bright += 0.07 * rim + 0.05 * bowl
                }
                albedo[row * width + column] = bright
                level[row * width + column] = ground
            }
        }
        let step = 2 * Double.pi / Double(width)
        cells = (0..<(width * height)).map { index in
            let row = index / width, column = index % width
            let latitude = (Double(row) + 0.5) / Double(height) * .pi - .pi / 2
            let east = level[row * width + (column + 1) % width] - level[row * width + (column + width - 1) % width]
            let south = level[min(row + 1, height - 1) * width + column] - level[max(row - 1, 0) * width + column]
            return Ground(albedo: albedo[index], slopeX: east / (2 * step * max(cos(latitude), 0.2)), slopeY: south / (2 * step))
        }
    }

    /// The ground under a point on the visible half, the moon turned by `roll`.
    func sample(x: Double, y: Double, z: Double, roll: Double) -> Ground {
        var turn = (atan2(x, z) + roll) / (2 * .pi)
        turn -= turn.rounded(.down)
        let u = turn * Double(Self.width)
        let v = min(max((asin(min(max(y, -1), 1)) / .pi + 0.5) * Double(Self.height) - 0.5, 0), Double(Self.height - 1))
        let left = Int(u) % Self.width, top = Int(v)
        let right = (left + 1) % Self.width, bottom = min(top + 1, Self.height - 1)
        let fx = u - u.rounded(.down), fy = v - Double(top)
        func mix(_ path: KeyPath<Ground, Double>) -> Double {
            let upper = cells[top * Self.width + left][keyPath: path] * (1 - fx) + cells[top * Self.width + right][keyPath: path] * fx
            let lower = cells[bottom * Self.width + left][keyPath: path] * (1 - fx) + cells[bottom * Self.width + right][keyPath: path] * fx
            return upper * (1 - fy) + lower * fy
        }
        return Ground(albedo: mix(\.albedo), slopeX: mix(\.slopeX), slopeY: mix(\.slopeY))
    }

    /// Smooth value noise in 0...1, summed over octaves.
    private static func noise(_ point: SIMD3<Double>, octaves: Int) -> Double {
        var total = 0.0, weight = 0.5, sum = 0.0, p = point
        for _ in 0..<octaves {
            total += weight * lattice(p)
            sum += weight
            weight *= 0.5
            p *= 2.03
        }
        return total / sum
    }

    private static func lattice(_ p: SIMD3<Double>) -> Double {
        let base = p.rounded(.down)
        let f = p - base
        let s = f * f * (3 - 2 * f)
        let x = Int(base.x), y = Int(base.y), z = Int(base.z)
        func corner(_ i: Int, _ j: Int, _ k: Int) -> Double {
            var h = UInt64(bitPattern: Int64((x + i) &* 374_761_393 &+ (y + j) &* 668_265_263 &+ (z + k) &* 2_147_483_647))
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h ^= h >> 16
            return Double(h & 0xFFFF) / 65535
        }
        func blend(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let near = blend(blend(corner(0, 0, 0), corner(1, 0, 0), s.x), blend(corner(0, 1, 0), corner(1, 1, 0), s.x), s.y)
        let far = blend(blend(corner(0, 0, 1), corner(1, 0, 1), s.x), blend(corner(0, 1, 1), corner(1, 1, 1), s.x), s.y)
        return blend(near, far, s.z)
    }
}

/// SplitMix64: the same moon, stars and sparks on every launch.
struct EclipseRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return range.lowerBound + (range.upperBound - range.lowerBound) * (Double(z >> 11) / Double(1 << 53))
    }
}
