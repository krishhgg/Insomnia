import CoreGraphics
import SwiftUI
import XCTest
@testable import Insomnia

/// The marks, checked on rendered geometry. The app icon: the menu bar's
/// open eye (`EyeMarkGeometry` at progress 1) on the charcoal tile, the pupil
/// on the axis inside the lens, nothing touching the outline, the drawn mark
/// centred on the tile, and the lashes left out only at 16 pixels. The menu
/// bar's eye: shaded shut with lashes below while idle, open with a pupil
/// and lashes above while running, monochrome in both states.
final class BrandingTests: XCTestCase {
    private let grid = CGRect(x: 0, y: 0, width: EyeLensGeometry.designSize, height: EyeLensGeometry.designSize)

    func testThePupilSitsOnTheAxisInsideTheLensAndNothingTouchesTheOutline() {
        let lens = EyeMarkGeometry.lens(in: grid)
        XCTAssertEqual(EyeMarkGeometry.pupilCenter.y, EyeMarkGeometry.axisY, "the pupil is centred on the eye's axis")
        XCTAssertEqual(EyeMarkGeometry.pupilCenter.x, lens.boundingBoxOfPath.midX, accuracy: 0.001, "the pupil is centred between the corners")

        // Rendered at the app icon's smallest size that keeps the lashes:
        // the pupil fills the inside of the lens and the lashes stand
        // outside it, and neither shares a pixel with the outline.
        let size = 96
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let eye = EyeMarkGeometry.lens(in: rect)
        let width = EyeLensGeometry.lineWidth(for: CGFloat(size))
        let outline = Raster(size: size) { ctx in
            ctx.addPath(eye)
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
        let pupil = Raster(size: size) { ctx in
            ctx.addPath(EyeMarkGeometry.pupil(in: rect))
            ctx.fillPath()
        }
        let lashes = Raster(size: size) { ctx in
            ctx.addPath(EyeMarkGeometry.lashes(in: rect, side: .above))
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        var pupilPixels = 0, pupilOnOutline = 0, pupilOutsideEye = 0
        var lashPixels = 0, lashOnOutline = 0, lashInsideEye = 0
        for y in 0..<size {
            for x in 0..<size {
                let centre = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                if pupil.alpha(x, y) > 0.5 {
                    pupilPixels += 1
                    if outline.alpha(x, y) > 0.05 { pupilOnOutline += 1 }
                    if !eye.contains(centre) { pupilOutsideEye += 1 }
                }
                if lashes.alpha(x, y) > 0.5 {
                    lashPixels += 1
                    if outline.alpha(x, y) > 0.05 { lashOnOutline += 1 }
                    if eye.contains(centre) { lashInsideEye += 1 }
                }
            }
        }
        XCTAssertGreaterThan(pupilPixels, size * size / 40, "the pupil is a solid disc, not a dot")
        XCTAssertEqual(pupilOnOutline, 0, "the pupil must not touch the eye outline")
        XCTAssertEqual(pupilOutsideEye, 0, "the pupil must sit inside the eye")
        XCTAssertGreaterThan(lashPixels, 5 * size / 8, "five lashes are drawn")
        XCTAssertEqual(lashOnOutline, 0, "the lashes must not touch the eye outline")
        XCTAssertEqual(lashInsideEye, 0, "the lashes stand outside the eye")
        // Only the outline, the pupil and the lashes: one closed outline, one closed pupil, five open lashes.
        XCTAssertEqual(subpathCount(eye), 1)
        XCTAssertEqual(subpathCount(EyeMarkGeometry.pupil(in: rect)), 1)
        XCTAssertEqual(subpathCount(EyeMarkGeometry.lashes(in: rect, side: .above)), 5)
    }

    /// Pixel for pixel, the icon's ink is the open menu bar eye: the lens,
    /// the five upper lashes and the pupil of `EyeMarkGeometry` at progress
    /// 1, in the icon's mark square, and nothing else (the lid at progress 1
    /// draws nothing, and the lower lashes are absent).
    func testTheIconDrawsTheOpenMenuBarEyeAndNothingElse() throws {
        let pixels = 256
        let icon = try XCTUnwrap(AppIconArtwork.render(pixels: pixels))
        let drawn = IconPixels(icon)
        let scale = CGFloat(pixels) / AppIconArtwork.canvas
        let mark = AppIconArtwork.mark
        let expected = Raster(size: pixels) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            ctx.setLineWidth(EyeLensGeometry.lineWidth(for: mark.width))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(EyeMarkGeometry.lens(in: mark))
            ctx.strokePath()
            ctx.addPath(EyeMarkGeometry.lashes(in: mark, side: .above))
            ctx.strokePath()
            ctx.addPath(EyeMarkGeometry.pupil(in: mark))
            ctx.fillPath()
            ctx.addPath(EyeMarkGeometry.lid(in: mark, progress: 1))
            ctx.fillPath()
        }
        // Half way between the tile and the ink is half coverage, where the
        // expected raster's alpha is also half; a few edge pixels can round
        // either way, nothing more.
        let halfInk = (luminance(BrandPalette.midnight) + luminance(BrandPalette.moonWhite)) / 2
        var ink = 0, mismatches = 0
        for y in 0..<pixels {
            for x in 0..<pixels {
                let isInk = drawn.alpha(x, y) > 0.99 && drawn.luminance(x, y) > halfInk
                if isInk { ink += 1 }
                if isInk != (expected.alpha(x, y) > 0.5) { mismatches += 1 }
            }
        }
        XCTAssertGreaterThan(ink, pixels * pixels / 50, "the mark is drawn")
        XCTAssertLessThanOrEqual(mismatches, pixels * pixels / 2000, "the icon's ink differs from the open eye at \(mismatches) of \(pixels * pixels) pixels")

        // And the lower lashes, the closed eye's, are not there.
        let below = EyeMarkGeometry.lashes(in: mark, side: .below)
        for point in points(of: below) {
            let x = Int(point.x * scale), y = Int(point.y * scale)
            XCTAssertLessThan(drawn.luminance(x, y), 0.3, "no lash below the icon's eye at \(point)")
        }
    }

    /// The 24-unit grid is 76% of the tile and centred across it, and sits
    /// down the tile so that what is drawn is centred rather than the grid:
    /// lower with the lashes (lashes above, lens below), and on the tile's
    /// centre without them (lens and pupil on the axis).
    func testTheMarkKeepsItsShareOfTheTileAndItsInkIsCentredOnIt() {
        let tile = AppIconArtwork.tile
        for (mark, lashes) in [(AppIconArtwork.mark, true), (AppIconArtwork.markWithoutLashes, false)] {
            XCTAssertEqual(mark.width, tile.width * 0.76, accuracy: 0.001)
            XCTAssertEqual(mark.height, mark.width)
            XCTAssertEqual(mark.midX, tile.midX, accuracy: 0.001)
            let inked = AppIconArtwork.inked(in: mark, lashes: lashes)
            XCTAssertEqual(inked.midX, tile.midX, accuracy: 0.01, "lashes \(lashes): the ink is centred across the tile")
            XCTAssertEqual(inked.midY, tile.midY, accuracy: 0.01, "lashes \(lashes): the ink is centred down the tile")
            XCTAssertTrue(tile.insetBy(dx: 40, dy: 40).contains(inked), "lashes \(lashes): the ink stays well inside the tile: \(inked)")
        }
        XCTAssertGreaterThan(AppIconArtwork.mark.midY, tile.midY, "the grid sits low so the lashes do not push the eye up")
        XCTAssertEqual(AppIconArtwork.markWithoutLashes.midY, tile.midY, accuracy: 0.01, "without lashes the eye's axis is the tile's centre line")
        XCTAssertEqual(tile, CGRect(x: 100, y: 100, width: 824, height: 824))
        XCTAssertEqual(AppIconArtwork.cornerShare, 0.2237)
    }

    /// At 16 pixels the icon is the lens and pupil alone, placed on the
    /// tile's centre: pixel for pixel the lash-free drawing, and its ink
    /// balanced about the tile's centre line. The placement worked out for
    /// the lashes would put it about a pixel low.
    func testThe16PixelIconIsTheLashFreeEyeCentredOnTheTile() throws {
        let pixels = 16
        let drawn = IconPixels(try XCTUnwrap(AppIconArtwork.render(pixels: pixels)))
        let scale = CGFloat(pixels) / AppIconArtwork.canvas
        let mark = AppIconArtwork.markWithoutLashes
        let expected = Raster(size: pixels) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            ctx.setLineWidth(max(EyeLensGeometry.lineWidth(for: mark.width), AppIconArtwork.minimumStrokePixels / scale))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(EyeMarkGeometry.lens(in: mark))
            ctx.strokePath()
            ctx.addPath(EyeMarkGeometry.pupil(in: mark))
            ctx.fillPath()
        }
        let tileInk = luminance(BrandPalette.midnight), markInk = luminance(BrandPalette.moonWhite)
        var mismatches = 0
        var weight: CGFloat = 0, weightedY: CGFloat = 0
        for y in 0..<pixels {
            for x in 0..<pixels where drawn.alpha(x, y) > 0.99 {
                let coverage = min(max((drawn.luminance(x, y) - tileInk) / (markInk - tileInk), 0), 1)
                // Coverage against coverage, not each against a half-way
                // threshold: the eye's axis falls on a pixel boundary at
                // this size, so many edge pixels are half covered.
                if abs(coverage - expected.alpha(x, y)) > 0.1 { mismatches += 1 }
                weight += coverage
                weightedY += coverage * (CGFloat(y) + 0.5)
            }
        }
        XCTAssertEqual(mismatches, 0, "the 16px icon differs from the lash-free eye at \(mismatches) pixels")
        XCTAssertGreaterThan(weight, 20, "the eye is drawn at 16 pixels")
        // The pupil's highlight takes a little ink from above the axis,
        // which moves the balance down by a few hundredths of a pixel.
        let centre = AppIconArtwork.tile.midY * scale
        XCTAssertEqual(weightedY / weight, centre, accuracy: 0.25, "the eye's ink is centred down the 16px tile")
    }

