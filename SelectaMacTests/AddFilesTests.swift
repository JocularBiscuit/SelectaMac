import XCTest
import SwiftData
@testable import SelectaMac

/// Adding single files (and folders) from Finder to a project: the
/// drop / picker / paste path, `Library.addFiles`.
@MainActor
final class AddFilesTests: XCTestCase {
    private func makeLibrary(writeSidecars: Bool = false) throws -> (Library, ModelContext) {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: AssetRecord.self, CardSession.self, ProjectRecord.self,
            configurations: config
        )
        let context = ModelContext(container)
        return (Library(context: context, defaults: TestDefaults.make(writeSidecars: writeSidecars)), context)
    }

    private func makeFolder(_ files: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectaAddFiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in files { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testAddsOnlyChosenFilesFromTwoFoldersAndSurvivesReopen() async throws {
        let (library, context) = try makeLibrary()
        let a = try makeFolder(["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0003.JPG"])
        let b = try makeFolder(["DSC1.ARW", "DSC2.ARW"])
        let project = library.createProject(named: "Singles")

        let result = await library.addFiles(
            [a.appendingPathComponent("IMG_0002.JPG"), b.appendingPathComponent("DSC1.ARW")], to: project)
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.note, "Added 2 photos")
        XCTAssertEqual(project.itemIDs.count, 2)

        await library._openProjectForTesting(project)
        XCTAssertNil(library.loadError)
        XCTAssertEqual(Set(library.items.map(\.baseName)), ["IMG_0002", "DSC1"])
        XCTAssertEqual(library.items.first { $0.baseName == "DSC1" }?.kind, .rawOnly)

        // Reopen from a fresh Library over the same store.
        let library2 = Library(context: context, defaults: TestDefaults.make())
        await library2._openProjectForTesting(project)
        XCTAssertEqual(Set(library2.items.map(\.baseName)), ["IMG_0002", "DSC1"])
        XCTAssertEqual(library2.items.first?.directoryURL.map { $0.standardizedFileURL.path } != nil, true)
    }

    func testPairsRawAndJpegDroppedTogether() async throws {
        let (library, _) = try makeLibrary()
        let a = try makeFolder(["DSC0001.ARW", "DSC0001.JPG", "DSC0002.ARW"])
        let project = library.createProject(named: "Pairs")
        let result = await library.addFiles(
            [a.appendingPathComponent("DSC0001.ARW"), a.appendingPathComponent("DSC0001.JPG")], to: project)
        XCTAssertEqual(result.added, 1)
        await library._openProjectForTesting(project)
        XCTAssertEqual(library.items.count, 1)
        XCTAssertEqual(library.items.first?.kind, .rawPlusJpeg)
    }

    func testSkipsDuplicatesAndUnsupported() async throws {
        let (library, _) = try makeLibrary()
        let a = try makeFolder(["IMG_0001.JPG", "notes.txt", "IMG_0002.JPG", "IMG_0002.xmp"])
        let project = library.createProject(named: "Skips")
        _ = await library.addFiles([a.appendingPathComponent("IMG_0001.JPG")], to: project)

        let result = await library.addFiles([
            a.appendingPathComponent("IMG_0001.JPG"),
            a.appendingPathComponent("IMG_0002.JPG"),
            a.appendingPathComponent("IMG_0002.xmp"),
            a.appendingPathComponent("notes.txt"),
        ], to: project)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.duplicates, 1)
        XCTAssertEqual(result.unsupported, 1)
        XCTAssertEqual(result.note, "Added 1 photo · 1 already in project · 1 skipped (unsupported)")
        XCTAssertEqual(project.itemIDs.count, 2)
    }

    func testFolderDropAddsEverythingInIt() async throws {
        let (library, _) = try makeLibrary()
        let a = try makeFolder(["IMG_0001.JPG", "IMG_0002.JPG"])
        let project = library.createProject(named: "Folder")
        let result = await library.addFiles([a], to: project)
        XCTAssertEqual(result.added, 2)
        await library._openProjectForTesting(project)
        XCTAssertEqual(library.items.count, 2)
    }

    func testFilesFromSameFolderShareOneSession() async throws {
        let (library, context) = try makeLibrary()
        let a = try makeFolder(["IMG_0001.JPG", "IMG_0002.JPG"])
        let project = library.createProject(named: "Shared")
        _ = await library.addFiles([a.appendingPathComponent("IMG_0001.JPG")], to: project)
        _ = await library.addFiles([a.appendingPathComponent("IMG_0002.JPG")], to: project)
        let sessions = try context.fetch(FetchDescriptor<CardSession>())
        XCTAssertEqual(sessions.count, 1)
        XCTAssertNil(library.lastSession(), "flat file sessions are not reopenable cards")
    }

    func testSidecarWrittenNextToOriginalForAddedFile() async throws {
        let (library, _) = try makeLibrary(writeSidecars: true)
        let a = try makeFolder(["IMG_0001.JPG"])
        let project = library.createProject(named: "Sidecar")
        _ = await library.addFiles([a.appendingPathComponent("IMG_0001.JPG")], to: project)
        await library._openProjectForTesting(project)
        let id = try XCTUnwrap(library.items.first?.id)
        library.setRating(4, for: id)
        await library._awaitSidecarWritesForTesting()
        let sidecars = try FileManager.default.contentsOfDirectory(atPath: a.path).filter { $0.lowercased().hasSuffix(".xmp") }
        XCTAssertEqual(sidecars.count, 1)
    }
}
