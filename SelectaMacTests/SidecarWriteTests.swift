import XCTest
import SwiftData
import ImageIO
import UniformTypeIdentifiers
@testable import SelectaMac

/// End-to-end sidecar writing for photos opened inside a project from a
/// folder/card origin: a real temp folder, a real bookmark, `openProject`,
/// then rate/flag/label and check the `.xmp` next to the original.
@MainActor
final class SidecarWriteTests: XCTestCase {

    private func makeLibrary(writeSidecars: Bool = true, includeExtension: Bool = false) throws -> (Library, ModelContext) {
        let container = try ModelContainer(
            for: AssetRecord.self, CardSession.self, ProjectRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let defaults = TestDefaults.make(writeSidecars: writeSidecars, includeExtension: includeExtension)
        return (Library(context: context, defaults: defaults), context)
    }

    /// A real 2x2 JPEG, so the folder holds a genuine photo.
    private func jpegData() throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(ctx.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeFolder(_ files: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectaSidecarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let jpeg = try jpegData()
        for name in files { try jpeg.write(to: dir.appendingPathComponent(name)) }
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    /// Registers `folder` as a card session (as "Add Photos > Folder or SD
    /// Card" does), puts `baseNames` in a project and opens it.
    private func openProject(folder: URL, baseNames: [String], library: Library, context: ModelContext) async throws -> String {
        let cardKey = "folder-\(UUID().uuidString)"
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        context.insert(CardSession(cardKey: cardKey, bookmarkData: bookmark, displayName: folder.lastPathComponent))
        let project = ProjectRecord(name: "Sidecars")
        project.itemIDs = baseNames.map { "\(cardKey)|\($0.lowercased())" }
        context.insert(project)
        try context.save()
        await library._openProjectForTesting(project)
        XCTAssertNil(library.loadError)
        XCTAssertEqual(library.sourceKind, .project)
        XCTAssertEqual(library.items.count, baseNames.count)
        return cardKey
    }

    func testRatingAPhotoInAProjectWritesSidecarNextToOriginal() async throws {
        let (library, context) = try makeLibrary()
        let folder = try makeFolder(["IMG_0001.JPG"])
        let original = folder.appendingPathComponent("IMG_0001.JPG")
        let originalBytes = try Data(contentsOf: original)
        let key = try await openProject(folder: folder, baseNames: ["IMG_0001"], library: library, context: context)
        let id = "\(key)|img_0001"

        library.setRating(3, for: id)
        library.setFlag(.pick, for: id)
        library.setLabel(.red, for: id)
        await library._awaitSidecarWritesForTesting()

        let sidecar = folder.appendingPathComponent("IMG_0001.xmp")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path), "sidecar must exist next to the original")
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(text.contains("xmp:Rating=\"3\""))
        XCTAssertTrue(text.contains("xmp:Label=\"Red\""))
        let values = try XCTUnwrap(XMP.read(from: sidecar))
        XCTAssertEqual(values.rating, 3)
        XCTAssertEqual(values.label, .red)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes, "the original must never change")
        XCTAssertNil(library.infoNote)
    }

    func testSidecarNamingIncludesExtensionWhenAsked() async throws {
        let (library, context) = try makeLibrary(includeExtension: true)
        let folder = try makeFolder(["DSC00001.ARW", "DSC00001.JPG", "IMG_0002.JPG"])
        let key = try await openProject(folder: folder, baseNames: ["DSC00001", "IMG_0002"], library: library, context: context)

        library.setRating(2, for: "\(key)|dsc00001")
        library.setLabel(.green, for: "\(key)|img_0002")
        await library._awaitSidecarWritesForTesting()

        let fm = FileManager.default
        // A RAW+JPEG pair anchors on the RAW, like Lightroom.
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("DSC00001.ARW.xmp").path))
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("DSC00001.xmp").path))
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("DSC00001.JPG.xmp").path))
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("IMG_0002.JPG.xmp").path))
        XCTAssertEqual(XMP.read(from: folder.appendingPathComponent("IMG_0002.JPG.xmp"))?.label, .green)
    }

    func testSidecarNamingAdobeDefaultForPair() async throws {
        let (library, context) = try makeLibrary(includeExtension: false)
        let folder = try makeFolder(["DSC00001.ARW", "DSC00001.JPG"])
        let key = try await openProject(folder: folder, baseNames: ["DSC00001"], library: library, context: context)

        library.setRating(5, for: "\(key)|dsc00001")
        await library._awaitSidecarWritesForTesting()

        XCTAssertEqual(XMP.read(from: folder.appendingPathComponent("DSC00001.xmp"))?.rating, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("DSC00001.ARW.xmp").path))
    }

    func testNoSidecarWhenSettingIsOff() async throws {
        let (library, context) = try makeLibrary(writeSidecars: false)
        let folder = try makeFolder(["IMG_0001.JPG"])
        let key = try await openProject(folder: folder, baseNames: ["IMG_0001"], library: library, context: context)

        library.setRating(4, for: "\(key)|img_0001")
        await library._awaitSidecarWritesForTesting()

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("IMG_0001.xmp").path))
    }

    func testPhotosLibraryItemGetsNoSidecar() async throws {
        let (library, _) = try makeLibrary()
        let item = CardItem(id: "photoslib|abc", baseName: "abc", fileDate: Date(), assetLocalID: "ABC")
        library._setItemsForTesting([item], cardKey: "photoslib")
        library.setRating(3, for: item.id)
        await library._awaitSidecarWritesForTesting()
        XCTAssertEqual(library.item(id: item.id)?.rating, 3)
        XCTAssertNil(library.infoNote)
    }

    /// A read-only folder: no crash, original untouched, one note naming
    /// the folder, and no repeat note for the same folder.
    func testWriteFailureIsNotedOncePerFolder() async throws {
        let (library, context) = try makeLibrary()
        let folder = try makeFolder(["IMG_0001.JPG", "IMG_0002.JPG"])
        let key = try await openProject(folder: folder, baseNames: ["IMG_0001", "IMG_0002"], library: library, context: context)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        library.setRating(3, for: "\(key)|img_0001")
        await library._awaitSidecarWritesForTesting()

        let note = try XCTUnwrap(library.infoNote, "a failed write must be surfaced")
        XCTAssertTrue(note.contains(folder.lastPathComponent))
        XCTAssertTrue(note.contains("written at export"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("IMG_0001.xmp").path))
        XCTAssertEqual(library.item(id: "\(key)|img_0001")?.rating, 3, "the rating is kept in Selecta")

        library.infoNote = nil
        library.setRating(4, for: "\(key)|img_0002")
        await library._awaitSidecarWritesForTesting()
        XCTAssertNil(library.infoNote, "the same folder is noted only once")
    }

    // MARK: - One-time settings repair

    func testRepairResetsAStaleOffSettingOnce() {
        let defaults = TestDefaults.make(writeSidecars: false)
        SettingsRepair.run(defaults)
        XCTAssertNil(defaults.object(forKey: SettingsKeys.writeSidecarsToCard), "back to the default (on)")

        defaults.set(false, forKey: SettingsKeys.writeSidecarsToCard)   // user turns it off again
        SettingsRepair.run(defaults)
        XCTAssertEqual(defaults.object(forKey: SettingsKeys.writeSidecarsToCard) as? Bool, false, "a later choice sticks")
    }
}
