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

final class ThumbnailBucketTests: XCTestCase {
    func testBucketNeverBelowCellPixels() {
        for points in stride(from: 40.0, through: 700.0, by: 5.0) {
            for scale in [1.0, 2.0, 3.0] {
                let px = CGFloat(points * scale)
                let bucket = ImageSizing.thumbBucket(points: CGFloat(points), scale: CGFloat(scale))
                if px <= 1536 { XCTAssertGreaterThanOrEqual(CGFloat(bucket), px) }
                XCTAssertTrue(ImageSizing.thumbBuckets.contains(bucket))
            }
        }
    }

    func testLargeCellGetsSharpBucket() {
        // 375 pt on Retina = 750 px: must not stay at the old 640 cap.
        XCTAssertEqual(ImageSizing.thumbBucket(points: 375, scale: 2), 768)
        XCTAssertEqual(ImageSizing.thumbBucket(points: 120, scale: 2), 256)
        XCTAssertEqual(ImageSizing.thumbBucket(points: 257, scale: 1), 384)
        XCTAssertEqual(ImageSizing.thumbBucket(forPixels: 5000), 1536)
    }

    func testCoverLongSideReachesShortSide() {
        // 3:2 photo in a 768 px square cell needs a 1152 px long side.
        XCTAssertEqual(ImageSizing.coverLongSide(shortSide: 768, width: 6000, height: 4000), 1152)
        // Panorama is capped at 2x, small sources never upscale.
        XCTAssertEqual(ImageSizing.coverLongSide(shortSide: 512, width: 10000, height: 1000), 1024)
        XCTAssertEqual(ImageSizing.coverLongSide(shortSide: 768, width: 800, height: 600), 800)
        XCTAssertEqual(ImageSizing.coverLongSide(shortSide: 512, width: 0, height: 0), 512)
    }

    func testCacheCostIsPixelBytes() {
        XCTAssertEqual(ThumbnailStore.pixelCost(width: 768, height: 1152), 768 * 1152 * 4)
        // 512 MB holds a few hundred large thumbnails, not thousands.
        let per = ThumbnailStore.pixelCost(width: 768, height: 1152)
        XCTAssertLessThan(512 * 1024 * 1024 / per, 200)
    }
}