    /// The lashes are kept from 32 pixels up, where they still read as five
    /// strokes, and left out at 16, where they were a grey band over a
    /// nine-pixel eye.
    func testTheLashesAreDrawnFrom32PixelsAndLeftOutAt16() throws {
        XCTAssertEqual(AppIconArtwork.lashesFromPixels, 32)
        // Each lash's midpoint, placed where the lashes would go on the eye
        // drawn at that size, which at 16 pixels is still a full pixel clear
        // of the outline's one-pixel floor stroke.
        func midpoints(_ mark: CGRect) -> [CGPoint] {
            let ends = points(of: EyeMarkGeometry.lashes(in: mark, side: .above))
            XCTAssertEqual(ends.count, 10)
            var midpoints: [CGPoint] = []
            for i in stride(from: 0, to: ends.count, by: 2) {
                let a = ends[i], b = ends[i + 1]
                midpoints.append(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
            }
            return midpoints
        }
        /// The brightest of each midpoint's pixel and its two horizontal neighbours.
        func lashLight(_ pixels: Int) throws -> [CGFloat] {
            let px = IconPixels(try XCTUnwrap(AppIconArtwork.render(pixels: pixels)))
            let scale = CGFloat(pixels) / AppIconArtwork.canvas
            let mark = pixels < AppIconArtwork.lashesFromPixels ? AppIconArtwork.markWithoutLashes : AppIconArtwork.mark
            var lights: [CGFloat] = []
            for mid in midpoints(mark) {
                let x = Int(mid.x * scale), y = Int(mid.y * scale)
                var brightest: CGFloat = 0
                for dx in -1...1 { brightest = max(brightest, px.luminance(x + dx, y)) }
                lights.append(brightest)
            }
            return lights
        }
        let at16 = try lashLight(16)
        for light in at16 {
            XCTAssertLessThan(light, 0.45, "no lashes at 16 pixels: \(at16)")
        }
        for pixels in [32, 64, 1024] {
            let lights = try lashLight(pixels)
            for light in lights {
                XCTAssertGreaterThan(light, 0.5, "lashes at \(pixels) pixels: \(lights)")
            }
        }
    }

    private func luminance(_ rgb: BrandPalette.RGB) -> CGFloat {
        0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
    }

    @MainActor
    func testIdleMarkIsAShadedClosedEyeWithLashesBelowInLightAndDark() throws {
        for (scheme, reduceMotion) in product([ColorScheme.light, .dark], [true, false]) {
            let view = EyeMarkView(isRunning: false, reduceMotion: reduceMotion, size: 17)
            let px = try Raster.render(view, scheme: scheme, scale: 2)
            let ink = px.count { $0.alpha > 0.5 }
            XCTAssertGreaterThan(ink, 150, "\(scheme): too little ink for a shaded lens at 17pt")
            XCTAssertLessThan(ink, px.total / 2, "\(scheme): the mark must not flood its frame")

            let probes = Probes(size: 17, scale: 2)
            XCTAssertGreaterThan(px.alpha(probes.outline), 0.5, "\(scheme): outline missing at \(probes.outline)")
            // `.primary` is the system label colour, which is itself only 85% opaque.
            XCTAssertGreaterThan(px.alpha(probes.interior), 0.7, "\(scheme): the closed lens is shaded in at \(probes.interior)")
            XCTAssertGreaterThan(px.alpha(probes.pupil), 0.7, "\(scheme): the shading covers the pupil at \(probes.pupil)")
            XCTAssertGreaterThan(px.alpha(probes.lashBelow), 0.5, "\(scheme): lashes hang below the closed eye at \(probes.lashBelow)")
            XCTAssertLessThan(px.alpha(probes.lashAbove), 0.05, "\(scheme): no lashes above the closed eye at \(probes.lashAbove)")
            let ink0 = px.rgb(probes.interior)
            XCTAssertLessThan(ink0.saturation, 0.1, "\(scheme): the mark is monochrome: \(ink0)")
            switch scheme {
            case .light: XCTAssertLessThan(ink0.luminance, 0.3, "light: ink is dark")
            case .dark: XCTAssertGreaterThan(ink0.luminance, 0.7, "dark: ink is light")
            @unknown default: XCTFail("unexpected scheme")
            }
        }
    }

    @MainActor
    func testRunningMarkIsAnOpenEyeWithAPupilAndLashesAboveAndStaysMonochrome() throws {
        let probes = Probes(size: 17, scale: 2)
        for (scheme, reduceMotion) in product([ColorScheme.light, .dark], [true, false]) {
            let idle = try Raster.render(EyeMarkView(isRunning: false, reduceMotion: reduceMotion), scheme: scheme, scale: 2)
            let active = try Raster.render(EyeMarkView(isRunning: true, reduceMotion: reduceMotion), scheme: scheme, scale: 2)

            XCTAssertLessThan(active.alpha(probes.interior), 0.05, "\(scheme): the open lens is clear between pupil and outline at \(probes.interior)")
            XCTAssertGreaterThan(active.alpha(probes.pupil), 0.7, "\(scheme): pupil missing at \(probes.pupil)")
            XCTAssertGreaterThan(active.alpha(probes.outline), 0.5, "\(scheme): outline missing while running at \(probes.outline)")
            XCTAssertGreaterThan(active.alpha(probes.lashAbove), 0.5, "\(scheme): lashes stand above the open eye at \(probes.lashAbove)")
            XCTAssertLessThan(active.alpha(probes.lashBelow), 0.05, "\(scheme): no lashes below the open eye at \(probes.lashBelow)")
            XCTAssertLessThan(active.count { $0.alpha > 0.5 }, idle.count { $0.alpha > 0.5 }, "\(scheme): opening the eye removes the shading")

            // No tint in either state: the running mark takes the same label colour as the idle one.
            let pupil = active.rgb(probes.pupil)
            let shade = idle.rgb(probes.pupil)
            XCTAssertLessThan(pupil.saturation, 0.1, "\(scheme): running mark is monochrome: \(pupil)")
            XCTAssertLessThan(shade.saturation, 0.1, "\(scheme): idle mark is monochrome: \(shade)")
            XCTAssertEqual(pupil.luminance, shade.luminance, accuracy: 0.05, "\(scheme): both states share one ink")
        }
    }

    func testLashesAreFiveStrokesThatSwapSidesAndThePupilSitsInsideTheLens() {
        let lens = EyeMarkGeometry.lens(in: grid)
        let axisY = grid.midY
        let open = EyeMarkGeometry.lashes(in: grid, side: .above)
        let closed = EyeMarkGeometry.lashes(in: grid, side: .below)
        XCTAssertEqual(subpathCount(open), 5)
        XCTAssertEqual(subpathCount(closed), 5)
        for point in points(of: open) {
            XCTAssertLessThan(point.y, axisY, "open lashes stand above the axis: \(point)")
            XCTAssertFalse(lens.contains(point), "lashes stay outside the lens: \(point)")
        }
        for point in points(of: closed) {
            XCTAssertGreaterThan(point.y, axisY, "closed lashes hang below the axis: \(point)")
            XCTAssertFalse(lens.contains(point), "lashes stay outside the lens: \(point)")
        }
        // Each lash is a plain segment of the designed length.
        XCTAssertEqual(points(of: open).count, 10)
        for pair in stride(from: 0, to: 10, by: 2) {
            let a = points(of: open)[pair], b = points(of: open)[pair + 1]
            XCTAssertEqual(hypot(b.x - a.x, b.y - a.y), EyeMarkGeometry.lashLength, accuracy: 0.01)
        }

        let pupil = EyeMarkGeometry.pupil(in: grid)
        XCTAssertEqual(subpathCount(pupil), 1)
        for point in points(of: pupil) {
            XCTAssertTrue(lens.contains(point), "the pupil sits inside the lens: \(point)")
        }
        // Solid at the centre, open at the highlight.
        XCTAssertTrue(pupil.contains(EyeMarkGeometry.pupilCenter))
        XCTAssertFalse(pupil.contains(EyeMarkGeometry.highlightCenter))

    }

    func testLidShadesTheWholeLensClosedNothingOpenAndLiftsOffThePupilFromTheBottom() {
        let size = 96
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let unit = CGFloat(size) / EyeLensGeometry.designSize
        func raster(_ path: CGPath) -> Raster {
            Raster(size: size) { ctx in
                ctx.addPath(path)
                ctx.fillPath()
            }
        }
        func inked(_ path: CGPath) -> Int { raster(path).count { $0.alpha > 0.5 } }

        let closed = inked(EyeMarkGeometry.lid(in: rect, progress: 0))
        let open = inked(EyeMarkGeometry.lid(in: rect, progress: 1))
        let half = inked(EyeMarkGeometry.lid(in: rect, progress: 0.5))
        XCTAssertEqual(open, 0, "an open lid shades nothing")
        // Pixel for pixel, the closed lid is the filled lens.
        let closedLid = raster(EyeMarkGeometry.lid(in: rect, progress: 0))
        let lens = raster(EyeMarkGeometry.lens(in: rect))
        var mismatches = 0
        for y in 0..<size {
            for x in 0..<size where (closedLid.alpha(x, y) > 0.5) != (lens.alpha(x, y) > 0.5) { mismatches += 1 }
        }
        XCTAssertEqual(mismatches, 0, "a closed lid shades exactly the lens")
        XCTAssertGreaterThan(half, open, "half way, some of the lens is shaded")
        XCTAssertLessThan(half, closed, "half way, some of the lens is clear")
        XCTAssertEqual(subpathCount(EyeMarkGeometry.lid(in: rect, progress: 0.5)), 1)

        // Half way, the pupil's centre column is covered above the axis and clear below it.
        let lid = raster(EyeMarkGeometry.lid(in: rect, progress: 0.5))
        let column = Int(EyeMarkGeometry.pupilCenter.x * unit)
        let axis = Int(EyeMarkGeometry.pupilCenter.y * unit)
        let radius = Int(EyeMarkGeometry.pupilRadius * unit)
        for y in (axis + 1)...(axis + radius) {
            XCTAssertLessThan(lid.alpha(column, y), 0.5, "the lower pupil is uncovered at row \(y)")
        }
        for y in (axis - radius)...(axis - 1) {
            XCTAssertGreaterThan(lid.alpha(column, y), 0.5, "the upper pupil is still shaded at row \(y)")
        }
    }

    func testStrokedLensAndLashesFitInsideTheSeventeenPointFrame() {
        let frame = CGRect(x: 0, y: 0, width: 17, height: 17)
        let width = EyeLensGeometry.lineWidth(for: frame.width)
        let stroked = CGMutablePath()
        for path in [EyeMarkGeometry.lens(in: frame), EyeMarkGeometry.lashes(in: frame, side: .above), EyeMarkGeometry.lashes(in: frame, side: .below)] {
            stroked.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
        }
        let box = stroked.boundingBoxOfPath
        XCTAssertTrue(frame.contains(box), "the view's frame clips the mark: \(box)")
        // Enough headroom that a sub-pixel rasteriser does not clip the caps.
        let headroom = 0.4 * frame.width / EyeLensGeometry.designSize
        XCTAssertGreaterThanOrEqual(box.minY - frame.minY, headroom, "upper lashes too close to the edge: \(box)")
        XCTAssertLessThanOrEqual(box.maxY, frame.maxY - headroom, "lower lashes too close to the edge: \(box)")
    }

    func testPupilStaysClearOfTheOutlineAtSeventeenPoints() {
        let size = 34  // 17 pt @2x
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let outline = Raster(size: size) { ctx in
            ctx.addPath(EyeMarkGeometry.lens(in: rect))
            ctx.setLineWidth(EyeLensGeometry.lineWidth(for: CGFloat(size)))
            ctx.strokePath()
        }
        let fill = Raster(size: size) { ctx in
            ctx.addPath(EyeMarkGeometry.pupil(in: rect))
            ctx.fillPath()
        }
        var pupilPixels = 0
        var overlap = 0
        for y in 0..<size {
            for x in 0..<size where fill.alpha(x, y) > 0.5 {
                pupilPixels += 1
                if outline.alpha(x, y) > 0.05 { overlap += 1 }
            }
        }
        XCTAssertGreaterThan(pupilPixels, size * size / 40, "the pupil is a solid disc, not a dot")
        XCTAssertEqual(overlap, 0, "the pupil must not touch the eye outline")
    }

    // MARK: - The blink

    /// The blink has to be seen: the lid lifts on a long spring and drops on
    /// a slightly shorter, better-damped one; the pupil arrives a beat after
    /// the lid starts and bounces a little, and shrinks straight away on
    /// close. Under Reduce Motion everything is one 0.3 s crossfade.
    @MainActor
    func testTheBlinkRunsOnSeparateLidAndPupilCurvesInEachDirection() {
        XCTAssertEqual(Motion.blink(opening: true, reduceMotion: false), .spring(response: 0.95, dampingFraction: 0.9))
        XCTAssertEqual(Motion.blink(opening: false, reduceMotion: false), .spring(response: 0.8, dampingFraction: 0.95))
        XCTAssertEqual(Motion.blink(opening: true, reduceMotion: false), Motion.blink)
        XCTAssertEqual(Motion.blink(opening: false, reduceMotion: false), Motion.blinkClose)
        XCTAssertGreaterThan(Motion.blinkResponse, Motion.baseResponse)
        XCTAssertGreaterThan(Motion.blinkCloseResponse, Motion.baseResponse)

        XCTAssertEqual(Motion.pupil(opening: true, reduceMotion: false), .spring(response: 0.5, dampingFraction: 0.6).delay(0.2))
        XCTAssertEqual(Motion.pupil(opening: false, reduceMotion: false), .easeOut(duration: 0.4))
        XCTAssertEqual(Motion.pupilOpenDelay, 0.2)
        XCTAssertLessThan(Motion.pupilOpenDelay, Motion.blinkResponse, "the pupil starts while the lid is still lifting")

        for opening in [true, false] {
            XCTAssertEqual(Motion.blink(opening: opening, reduceMotion: true), .easeInOut(duration: 0.3))
            XCTAssertEqual(Motion.pupil(opening: opening, reduceMotion: true), .easeInOut(duration: 0.3))
        }
        XCTAssertEqual(Motion.reducedBlinkDuration, 0.3)
    }

    /// One state value drives the pupil: full and present in the open eye,
    /// shrunk and gone in the closed one. Under Reduce Motion it never
    /// scales; only its opacity crosses over.
    @MainActor
    func testThePupilShrinksAwayWhenTheEyeClosesAndNeverScalesUnderReduceMotion() {
        XCTAssertEqual(Motion.pupilClosedScale, 0.6)
        let open = EyeMarkView(isRunning: true, reduceMotion: false)
        let closed = EyeMarkView(isRunning: false, reduceMotion: false)
        XCTAssertEqual(open.pupilScale, 1)
        XCTAssertEqual(open.pupilOpacity, 1)
        XCTAssertEqual(closed.pupilScale, 0.6)
        XCTAssertEqual(closed.pupilOpacity, 0)

        let reducedOpen = EyeMarkView(isRunning: true, reduceMotion: true)
        let reducedClosed = EyeMarkView(isRunning: false, reduceMotion: true)
        XCTAssertEqual(reducedOpen.pupilScale, 1)
        XCTAssertEqual(reducedClosed.pupilScale, 1, "no pupil scaling at all under Reduce Motion")
        XCTAssertEqual(reducedOpen.pupilOpacity, 1)
        XCTAssertEqual(reducedClosed.pupilOpacity, 0)
    }

    /// The opening spring peaks at about 1.04 and an interrupted blink can
    /// stop anywhere, so the drawn pupil is clipped to the lens: nothing of
    /// it, at any scale, lands outside the outline.
    @MainActor
    func testThePupilIsClippedToTheLensHoweverFarItOvershoots() throws {
        let size = 96
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let lens = EyeMarkGeometry.lens(in: rect)
        func outsideLens(_ px: Raster) -> Int {
            var n = 0
            for y in 0..<size {
                for x in 0..<size where px.alpha(x, y) > 0.5 && !lens.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) { n += 1 }
            }
            return n
        }
        func render<V: View>(_ view: V) throws -> Raster {
            try Raster.render(view.frame(width: CGFloat(size), height: CGFloat(size)), scheme: .light, scale: 1)
        }

        let rest = try render(EyePupilLayer(scale: 1, opacity: 1))
        let peak = try render(EyePupilLayer(scale: 1.04, opacity: 1))
        XCTAssertEqual(outsideLens(rest), 0)
        XCTAssertEqual(outsideLens(peak), 0, "the overshoot peak stays inside the lens")
        XCTAssertGreaterThan(peak.count { $0.alpha > 0.5 }, rest.count { $0.alpha > 0.5 }, "the clip does not eat a pupil that fits")

        // Far beyond any real overshoot, the clip is what keeps it in: the
        // same pupil unclipped would show outside the outline.
        let wild = try render(EyePupilLayer(scale: 1.6, opacity: 1))
        let unclipped = try render(EyePupil().fill(.black).scaleEffect(1.6, anchor: EyePupilLayer.anchor))
        XCTAssertGreaterThan(outsideLens(unclipped), 0, "the control should overshoot the lens")
        XCTAssertEqual(outsideLens(wild), 0, "clipped, the pupil never leaves the lens")
        XCTAssertGreaterThan(wild.count { $0.alpha > 0.5 }, 0)
    }

