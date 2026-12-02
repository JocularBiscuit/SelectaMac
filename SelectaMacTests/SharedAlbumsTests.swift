import XCTest
@testable import SelectaMac

final class SharedAlbumsTests: XCTestCase {
    typealias S = PhotosImportCoordinator.AlbumSummary

    func testEmptyListShowsHint() {
        XCTAssertEqual(PhotosImportCoordinator.makeSharedSection(from: []), .empty(hint: PhotosImportCoordinator.sharedAlbumsHint))
    }

    func testEmptyAlbumsAreDroppedAndOrderKept() {
        let section = PhotosImportCoordinator.makeSharedSection(from: [
            S(id: "b", title: "B", count: 3), S(id: "x", title: "X", count: 0), S(id: "a", title: "A", count: 9)
        ])
        XCTAssertEqual(section, .albums([S(id: "b", title: "B", count: 3), S(id: "a", title: "A", count: 9)]))
    }

    func testOnlyEmptyAlbumsShowHint() {
        XCTAssertEqual(PhotosImportCoordinator.makeSharedSection(from: [S(id: "x", title: "X", count: 0)]), .empty(hint: PhotosImportCoordinator.sharedAlbumsHint))
    }
}
