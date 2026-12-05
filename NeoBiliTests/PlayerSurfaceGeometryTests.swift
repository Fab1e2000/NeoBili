import XCTest
@testable import NeoBili

final class PlayerSurfaceGeometryTests: XCTestCase {
    func testVideoKeepsTheSameNativeDrawableAcrossRotation() {
        for screen in [CGSize(width: 1206, height: 2622), CGSize(width: 2622, height: 1206)] {
            XCTAssertEqual(PlayerSurfaceGeometry.stableDrawableSize(for: screen, videoAspect: 16.0 / 9),
                           CGSize(width: 2144, height: 1206))
        }
    }

    func testUltrawideVideoFitsTheLongEdgeWithoutAllocatingBlackBars() {
        let screen = CGSize(width: 1206, height: 2622)
        XCTAssertEqual(PlayerSurfaceGeometry.stableDrawableSize(for: screen, videoAspect: 3),
                       CGSize(width: 2622, height: 874))
    }

    func testUnknownAndUnsupportedAspectsKeepTheFullSurface() {
        let screen = CGSize(width: 1206, height: 2622)
        let full = CGSize(width: 2622, height: 1206)
        for aspect: Double? in [nil, 9.0 / 16, .nan, .infinity, 0] {
            XCTAssertEqual(PlayerSurfaceGeometry.stableDrawableSize(for: screen, videoAspect: aspect), full)
        }
    }
}