    /// The lid's progress is left unclamped in the view so the spring can
    /// overshoot; the geometry bounds what is drawn instead.
    func testTheLidGeometryClampHoldsBelowZeroAndAboveOne() {
        let size = 96
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        func raster(_ progress: CGFloat) -> Raster {
            Raster(size: size) { ctx in
                ctx.addPath(EyeMarkGeometry.lid(in: rect, progress: progress))
                ctx.fillPath()
            }
        }
        func mismatches(_ a: Raster, _ b: Raster) -> Int {
            var n = 0
            for y in 0..<size {
                for x in 0..<size where (a.alpha(x, y) > 0.5) != (b.alpha(x, y) > 0.5) { n += 1 }
            }
            return n
        }
        let closed = raster(0), open = raster(1)
        for below in [-0.01, -0.5, -3] as [CGFloat] {
            XCTAssertEqual(mismatches(raster(below), closed), 0, "progress \(below) draws the closed lid")
        }
        for above in [1.01, 1.04, 1.5, 4] as [CGFloat] {
            XCTAssertEqual(mismatches(raster(above), open), 0, "progress \(above) draws the open lid")
            XCTAssertEqual(raster(above).count { $0.alpha > 0.5 }, 0, "progress \(above) shades nothing")
        }
        // And every out-of-range lid is still one well-formed subpath inside the frame.
        for progress in [-3, 4] as [CGFloat] {
            let lid = EyeMarkGeometry.lid(in: rect, progress: progress)
            XCTAssertEqual(subpathCount(lid), 1)
            XCTAssertTrue(rect.contains(lid.boundingBoxOfPath), "\(lid.boundingBoxOfPath)")
        }
    }

