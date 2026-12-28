import AppKit
import SwiftUI
import XCTest
@testable import Insomnia

@MainActor
final class EclipseToggleTests: XCTestCase {
    func testTheMoonCoversTheSunOnlyInTheDark() {
        XCTAssertEqual(EclipseGeometry.separation(1), 0, accuracy: 1e-9, "totality")
        XCTAssertGreaterThan(EclipseGeometry.moonRadius, EclipseGeometry.sunRadius)
        XCTAssertGreaterThan(EclipseGeometry.separation(0) * EclipseGeometry.moonRadius,
                             EclipseGeometry.moonRadius + EclipseGeometry.sunRadius, "side by side in light")
    }

    /// Pointing at the switch leans the moon toward the other side, short of
    /// covering the sun in light or uncovering all of it in the dark.
    func testHoverLeansTowardTheOtherSide() {
        let light = EclipseGeometry.progress(isDark: false, hovering: true)
        let dark = EclipseGeometry.progress(isDark: true, hovering: true)
        XCTAssertGreaterThan(light, 0)
        XCTAssertGreaterThan(EclipseGeometry.separation(light), 1.5)
        XCTAssertLessThan(dark, 1)
        XCTAssertLessThan(EclipseGeometry.separation(dark), 0.8)
    }

    func testTheMoonIsLitInLightAndBlackAtTotality() throws {
        func brightness(_ progress: Double, day: Double) throws -> Double {
            let image = try XCTUnwrap(MoonRenderer.shared.image(progress: progress, day: day, scale: 2))
            let data = try XCTUnwrap(image.dataProvider?.data as Data?)
            let middle = (image.height / 2 * image.width + image.width / 2) * 4
            return Double(data[middle]) / 255
        }
        XCTAssertGreaterThan(try brightness(0, day: 1), 0.35)
        XCTAssertLessThan(try brightness(1, day: 0), 0.12)
    }

    /// The last spark ends inside the time `EclipseClock` runs, so none is cut off.
    func testSparksAreGoneByTheEnd() {
        for spark in EclipseSparks.sparks {
            XCTAssertLessThanOrEqual(spark.delay + spark.life, EclipseSparks.Spark.flight + 1e-9)
        }
        XCTAssertLessThanOrEqual(EclipseSparks.burst + EclipseSparks.Spark.flight, EclipseMotion.sparksDuration(toDark: true))
    }

    /// Both sounds start and end in silence, so neither clicks, and stay
    /// below full scale.
    func testTheSoundsNeitherClickNorClip() {
        for cue in EclipseSoundCue.allCases {
            let samples = cue.samples
            let peak = samples.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.2)
            XCTAssertLessThan(peak, 0.95)
            XCTAssertLessThan(abs(samples.first ?? 1), 0.001)
            XCTAssertLessThan(abs(samples.last ?? 1), 0.001)
        }
    }

    func testTheSwitchSoundDefaultsOnAndCanBeTurnedOff() throws {
        XCTAssertTrue(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).appearanceSound)
        XCTAssertFalse(try JSONDecoder().decode(Config.self, from: Data(#"{"appearanceSound": false}"#.utf8)).appearanceSound)
    }

    /// The sparks part around the moon where the slide really has it.
    func testTheSlideRunsFromTheLeanToTheFarEnd() {
        XCTAssertEqual(EclipseMotion.slid(toDark: true, after: 0), EclipseGeometry.lightPeek, accuracy: 1e-9)
        XCTAssertEqual(EclipseMotion.slid(toDark: true, after: 2), 1, accuracy: 1e-6)
        XCTAssertEqual(EclipseMotion.slid(toDark: false, after: 0), 1 - EclipseGeometry.darkPeek, accuracy: 1e-9)
        XCTAssertEqual(EclipseMotion.slid(toDark: false, after: 2), 0, accuracy: 1e-6)
    }
}
