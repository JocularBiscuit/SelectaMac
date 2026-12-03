import XCTest
import SwiftData
import CoreGraphics
@testable import SelectaMac

/// Duplicate detection and resolution: exact and same-content matching, which
/// one to keep, merging marks and numbers, removal from the project only, and
/// the add paths that skip exact copies.
@MainActor
final class DuplicateTests: XCTestCase {
    // MARK: Helpers

    private func info(_ id: String, asset: String? = nil, paths: [String] = [], names: [String] = [],
                      second: Int64? = nil, camera: String? = nil, w: Int = 0, h: Int = 0, burst: String? = nil) -> DuplicateInfo {
        DuplicateInfo(id: id, assetKey: asset, filePaths: Set(paths), fileNames: Set(names),
                      captureSecond: second, camera: camera, width: w, height: h, burstID: burst)
    }

    private func fileItem(_ base: String, ext: String = "jpg", in folder: String = "/photos",
                          raw: Bool = false, size: Int64 = 1000, key: String = "card") -> CardItem {
        var item = CardItem(id: "\(key)|\(base.lowercased())", baseName: base, fileDate: Date())
        let url = URL(fileURLWithPath: "\(folder)/\(base).\(raw ? "arw" : ext)")
        if raw { item.rawURL = url; item.rawSize = size } else { item.jpegURL = url; item.jpegSize = size }
        return item
    }

    private func assetItem(_ local: String) -> CardItem {
        var item = CardItem(id: "photoslib|\(local.lowercased())", baseName: String(local.prefix(8)), fileDate: Date())
        item.assetLocalID = local
        item.assetKind = .jpegOnly
        return item
    }