    // MARK: - Helpers

    private func product<A, B>(_ a: [A], _ b: [B]) -> [(A, B)] {
        a.flatMap { x in b.map { (x, $0) } }
    }

    private func subpathCount(_ path: CGPath) -> Int {
        var moves = 0
        path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint { moves += 1 }
        }
        return moves
    }

    /// Every point of every element, control points included.
    private func points(of path: CGPath) -> [CGPoint] {
        var points: [CGPoint] = []
        path.applyWithBlock { element in
            let count: Int
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for i in 0..<count { points.append(element.pointee.points[i]) }
        }
        return points
    }

    /// Grid points worth probing, mapped into a rendered view of `size`
    /// points at `scale`: derived from the paths' own bounding boxes so the
    /// test follows the geometry rather than pinning magic numbers.
    private struct Probes {
        let outline: (Int, Int)
        /// Between the pupil's right edge and the outline: shaded when closed, clear when open.
        let interior: (Int, Int)
        let pupil: (Int, Int)
        /// Midway along the centre lash in each position.
        let lashAbove: (Int, Int)
        let lashBelow: (Int, Int)

        init(size: CGFloat, scale: CGFloat) {
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            let eyeBox = EyeMarkGeometry.lens(in: rect).boundingBoxOfPath
            let pupilBox = EyeMarkGeometry.pupil(in: rect).boundingBoxOfPath
            let aboveBox = EyeMarkGeometry.lashes(in: rect, side: .above).boundingBoxOfPath
            let belowBox = EyeMarkGeometry.lashes(in: rect, side: .below).boundingBoxOfPath
            let unit = size / EyeLensGeometry.designSize
            func px(_ x: CGFloat, _ y: CGFloat) -> (Int, Int) { (Int((x * scale).rounded()), Int((y * scale).rounded())) }
            outline = px(eyeBox.minX + 0.3 * unit, eyeBox.midY)
            interior = px((pupilBox.maxX + eyeBox.maxX) / 2, eyeBox.midY)
            pupil = px(EyeMarkGeometry.pupilCenter.x * unit, EyeMarkGeometry.pupilCenter.y * unit)
            lashAbove = px(aboveBox.midX, aboveBox.minY + EyeMarkGeometry.lashLength / 2 * unit)
            lashBelow = px(belowBox.midX, belowBox.maxY - EyeMarkGeometry.lashLength / 2 * unit)
        }
    }
}

