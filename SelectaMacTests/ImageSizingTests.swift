import XCTest
@testable import SelectaMac

final class ImageSizingTests: XCTestCase {
    func testPointsToPixelsUsesScale() {
        let view = CGSize(width: 1000, height: 800)
        let one = ImageSizing.fitLongSidePixels(view: view, scale: 1, imagePixels: nil)
        let two = ImageSizing.fitLongSidePixels(view: view, scale: 2, imagePixels: nil)
        XCTAssertEqual(one, 1000)
        XCTAssertEqual(two, 2000)
    }

    func testFitUsesImageAspect() {
        // 4:3 landscape image in a 1000x1000 view: width-bound, long side 1000pt.
        let px = ImageSizing.fitLongSidePixels(view: CGSize(width: 1000, height: 1000),
                                               scale: 2, imagePixels: CGSize(width: 4000, height: 3000))
        XCTAssertEqual(px, 2000)
        // Portrait image in a wide view is height-bound.
        let portrait = ImageSizing.fitLongSidePixels(view: CGSize(width: 1600, height: 800),
                                                     scale: 2, imagePixels: CGSize(width: 3000, height: 4000))
        XCTAssertEqual(portrait, 1600)
    }

    func testBucketing() {
        XCTAssertEqual(ImageSizing.bucketed(100), 1024)
        XCTAssertEqual(ImageSizing.bucketed(1025), 1536)
        XCTAssertEqual(ImageSizing.bucketed(2560), 2560)
    }

    func testZoomedMeansFullOriginal() {
        let t = ImageSizing.decodeTarget(view: CGSize(width: 800, height: 600), scale: 2,
                                         imagePixels: CGSize(width: 4000, height: 3000), zoomed: true)
        XCTAssertNil(t)
    }

    func testNeverUpscalesPastOriginal() {
        // Small original: the target would exceed it, so request the original.
        let t = ImageSizing.decodeTarget(view: CGSize(width: 2000, height: 1500), scale: 2,
                                         imagePixels: CGSize(width: 1200, height: 900), zoomed: false)
        XCTAssertNil(t)
        let big = ImageSizing.decodeTarget(view: CGSize(width: 800, height: 600), scale: 2,
                                           imagePixels: CGSize(width: 6000, height: 4000), zoomed: false)
        XCTAssertEqual(big, 2048)
    }

    func testSatisfies() {
        XCTAssertTrue(ImageSizing.satisfies(have: 2048, target: 1536, fullPixels: 6000))
        XCTAssertFalse(ImageSizing.satisfies(have: 1024, target: 1536, fullPixels: 6000))
        XCTAssertFalse(ImageSizing.satisfies(have: 2048, target: nil, fullPixels: 6000))
        XCTAssertTrue(ImageSizing.satisfies(have: 6000, target: nil, fullPixels: 6000))
    }
}