    private func makeLibrary() throws -> (Library, ModelContext) {
        let container = try ModelContainer(
            for: AssetRecord.self, CardSession.self, ProjectRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        return (Library(context: context, defaults: TestDefaults.make()), context)
    }

    private func makeFolder(_ files: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectaDup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in files { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Fake facts by base name, so no file or Photos is read.
    private func providers(_ table: [String: DuplicateInfo], hashes: [String: ImageHash] = [:]) -> DuplicateProviders {
        DuplicateProviders(
            infos: { items, _ in
                Dictionary(uniqueKeysWithValues: items.map { item in
                    var info = DuplicateInfo.base(of: item)
                    if let t = table[item.baseName.lowercased()] {
                        info.captureSecond = t.captureSecond
                        info.camera = t.camera ?? info.camera
                        info.width = t.width
                        info.height = t.height
                        info.burstID = t.burstID
                    }
                    return (item.id, info)
                })
            },
            hashes: { items in
                Dictionary(uniqueKeysWithValues: items.compactMap { item in
                    hashes[item.baseName.lowercased()].map { (item.id, $0) }
                })
            }
        )
    }

    // MARK: Exact

    func testExactSameAssetId() {
        let groups = DuplicateMatcher.group([
            info("a", asset: "abc/l0/001"), info("b", asset: "abc/l0/001"), info("c", asset: "other"),
        ], hashes: nil)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .exact)
        XCTAssertEqual(Set(groups[0].ids), ["a", "b"])
    }

    func testExactSameFilePathAcrossSessions() {
        let groups = DuplicateMatcher.group([
            info("folder|img_1", paths: ["/p/img_1.jpg"]), info("files-x|img_1", paths: ["/p/img_1.jpg"]),
            info("folder|img_2", paths: ["/p/img_2.jpg"]),
        ], hashes: nil)
        XCTAssertEqual(groups.map { Set($0.ids) }, [["folder|img_1", "files-x|img_1"]])
        XCTAssertEqual(groups[0].kind, .exact)
    }

    func testExactFileAndPhotosAssetByNameDateAndSize() {
        let file = info("f", paths: ["/p/img_1234.heic"], names: ["img_1234.heic"], second: 1000, w: 4032, h: 3024)
        let asset = info("a", asset: "x", names: ["img_1234.heic"], second: 1000, w: 3024, h: 4032)   // orientation applied
        XCTAssertEqual(DuplicateMatcher.group([file, asset], hashes: nil).first?.kind, .exact)

        var otherSize = asset; otherSize.width = 2000; otherSize.height = 1500
        XCTAssertTrue(DuplicateMatcher.group([file, otherSize], hashes: [:]).isEmpty, "different size is not exact")
        var otherName = asset; otherName.fileNames = ["img_9999.heic"]
        XCTAssertTrue(DuplicateMatcher.group([file, otherName], hashes: [:]).isEmpty)
        var otherSecond = asset; otherSecond.captureSecond = 1001
        XCTAssertTrue(DuplicateMatcher.group([file, otherSecond], hashes: [:]).isEmpty)
    }

    // MARK: Same content

    func testSameContentIncludesDownscaledExport() {
        let original = info("heic", names: ["img_1.heic"], second: 500, camera: "ILCE-7M4", w: 6000, h: 4000)
        let export = info("jpg", names: ["img_1.jpg"], second: 500, camera: "ILCE-7M4", w: 2048, h: 1365)   // 1.5004 vs 1.5
        let groups = DuplicateMatcher.group([original, export], hashes: nil)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .sameContent)
    }

    func testSameContentRulesRejectOtherCameraAspectOrSecond() {
        let base = info("a", names: ["a.arw"], second: 500, camera: "A7", w: 6000, h: 4000)
        func other(second: Int64 = 500, camera: String? = "A7", w: Int = 6000, h: Int = 4000) -> DuplicateInfo {
            info("b", names: ["a.jpg"], second: second, camera: camera, w: w, h: h)
        }
        XCTAssertTrue(DuplicateMatcher.group([base, other(camera: "Z6")], hashes: nil).isEmpty)
        XCTAssertTrue(DuplicateMatcher.group([base, other(w: 4000, h: 4000)], hashes: nil).isEmpty)
        XCTAssertTrue(DuplicateMatcher.group([base, other(w: 6000, h: 4100)], hashes: nil).isEmpty, "aspect beyond 1%")
        XCTAssertTrue(DuplicateMatcher.group([base, other(second: 501)], hashes: nil).isEmpty)
        // Unknown camera (a Photos asset) does not block a match.
        XCTAssertEqual(DuplicateMatcher.group([base, other(camera: nil, w: 3000, h: 2000)], hashes: nil).count, 1)
    }

    func testHashSeparatesBurstFramesFromCopies() {
        let a = info("a", names: ["a.arw"], second: 9, camera: "A7", w: 6000, h: 4000)
        let b = info("b", names: ["a.jpg"], second: 9, camera: "A7", w: 3000, h: 2000)
        let c = info("c", names: ["c.jpg"], second: 9, camera: "A7", w: 6000, h: 4000)
        let hashes: [String: ImageHash] = ["a": 0xFFFF_0000_FFFF_0000, "b": 0xFFFF_0000_FFFF_0003, "c": 0x0000_FFFF_0000_FFFF]
        let groups = DuplicateMatcher.group([a, b, c], hashes: hashes)
        XCTAssertEqual(groups.map { Set($0.ids) }, [["a", "b"]], "c is another frame of the burst")
        // A missing hash never matches.
        XCTAssertTrue(DuplicateMatcher.group([a, b], hashes: ["a": 1]).isEmpty)
        // Only photos in a candidate group are worth hashing.
        XCTAssertEqual(DuplicateMatcher.hashCandidates([a, b, info("z", names: ["z.jpg"], second: 77, camera: "A7", w: 6000, h: 4000)]), ["a", "b"])
    }

    // MARK: Series, bursts and the stricter same-content rules

    /// The live case: three different iPhone shots (own IMG numbers) in one second.
    func testSeriesOfSeparatePhotosAssetsIsNotDuplicates() {
        let infos = ["6188", "6187", "6186"].map {
            info("IMG_\($0)", asset: "asset-\($0)", names: ["img_\($0).heic"], second: 700, w: 4032, h: 3024)
        }
        let hashes: [String: ImageHash] = ["IMG_6188": 0x00FF_00FF_00FF_00FF, "IMG_6187": 0x00FF_00FF_00FF_00FD, "IMG_6186": 0x00FF_00FF_00FF_00FF]
        XCTAssertTrue(DuplicateMatcher.group(infos, hashes: hashes).isEmpty)
        XCTAssertTrue(DuplicateMatcher.group(infos, hashes: nil).isEmpty)
    }

    func testBurstFramesAreNeverDuplicatesOfEachOther() {
        let a = info("a", names: ["a.heic"], second: 5, w: 4032, h: 3024, burst: "B1")
        let b = info("b", names: ["b.jpg"], second: 5, w: 4032, h: 3024, burst: "B1")
        XCTAssertTrue(DuplicateMatcher.group([a, b], hashes: [:]).isEmpty)
        XCTAssertTrue(DuplicateMatcher.group([a, b], hashes: ["a": 3, "b": 3]).isEmpty)
        // Without the burst id the same pair is a copy in another format.
        var c = b; c.burstID = nil
        var d = a; d.burstID = nil
        XCTAssertEqual(DuplicateMatcher.group([d, c], hashes: ["a": 3, "b": 3]).count, 1)
    }

    func testHeicOriginalAndJpgExportOfSameStem() {
        let heic = info("h", names: ["img_7.heic"], second: 9, w: 4032, h: 3024)
        let jpg = info("j", names: ["img_7.jpg"], second: 9, w: 2016, h: 1512)
        let groups = DuplicateMatcher.group([heic, jpg], hashes: ["h": 0xF0F0, "j": 0xF0F1])
        XCTAssertEqual(groups.map(\.kind), [.sameContent])
    }

    func testPhotosAssetAndExportedFileNearIdenticalHash() {
        let asset = info("a", asset: "x", second: 9, w: 4032, h: 3024)
        let file = info("f", paths: ["/e/shot.jpg"], names: ["shot.jpg"], second: 9, w: 4032, h: 3024)
        XCTAssertEqual(DuplicateMatcher.group([asset, file], hashes: ["a": 0xAAAA, "f": 0xAAAB]).count, 1)
        // Far apart in either fingerprint: another frame, not a copy.
        XCTAssertTrue(DuplicateMatcher.group([asset, file], hashes: ["a": 0xAAAA, "f": 0xAA00]).isEmpty, "4 bits apart")
        XCTAssertTrue(DuplicateMatcher.group([asset, file], hashes: [
            "a": ImageHash(d: 0xAAAA, a: 0), "f": ImageHash(d: 0xAAAA, a: 0xFF)]).isEmpty, "second check rejects")
    }

    func testRawAndJpegExportOfSameShot() {
        let raw = info("r", paths: ["/c/dsc_1.arw"], names: ["dsc_1.arw"], second: 20, camera: "A7", w: 6000, h: 4000)
        let jpg = info("j", paths: ["/e/dsc_1.jpg"], names: ["dsc_1.jpg"], second: 20, camera: "A7", w: 3000, h: 2000)
        XCTAssertEqual(DuplicateMatcher.group([raw, jpg], hashes: ["r": 9, "j": 9]).count, 1)
    }

    func testSameFormatNeedsCopyLikeName() {
        func pair(_ n1: String, _ n2: String) -> Int {
            DuplicateMatcher.group([info("1", names: [n1], second: 3, w: 4000, h: 3000),
                                    info("2", names: [n2], second: 3, w: 4000, h: 3000)], hashes: ["1": 1, "2": 1]).count
        }
        XCTAssertEqual(pair("img_1.jpg", "img_2.jpg"), 0)
        XCTAssertEqual(pair("img_1.jpg", "img_1 copy.jpg"), 1)
        XCTAssertEqual(pair("img_1.jpg", "img_1-1.jpg"), 1)
        XCTAssertEqual(pair("img_1.jpg", "img_1_edit.jpg"), 1)
        XCTAssertEqual(pair("img_1.jpg", "img_1-export.jpg"), 1)
        XCTAssertEqual(pair("img_1.jpg", "img_12.jpg"), 0, "a longer number is another photo")
    }

    func testPerceptualHashSurvivesDownscaling() throws {
        func image(width: Int, height: Int, invert: Bool) throws -> CGImage {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for x in 0..<8 {
                let level = CGFloat((x * 37 + 20) % 255) / 255
                ctx.setFillColor(gray: invert ? 1 - level : level, alpha: 1)
                ctx.fill(CGRect(x: x * width / 8, y: 0, width: width / 8 + 1, height: height))
            }
            return try XCTUnwrap(ctx.makeImage())
        }
        let big = try XCTUnwrap(PerceptualHash.dHash(try image(width: 800, height: 600, invert: false)))
        let small = try XCTUnwrap(PerceptualHash.dHash(try image(width: 200, height: 150, invert: false)))
        let other = try XCTUnwrap(PerceptualHash.dHash(try image(width: 800, height: 600, invert: true)))
        XCTAssertLessThanOrEqual(PerceptualHash.distance(big, small), DuplicateMatcher.maxHashDistance)
        XCTAssertGreaterThan(PerceptualHash.distance(big, other), DuplicateMatcher.maxHashDistance)
    }

    func testScannerHashesOnlyCandidates() async {
        let items = [fileItem("A", ext: "heic"), fileItem("B"), fileItem("C", ext: "heic")]
        let table: [String: DuplicateInfo] = [
            "a": info("", second: 1, camera: "X", w: 600, h: 400),
            "b": info("", second: 1, camera: "X", w: 300, h: 200),
            "c": info("", second: 2, camera: "X", w: 600, h: 400),
        ]
        let hashed = HashedIDs()
        var p = providers(table, hashes: ["a": 5, "b": 5, "c": 5])
        let inner = p.hashes
        p.hashes = { items in
            hashed.add(items.map(\.baseName))
            return await inner(items)
        }
        let result = await DuplicateScanner.scan(items: items, providers: p)
        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(hashed.names, ["A", "B"])
    }

    // MARK: Keep preference

    func testKeepPreferenceOrder() {
        var numbered = fileItem("numbered"); numbered.postOrder = 3
        var rated = fileItem("rated"); rated.rating = 2
        let big = fileItem("big"), small = fileItem("small")
        let raw = fileItem("raw", raw: true), jpg = fileItem("jpg")
        let export = fileItem("shot-export"), original = fileItem("shot")
        let early = fileItem("early"), late = fileItem("late")
        let sizes: [String: Int] = ["big": 6000 * 4000, "small": 3000 * 2000, "raw": 100, "jpg": 100]
        let infos = Dictionary(uniqueKeysWithValues: [numbered, rated, big, small, raw, jpg, export, original, early, late].map {
            ($0.id, DuplicateInfo(id: $0.id, width: sizes[$0.baseName] ?? 100, height: 1))
        })
        func rank(_ items: [CardItem], added: [String: Int] = [:]) -> [String] {
            DuplicateRanking.ranked(items.map(\.id), items: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }),
                                    infos: infos, addedIndex: added).map { $0.replacingOccurrences(of: "card|", with: "") }
        }
        XCTAssertEqual(rank([rated, big, numbered]).first, "numbered", "number beats marks and size")
        XCTAssertEqual(rank([big, rated]).first, "rated", "marks beat resolution")
        XCTAssertEqual(rank([small, big]).first, "big", "resolution")
        XCTAssertEqual(rank([jpg, raw]).first, "raw", "RAW over JPEG at equal size")
        XCTAssertEqual(rank([export, original]).first, "shot", "original over export")
        XCTAssertEqual(rank([late, early], added: ["card|early": 0, "card|late": 5]).first, "early", "earlier added")
    }

    func testReviewPlanPreselectsBestAndSwitchesKeep() {
        var a = fileItem("a"); a.rating = 3
        let b = fileItem("b"), c = fileItem("c")
        let infos = Dictionary(uniqueKeysWithValues: [a, b, c].map { ($0.id, DuplicateInfo(id: $0.id, width: 10, height: 10)) })
        var groups = DuplicateReviewPlan.build(
            groups: [DuplicateGroup(kind: .exact, ids: [b.id, a.id, c.id]), DuplicateGroup(kind: .sameContent, ids: ["x", "y"])],
            items: [a, b, c], infos: infos)
        XCTAssertEqual(groups[0].keepID, a.id)
        XCTAssertEqual(Set(groups[0].removeIDs), [b.id, c.id])
        XCTAssertEqual(DuplicateReviewPlan.removalCount(groups), 2 + 1)   // first group removes two, the second one

        groups[0].keepID = b.id
        XCTAssertEqual(Set(groups[0].removeIDs), [a.id, c.id])
        groups[0].keepID = nil   // keep both
        XCTAssertTrue(groups[0].removeIDs.isEmpty)
        XCTAssertEqual(DuplicateReviewPlan.resolutions(groups).count, 1)

        // Filtered to just-added photos.
        let only = DuplicateReviewPlan.build(groups: [DuplicateGroup(kind: .exact, ids: [a.id, b.id]), DuplicateGroup(kind: .exact, ids: ["x", "y"])],
                                             items: [a, b], infos: infos, only: [b.id])
        XCTAssertEqual(only.count, 1)
    }

    // MARK: Merge

    func testMergeMarksKeepsKeptValuesAndFillsGaps() {
        var kept = fileItem("kept"); kept.rating = 0; kept.label = .blue
        var r1 = fileItem("r1"); r1.rating = 4; r1.flag = .pick; r1.label = .red
        var r2 = fileItem("r2"); r2.rating = 2; r2.flag = .reject
        let marks = DuplicateMerge.merged(kept: kept, removed: [r1, r2])
        XCTAssertEqual(marks.rating, 4)
        XCTAssertEqual(marks.flag, .pick)
        XCTAssertEqual(marks.label, .blue, "kept photo's own label wins")

        var rated = kept; rated.rating = 1
        XCTAssertEqual(DuplicateMerge.merged(kept: rated, removed: [r1]).rating, 1)
    }

    func testNumbersTransferAndCloseUp() {
        // 1 a, 2 b(dup of d), 3 c, 4 d, 5 e: keep d (no number... it has 4).
        let order = ["a": 1, "b": 2, "c": 3, "d": 4, "e": 5]
        // Kept has a number: removed one drops out, the rest closes up.
        XCTAssertEqual(DuplicateMerge.numbers(after: [DuplicateResolution(keep: "d", remove: ["b"])], order: order),
                       ["a": 1, "c": 2, "d": 3, "e": 4])
        // Kept has none: it takes the removed photo's place.
        let order2 = ["a": 1, "b": 2, "c": 3]
        XCTAssertEqual(DuplicateMerge.numbers(after: [DuplicateResolution(keep: "k", remove: ["b"])], order: order2),
                       ["a": 1, "k": 2, "c": 3])
        // Nothing numbered: nothing appears.
        XCTAssertEqual(DuplicateMerge.numbers(after: [DuplicateResolution(keep: "k", remove: ["z"])], order: [:]), [:])
    }

    // MARK: Removal from the project only

    func testResolveRemovesFromProjectOnlyAndMergesMarks() async throws {
        let (library, _) = try makeLibrary()
        let dir = try makeFolder(["A.JPG", "B.JPG", "C.JPG"])
        let project = library.createProject(named: "Dups")
        _ = await library.addFiles([dir], to: project)
        await library._openProjectForTesting(project)
        XCTAssertEqual(library.items.count, 3)
        let id = { (name: String) in self.library(library, id: name) }
        let a = id("A"), b = id("B"), c = id("C")

        library.setRating(4, for: a)
        library.setFlag(.pick, for: a)
        library.setLabel(.red, for: a)
        library.setPostOrderSequence([a, c])   // A = 1, C = 2

        let removed = library.resolveDuplicates([DuplicateResolution(keep: b, remove: [a])])
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(project.itemIDs.contains(a))
        XCTAssertNil(library.item(id: a))
        let kept = try XCTUnwrap(library.item(id: b))
        XCTAssertEqual(kept.rating, 4)
        XCTAssertEqual(kept.flag, .pick)
        XCTAssertEqual(kept.label, .red)
        XCTAssertEqual(kept.postOrder, 1, "kept photo takes the removed photo's place")
        XCTAssertEqual(library.item(id: c)?.postOrder, 2)
        XCTAssertEqual(Set(project.postOrder.values), [1, 2])
        // Files are untouched.
        for name in ["A.JPG", "B.JPG", "C.JPG"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
    }

    private func library(_ library: Library, id base: String) -> String {
        library.items.first { $0.baseName == base }!.id
    }

    func testResolveKeepsNumbersGaplessWhenBothNumbered() async throws {
        let (library, _) = try makeLibrary()
        let dir = try makeFolder(["A.JPG", "B.JPG", "C.JPG", "D.JPG"])
        let project = library.createProject(named: "Dups")
        _ = await library.addFiles([dir], to: project)
        await library._openProjectForTesting(project)
        let a = self.library(library, id: "A"), b = self.library(library, id: "B")
        let c = self.library(library, id: "C"), d = self.library(library, id: "D")
        library.setPostOrderSequence([a, b, c, d])
        library.resolveDuplicates([DuplicateResolution(keep: c, remove: [b])])
        XCTAssertEqual(project.postOrder[a], 1)
        XCTAssertEqual(project.postOrder[c], 2)
        XCTAssertEqual(project.postOrder[d], 3)
        XCTAssertNil(project.postOrder[b])
    }

    // MARK: Add paths

    func testAddFilesSkipsSameFileAddedThroughAnotherDoor() async throws {
        let (library, _) = try makeLibrary()
        let dir = try makeFolder(["IMG_0001.JPG", "IMG_0002.JPG"])
        let project = library.createProject(named: "Doors")
        let first = await library.addFiles([dir], to: project)           // whole folder: one session
        XCTAssertEqual(first.added, 2)
        let second = await library.addFiles([dir.appendingPathComponent("IMG_0001.JPG")], to: project)   // single file: another session
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.duplicates, 1)
        XCTAssertEqual(second.note, "No photos added · 1 already in project")
        XCTAssertEqual(project.itemIDs.count, 2)
    }

    func testAddFilesAddsSameContentCandidateAndOffersReview() async throws {
        let (library, _) = try makeLibrary()
        let dir = try makeFolder(["IMG_0001.HEIC", "IMG_0001_export.JPG", "IMG_0002.JPG"])
        let project = library.createProject(named: "Candidates")
        library.duplicateProviders = providers([
            "img_0001": info("", second: 100, camera: "X", w: 4000, h: 3000),
            "img_0001_export": info("", second: 100, camera: "X", w: 1600, h: 1200),
            "img_0002": info("", second: 200, camera: "X", w: 4000, h: 3000),
        ], hashes: ["img_0001": 7, "img_0001_export": 7, "img_0002": 99])
        _ = await library.addFiles([dir.appendingPathComponent("IMG_0001.HEIC"), dir.appendingPathComponent("IMG_0002.JPG")], to: project)
        let result = await library.addFiles([dir.appendingPathComponent("IMG_0001_export.JPG")], to: project)
        XCTAssertEqual(result.added, 1, "same-content candidates are added")
        XCTAssertEqual(result.possibleDuplicates, 1)
        XCTAssertEqual(result.note, "Added 1 photo · 1 possible duplicate")
        await library._openProjectForTesting(project)
        XCTAssertEqual(library.items.count, 3)
        let exportID = self.library(library, id: "IMG_0001_export")
        XCTAssertEqual(library.duplicateReviewIDs, [exportID])
        XCTAssertEqual(library.infoNote, result.note)
    }

    func testAddSelectionSkipsExactCopiesOfMembers() async throws {
        let (library, _) = try makeLibrary()
        let project = library.createProject(named: "Pick")
        let member = fileItem("IMG_1", key: "cardA")
        let sameFileOtherSession = fileItem("IMG_1", key: "files-z")   // same path
        let other = fileItem("IMG_2", key: "files-z")
        library.duplicateProviders = providers([:])
        library.add(ids: [member.id], to: project)
        library._setItemsForTesting([member, sameFileOtherSession, other])
        library._setOpenedProjectForTesting(project)
        library.selection = [member.id, sameFileOtherSession.id, other.id]

        let result = await library.addSelectionToProject(project)
        XCTAssertEqual(result.duplicates, 2, "one by id, one by path")
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(Set(project.itemIDs), [member.id, other.id])
        XCTAssertEqual(result.note, "Added 1 photo · 2 already in project")
    }

    func testScreenFindsPhotosAssetAlreadyThereAsFile() async throws {
        let (library, _) = try makeLibrary()
        let project = library.createProject(named: "Mixed")
        let file = fileItem("IMG_1234", ext: "heic", key: "cardA")
        let asset = assetItem("ABC-1/L0/001")
        library.duplicateProviders = DuplicateProviders(
            infos: { items, _ in
                Dictionary(uniqueKeysWithValues: items.map { item in
                    var i = DuplicateInfo.base(of: item)
                    i.captureSecond = 42; i.width = 4032; i.height = 3024
                    if item.assetLocalID != nil { i.fileNames = ["img_1234.heic"] }
                    return (item.id, i)
                })
            },
            hashes: { _ in [:] })
        library.add(ids: [file.id], to: project)
        library._setItemsForTesting([file])
        library._setOpenedProjectForTesting(project)
        let screen = await library.screenNewPhotos([asset], for: project)
        XCTAssertEqual(screen.dropped, [asset.id])
        XCTAssertTrue(screen.review.isEmpty)
    }
}

private final class HashedIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Set<String>()
    func add(_ names: [String]) { lock.lock(); all.formUnion(names); lock.unlock() }
    var names: Set<String> { lock.lock(); defer { lock.unlock() }; return all }
}