/// RGBA8 bitmap with the design's y-down orientation, drawn by CoreGraphics
/// or filled from a rendered SwiftUI view.
struct Raster {
    struct RGB: CustomStringConvertible {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        var luminance: CGFloat { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
        var saturation: CGFloat {
            let hi = max(red, green, blue)
            let lo = min(red, green, blue)
            return hi == 0 ? 0 : (hi - lo) / hi
        }
        var description: String { "rgb(\(red), \(green), \(blue))" }
    }

    let width: Int
    let height: Int
    private let data: [UInt8]

    var total: Int { width * height }

    init(size: Int, draw: (CGContext) -> Void) {
        self.init(width: size, height: size) { ctx in
            // Design coordinates are y-down; CoreGraphics bitmaps are y-up.
            ctx.translateBy(x: 0, y: CGFloat(size))
            ctx.scaleBy(x: 1, y: -1)
            draw(ctx)
        }
    }

    private init(width: Int, height: Int, draw: (CGContext) -> Void) {
        self.width = width
        self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            draw(ctx)
        }
        data = bytes
    }

    /// Renders a SwiftUI view under `scheme` at `scale` into a bitmap whose
    /// (0,0) is the view's top-left.
    @MainActor
    static func render<V: View>(_ view: V, scheme: ColorScheme, scale: CGFloat) throws -> Raster {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = scale
        let image = try XCTUnwrap(renderer.cgImage, "ImageRenderer produced no image")
        return Raster(width: image.width, height: image.height) { ctx in
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private func offset(_ x: Int, _ y: Int) -> Int {
        precondition(x >= 0 && x < width && y >= 0 && y < height, "pixel (\(x), \(y)) outside \(width)x\(height)")
        return (y * width + x) * 4
    }

    func alpha(_ x: Int, _ y: Int) -> CGFloat {
        CGFloat(data[offset(x, y) + 3]) / 255
    }

    func alpha(_ p: (Int, Int)) -> CGFloat { alpha(p.0, p.1) }

    /// Straight (un-premultiplied) colour at a pixel.
    func rgb(_ p: (Int, Int)) -> RGB {
        let o = offset(p.0, p.1)
        let a = max(CGFloat(data[o + 3]), 1)
        return RGB(red: CGFloat(data[o]) / a, green: CGFloat(data[o + 1]) / a, blue: CGFloat(data[o + 2]) / a)
    }

    func count(where pass: ((alpha: CGFloat, rgb: RGB)) -> Bool) -> Int {
        var n = 0
        for y in 0..<height {
            for x in 0..<width where pass((alpha(x, y), rgb((x, y)))) { n += 1 }
        }
        return n
    }
}

/// Straight RGBA at integer pixels of a rendered CGImage, (0,0) top-left.
struct IconPixels {
    let width: Int
    let height: Int
    private let data: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        data = bytes
    }

    private func offset(_ x: Int, _ y: Int) -> Int {
        precondition(x >= 0 && x < width && y >= 0 && y < height, "pixel (\(x), \(y)) outside \(width)x\(height)")
        return (y * width + x) * 4
    }

    func alpha(_ x: Int, _ y: Int) -> CGFloat {
        CGFloat(data[offset(x, y) + 3]) / 255
    }

    func luminance(_ x: Int, _ y: Int) -> CGFloat {
        let o = offset(x, y)
        let a = max(CGFloat(data[o + 3]), 1)
        let r = CGFloat(data[o]) / a, g = CGFloat(data[o + 1]) / a, b = CGFloat(data[o + 2]) / a
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Pixels where any channel of the two images differs by more than `tolerance` (0 to 255).
    func differences(from other: IconPixels, tolerance: Int) -> Int {
        precondition(width == other.width && height == other.height)
        let pixelCount = width * height
        guard pixelCount > 0 else { return 0 }
        return data.withUnsafeBytes { lhsRaw in
            other.data.withUnsafeBytes { rhsRaw in
                let lhs = lhsRaw.bindMemory(to: UInt32.self).baseAddress!
                let rhs = rhsRaw.bindMemory(to: UInt32.self).baseAddress!
                var n = 0
                var i = 0
                while i < pixelCount {
                    let a = lhs[i]
                    let b = rhs[i]
                    if a != b {
                        let d0 = abs(Int(a & 0xFF) - Int(b & 0xFF))
                        let d1 = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
                        let d2 = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
                        let d3 = abs(Int((a >> 24) & 0xFF) - Int((b >> 24) & 0xFF))
                        if d0 > tolerance || d1 > tolerance || d2 > tolerance || d3 > tolerance {
                            n += 1
                        }
                    }
                    i += 1
                }
                return n
            }
        }
    }
}
