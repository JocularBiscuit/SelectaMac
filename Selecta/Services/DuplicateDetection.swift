import Foundation
import CoreGraphics
import ImageIO

// Duplicate detection inside a project.
//
// Two kinds:
//  - exact: the same photo twice. Same Photos asset, same file path, or the
//    same shot as a file and as a Photos asset (original filename + capture
//    second + pixel size).
//  - same content: one shot stored twice in a different form (HEIC original
//    and an exported JPG, RAW and its JPEG export, a Photos asset and an
//    exported file, a file and its "copy"). Same capture second, compatible
//    camera, aspect ratio within 1%, and two near-identical perceptual
//    hashes (dHash and aHash, distance <= 2). Series and bursts (separate
//    Photos assets, or shared burst id) are never duplicates.
//
// Everything that decides is pure (`DuplicateMatcher`, `DuplicateRanking`,
// `DuplicateReviewPlan`) so it is testable without Photos or files. Reading
// metadata and thumbnails lives in `DuplicateProviders`.

// MARK: - Facts

/// What matching needs to know about one photo.
struct DuplicateInfo: Equatable, Sendable {
    var id: String
    /// Lowercased Photos local identifier.
    var assetKey: String?
    /// Standardized, lowercased paths of the photo's files.
    var filePaths: Set<String> = []
    /// Lowercased original filenames, with extension.
    var fileNames: Set<String> = []
    /// Capture time floored to the second (EXIF / PHAsset creation date).
    var captureSecond: Int64?
    var camera: String?
    var width = 0
    var height = 0
    var isVideo = false
    /// iPhone burst identifier (PHAsset.burstIdentifier).
    var burstID: String?

    init(id: String, assetKey: String? = nil, filePaths: Set<String> = [], fileNames: Set<String> = [],
         captureSecond: Int64? = nil, camera: String? = nil, width: Int = 0, height: Int = 0, isVideo: Bool = false,
         burstID: String? = nil) {
        self.id = id
        self.assetKey = assetKey
        self.filePaths = filePaths
        self.fileNames = fileNames
        self.captureSecond = captureSecond
        self.camera = camera
        self.width = width
        self.height = height
        self.isVideo = isVideo
        self.burstID = burstID
    }

    var hasSize: Bool { width > 0 && height > 0 }
    var pixelCount: Int { width * height }

    /// The facts that need no I/O: where the photo lives.
    static func base(of item: CardItem) -> DuplicateInfo {
        var info = DuplicateInfo(id: item.id)
        info.assetKey = item.assetLocalID?.lowercased()
        info.camera = item.camera
        info.isVideo = item.kind == .video
        for url in [item.rawURL, item.jpegURL, item.videoURL].compactMap({ $0 }) {
            info.filePaths.insert(url.standardizedFileURL.path.lowercased())
            info.fileNames.insert(url.lastPathComponent.lowercased())
        }
        return info
    }

    static func second(of date: Date) -> Int64 { Int64(date.timeIntervalSince1970.rounded(.down)) }
}

enum DuplicateKind: Sendable { case exact, sameContent }

struct DuplicateGroup: Equatable, Sendable {
    var kind: DuplicateKind
    var ids: [String]
    /// The members that are exact copies of each other (two or more each).
    /// For an `.exact` group that is everyone; a `.sameContent` group can
    /// hold exact pairs inside it.
    var exactParts: [[String]] = []
}

// MARK: - Matching

enum DuplicateMatcher {
    /// Aspect ratios (long side / short side) within this relative distance
    /// count as the same framing, so downscaled exports still match.
    static let aspectTolerance = 0.01
    /// dHash and aHash distance (of 64 bits each) up to which two thumbnails
    /// are one image. Tight on purpose: a burst or quick series differs by
    /// more than this, a re-encoded copy does not.
    static let maxHashDistance = 2

    private static let copyMarker = try! NSRegularExpression(
        pattern: #"^([ _-]*(\(\d+\)|copy( \d+)?|edit(ed)?|export(ed)?|small|web)|[ _-]+\d{1,2})$"#)

    private struct UnionFind {
        var parent: [Int]
        init(_ count: Int) { parent = Array(0..<count) }
        mutating func find(_ i: Int) -> Int {
            var root = i
            while parent[root] != root { root = parent[root] }
            var cur = i
            while parent[cur] != root { let next = parent[cur]; parent[cur] = root; cur = next }
            return root
        }
        mutating func union(_ a: Int, _ b: Int) -> Bool {
            let ra = find(a), rb = find(b)
            guard ra != rb else { return false }
            parent[max(ra, rb)] = min(ra, rb)
            return true
        }
    }

    static func sameSize(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        guard a.hasSize, b.hasSize else { return false }
        return (a.width == b.width && a.height == b.height) || (a.width == b.height && a.height == b.width)
    }

    static func similarAspect(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        guard a.hasSize, b.hasSize else { return false }
        let ra = Double(max(a.width, a.height)) / Double(min(a.width, a.height))
        let rb = Double(max(b.width, b.height)) / Double(min(b.width, b.height))
        return abs(ra - rb) / max(ra, rb) <= aspectTolerance
    }

    /// Same camera, or one side unknown (Photos assets carry no camera model
    /// without downloading the original; the hash decides then).
    static func compatibleCamera(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        guard let ca = a.camera?.lowercased(), let cb = b.camera?.lowercased() else { return true }
        return ca == cb
    }

    static func isExact(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        if let x = a.assetKey, x == b.assetKey { return true }
        if !a.filePaths.isDisjoint(with: b.filePaths) { return true }
        guard let sa = a.captureSecond, sa == b.captureSecond else { return false }
        return !a.fileNames.isDisjoint(with: b.fileNames) && sameSize(a, b)
    }

    private static func extensions(_ info: DuplicateInfo) -> Set<String> {
        Set(info.fileNames.compactMap { name -> String? in
            let ext = (name as NSString).pathExtension.lowercased()
            return ext.isEmpty ? nil : (ext == "jpeg" ? "jpg" : ext)
        })
    }

    private static func stems(_ info: DuplicateInfo) -> Set<String> {
        Set(info.fileNames.map { ($0 as NSString).deletingPathExtension.lowercased() })
    }

    /// One stem is the other plus a copy / export marker (" copy", "-1",
    /// "_edit", "-export" ...).
    static func looksLikeCopy(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        func isCopy(_ long: String, of short: String) -> Bool {
            guard long.count > short.count, long.hasPrefix(short) else { return false }
            let rest = String(long.dropFirst(short.count))
            return copyMarker.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) != nil
        }
        for x in stems(a) { for y in stems(b) where isCopy(x, of: y) || isCopy(y, of: x) { return true } }
        return false
    }

    /// Stored in a different form: other source (Photos vs file), other
    /// format, or a name that looks like a copy of the other.
    static func differentForm(_ a: DuplicateInfo, _ b: DuplicateInfo) -> Bool {
        if (a.assetKey == nil) != (b.assetKey == nil) { return true }
        let ea = extensions(a), eb = extensions(b)
        if !ea.isEmpty, !eb.isEmpty, ea != eb { return true }
        return looksLikeCopy(a, b)
    }

    static func isSameContent(_ a: DuplicateInfo, _ b: DuplicateInfo, hashes: [String: ImageHash]?) -> Bool {
        guard !a.isVideo, !b.isVideo,
              let sa = a.captureSecond, sa == b.captureSecond,
              compatibleCamera(a, b), similarAspect(a, b) else { return false }
        // Two separate Photos assets are different shots, never one stored twice.
        if a.assetKey != nil, b.assetKey != nil { return false }
        // Burst frames are never duplicates of each other.
        if a.burstID != nil, b.burstID != nil { return false }
        guard differentForm(a, b) else { return false }
        if let hashes {
            guard let ha = hashes[a.id], let hb = hashes[b.id] else { return false }
            return PerceptualHash.distance(ha.d, hb.d) <= maxHashDistance
                && PerceptualHash.distance(ha.a, hb.a) <= maxHashDistance
        }
        return true
    }

    /// Groups of two or more. `hashes == nil` matches on metadata alone (used
    /// to find which photos are worth hashing); otherwise both photos need a
    /// hash within `maxHashDistance`. A group is `.exact` when only exact
    /// links join it, `.sameContent` as soon as one other link does.
    static func group(_ infos: [DuplicateInfo], hashes: [String: ImageHash]?) -> [DuplicateGroup] {
        guard infos.count > 1 else { return [] }
        var uf = UnionFind(infos.count)
        var exactOnly = UnionFind(infos.count)
        var fuzzy = Set<Int>()   // photos joined by a same-content link

        // Exact: shared asset or path, then filename + second + size.
        var byKey: [String: Int] = [:]
        for (i, info) in infos.enumerated() {
            var keys = info.filePaths.map { "p:" + $0 }
            if let asset = info.assetKey { keys.append("a:" + asset) }
            for key in keys {
                if let j = byKey[key] { _ = uf.union(i, j); _ = exactOnly.union(i, j) } else { byKey[key] = i }
            }
        }
        var buckets: [Int64: [Int]] = [:]
        for (i, info) in infos.enumerated() {
            if let s = info.captureSecond { buckets[s, default: []].append(i) }
        }
        for indices in buckets.values where indices.count > 1 {
            for x in 0..<indices.count {
                for y in (x + 1)..<indices.count {
                    let i = indices[x], j = indices[y]
                    if uf.find(i) != uf.find(j), isExact(infos[i], infos[j]) { _ = uf.union(i, j); _ = exactOnly.union(i, j) }
                }
            }
        }
        // Same content: only pairs not already one cluster.
        for indices in buckets.values where indices.count > 1 {
            for x in 0..<indices.count {
                for y in (x + 1)..<indices.count {
                    let i = indices[x], j = indices[y]
                    guard uf.find(i) != uf.find(j), isSameContent(infos[i], infos[j], hashes: hashes) else { continue }
                    _ = uf.union(i, j)
                    fuzzy.insert(i); fuzzy.insert(j)
                }
            }
        }

        var clusters: [Int: [Int]] = [:]
        for i in infos.indices { clusters[uf.find(i), default: []].append(i) }
        return clusters.filter { $0.value.count > 1 }
            .sorted { $0.key < $1.key }
            .map { root, members in
                var parts: [Int: [String]] = [:]
                for m in members { parts[exactOnly.find(m), default: []].append(infos[m].id) }
                return DuplicateGroup(
                    kind: members.contains(where: fuzzy.contains) ? .sameContent : .exact,
                    ids: members.map { infos[$0].id },
                    exactParts: parts.filter { $0.value.count > 1 }.sorted { $0.key < $1.key }.map(\.value)
                )
            }
    }

    /// Photos worth hashing: members of a metadata-only same-content group.
    static func hashCandidates(_ infos: [DuplicateInfo]) -> Set<String> {
        var out = Set<String>()
        for g in group(infos, hashes: nil) where g.kind == .sameContent { out.formUnion(g.ids) }
        return out
    }
}

// MARK: - Perceptual hash

/// Two small fingerprints of one image: difference hash and average hash.
struct ImageHash: Equatable, Sendable, ExpressibleByIntegerLiteral {
    var d: UInt64
    var a: UInt64
    init(d: UInt64, a: UInt64) { self.d = d; self.a = a }
    /// Both fingerprints the same value (handy in tests).
    init(integerLiteral value: UInt64) { d = value; a = value }
}

enum PerceptualHash {
    /// 64-bit average hash: the image as 8x8 grey, one bit per "pixel
    /// brighter than the mean".
    static func aHash(_ image: CGImage) -> UInt64? {
        let n = 8
        var pixels = [UInt8](repeating: 0, count: n * n)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        let mean = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        var hash: UInt64 = 0
        for (i, p) in pixels.enumerated() where Int(p) > mean { hash |= 1 << UInt64(i) }
        return hash
    }

    /// 64-bit difference hash: the image as 9x8 grey, one bit per
    /// "left pixel brighter than its right neighbour".
    static func dHash(_ image: CGImage) -> UInt64? {
        let w = 9, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var hash: UInt64 = 0
        var bit: UInt64 = 1
        for y in 0..<h {
            for x in 0..<(w - 1) {
                if pixels[y * w + x] > pixels[y * w + x + 1] { hash |= bit }
                bit <<= 1
            }
        }
        return hash
    }

    static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}

// MARK: - Which one to keep

enum DuplicateRanking {
    static func hasMarks(_ item: CardItem) -> Bool {
        item.rating > 0 || item.flag != .none || item.label != nil
    }

    static func isRaw(_ item: CardItem) -> Bool {
        item.kind == .rawPlusJpeg || item.kind == .rawOnly || item.assetIsRaw == true
    }

    /// Originals: Photos assets and files named like the camera wrote them.
    /// Exports are recognisable by an export-ish folder or filename suffix.
    static func isOriginal(_ item: CardItem) -> Bool {
        if item.assetLocalID != nil { return true }
        if item.rawURL != nil { return true }
        let base = item.baseName.lowercased()
        for marker in ["-edit", "_edit", "-export", "_export", "-exported", "_exported", " copy", "-small", "_small", "-web", "_web"]
            where base.hasSuffix(marker) { return false }
        let folder = item.directoryURL?.lastPathComponent.lowercased() ?? ""
        return !["export", "exports", "exported"].contains(folder)
    }

    /// Best first: has posting number, has rating / flag / label, higher
    /// resolution, RAW over JPEG, original over export, added earlier.
    static func ranked(_ ids: [String], items: [String: CardItem], infos: [String: DuplicateInfo],
                       addedIndex: [String: Int]) -> [String] {
        func score(_ id: String) -> (Int, Int, Int, Int, Int, Int) {
            let item = items[id]
            return (
                item?.postOrder != nil ? 1 : 0,
                item.map(hasMarks) == true ? 1 : 0,
                infos[id]?.pixelCount ?? 0,
                item.map(isRaw) == true ? 1 : 0,
                item.map(isOriginal) == true ? 1 : 0,
                -(addedIndex[id] ?? Int.max / 2)
            )
        }
        return ids.sorted { a, b in
            let sa = score(a), sb = score(b)
            if sa != sb { return sa > sb }
            return a < b
        }
    }
}

// MARK: - Review plan (what the sheet shows and decides)

struct DuplicateResolution: Equatable, Sendable {
    var keep: String
    var remove: [String]
}

struct DuplicateReviewGroup: Identifiable, Equatable, Sendable {
    let id: Int
    var kind: DuplicateKind
    /// Best first.
    var ids: [String]
    /// The one that stays; nil = keep all of them.
    var keepID: String?

    var removeIDs: [String] { keepID == nil ? [] : ids.filter { $0 != keepID } }
}

enum DuplicateReviewPlan {
    /// Ranked groups with the best photo pre-selected. `only` limits the list
    /// to groups containing one of those ids (the photos that were just added).
    static func build(groups: [DuplicateGroup], items: [CardItem], infos: [String: DuplicateInfo],
                      only: Set<String>? = nil) -> [DuplicateReviewGroup] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var added: [String: Int] = [:]
        for (i, item) in items.enumerated() { added[item.id] = i }
        var out: [DuplicateReviewGroup] = []
        for group in groups {
            if let only, group.ids.allSatisfy({ !only.contains($0) }) { continue }
            let ranked = DuplicateRanking.ranked(group.ids, items: byID, infos: infos, addedIndex: added)
            out.append(DuplicateReviewGroup(id: out.count, kind: group.kind, ids: ranked, keepID: ranked.first))
        }
        return out
    }

    static func resolutions(_ groups: [DuplicateReviewGroup]) -> [DuplicateResolution] {
        groups.compactMap { g in
            guard let keep = g.keepID, !g.removeIDs.isEmpty else { return nil }
            return DuplicateResolution(keep: keep, remove: g.removeIDs)
        }
    }

    static func removalCount(_ groups: [DuplicateReviewGroup]) -> Int {
        groups.reduce(0) { $0 + $1.removeIDs.count }
    }
}

// MARK: - Marks and numbers merged onto the kept photo

enum DuplicateMerge {
    struct Marks: Equatable {
        var rating: Int
        var flag: Flag
        var label: ColorLabel?
    }

    /// The kept photo's own value wins; each empty field takes the first
    /// value found on the removed photos (best-ranked first).
    static func merged(kept: CardItem, removed: [CardItem]) -> Marks {
        var marks = Marks(rating: kept.rating, flag: kept.flag, label: kept.label)
        if marks.rating == 0 { marks.rating = removed.map(\.rating).max() ?? 0 }
        if marks.flag == .none { marks.flag = removed.first { $0.flag != .none }?.flag ?? .none }
        if marks.label == nil { marks.label = removed.first { $0.label != nil }?.label }
        return marks
    }

    /// The project's numbers after resolving: a kept photo without a number
    /// takes the lowest number a removed photo had (its place in the order),
    /// removed photos drop out, the rest closes up to 1…N.
    static func numbers(after resolutions: [DuplicateResolution], order: [String: Int]) -> [String: Int] {
        var order = order
        var removedAll = Set<String>()
        for r in resolutions {
            if order[r.keep] == nil, let first = r.remove.compactMap({ order[$0] }).min() {
                order[r.keep] = first
            }
            removedAll.formUnion(r.remove)
        }
        for id in removedAll { order[id] = nil }
        var out: [String: Int] = [:]
        for (index, entry) in order.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }).enumerated() {
            out[entry.key] = index + 1
        }
        return out
    }
}

// MARK: - Reading facts

/// Where facts and hashes come from. `live` reads files with ImageIO,
/// Photos assets from PhotoKit and thumbnails from the thumbnail store;
/// tests pass fakes.
struct DuplicateProviders: Sendable {
    /// Facts for these photos. `needsAssetNames`: also read Photos original
    /// filenames (only worth it when files and assets are mixed).
    var infos: @Sendable (_ items: [CardItem], _ needsAssetNames: Bool) async -> [String: DuplicateInfo]
    var hashes: @Sendable (_ items: [CardItem]) async -> [String: ImageHash]

    static let live = DuplicateProviders(
        infos: { items, needsNames in await DuplicateLive.infos(items, needsAssetNames: needsNames) },
        hashes: { items in await DuplicateLive.hashes(items) }
    )
}

private final class DuplicateCache: @unchecked Sendable {
    static let shared = DuplicateCache()
    private let lock = NSLock()
    private var infos: [String: DuplicateInfo] = [:]
    private var hashes: [String: ImageHash] = [:]

    /// A key that changes when the photo behind an id does.
    static func key(_ item: CardItem) -> String {
        "\(item.id)|\(item.previewURL?.path ?? "")|\(item.totalSize)|\(item.assetLocalID ?? "")"
    }
    func info(_ key: String) -> DuplicateInfo? { lock.lock(); defer { lock.unlock() }; return infos[key] }
    func hash(_ key: String) -> ImageHash? { lock.lock(); defer { lock.unlock() }; return hashes[key] }
    func store(info: DuplicateInfo, key: String) { lock.lock(); infos[key] = info; lock.unlock() }
    func store(hash: ImageHash, key: String) { lock.lock(); hashes[key] = hash; lock.unlock() }
}

private enum DuplicateLive {
    static func infos(_ items: [CardItem], needsAssetNames: Bool) async -> [String: DuplicateInfo] {
        var out: [String: DuplicateInfo] = [:]
        var assets: [CardItem] = []
        var files: [CardItem] = []
        for item in items {
            if let cached = DuplicateCache.shared.info(DuplicateCache.key(item)),
               !(needsAssetNames && item.assetLocalID != nil && cached.fileNames.isEmpty) {
                out[item.id] = cached
            } else if item.assetLocalID != nil { assets.append(item) } else { files.append(item) }
        }

        if !assets.isEmpty {
            let ids = assets.compactMap(\.assetLocalID)
            let facts = await Task.detached(priority: .userInitiated) {
                PhotoLibrarySource.shared.duplicateFacts(for: ids, includeFilenames: needsAssetNames)
            }.value
            for item in assets {
                var info = DuplicateInfo.base(of: item)
                if let fact = facts[item.assetLocalID ?? ""] {
                    info.captureSecond = fact.creationDate.map(DuplicateInfo.second(of:))
                    info.width = fact.width
                    info.height = fact.height
                    info.isVideo = fact.isVideo
                    info.burstID = fact.burstID
                    info.fileNames = Set(fact.filenames.map { $0.lowercased() })
                }
                if info.captureSecond == nil { info.captureSecond = DuplicateInfo.second(of: item.fileDate) }
                DuplicateCache.shared.store(info: info, key: DuplicateCache.key(item))
                out[item.id] = info
            }
        }

        // Files: a few metadata reads at a time.
        var index = 0
        while index < files.count {
            let chunk = Array(files[index..<min(index + 6, files.count)])
            index += chunk.count
            let read = await withTaskGroup(of: DuplicateInfo.self) { group -> [String: DuplicateInfo] in
                for item in chunk {
                    group.addTask {
                        var info = DuplicateInfo.base(of: item)
                        if info.isVideo == false, let url = item.previewURL {
                            let meta = await ThumbnailStore.metadata(for: url)
                            info.captureSecond = meta.captureDate.map(DuplicateInfo.second(of:))
                            if let size = meta.pixelSize { info.width = Int(size.width); info.height = Int(size.height) }
                            if let model = meta.cameraModel { info.camera = model }
                        }
                        return info
                    }
                }
                var all: [String: DuplicateInfo] = [:]
                for await info in group { all[info.id] = info }
                return all
            }
            for item in chunk {
                guard let info = read[item.id] else { continue }
                DuplicateCache.shared.store(info: info, key: DuplicateCache.key(item))
                out[item.id] = info
            }
        }
        return out
    }

    static func hashes(_ items: [CardItem]) async -> [String: ImageHash] {
        var out: [String: ImageHash] = [:]
        var index = 0
        while index < items.count, !Task.isCancelled {
            let chunk = Array(items[index..<min(index + 6, items.count)])
            index += chunk.count
            let found = await withTaskGroup(of: (String, ImageHash?).self) { group -> [(String, ImageHash?)] in
                for item in chunk {
                    group.addTask {
                        let key = DuplicateCache.key(item)
                        if let cached = DuplicateCache.shared.hash(key) { return (item.id, cached) }
                        guard let image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 240),
                              let cg = image.cgImageCompat, let d = PerceptualHash.dHash(cg),
                              let a = PerceptualHash.aHash(cg) else { return (item.id, nil) }
                        let hash = ImageHash(d: d, a: a)
                        DuplicateCache.shared.store(hash: hash, key: key)
                        return (item.id, hash)
                    }
                }
                var all: [(String, ImageHash?)] = []
                for await pair in group { all.append(pair) }
                return all
            }
            for (id, hash) in found { if let hash { out[id] = hash } }
        }
        return out
    }
}

// MARK: - Scanner

struct DuplicateProgress: Equatable, Sendable {
    enum Phase: Sendable { case reading, comparing }
    var phase: Phase
    var done: Int
    var total: Int
}

struct DuplicateScanResult: Sendable {
    var groups: [DuplicateGroup]
    var infos: [String: DuplicateInfo]
}

enum DuplicateScanner {
    /// Finds duplicate groups among `items`. Runs wherever it is awaited from
    /// (call it off the main actor): reads facts for every photo, groups them
    /// by capture second, and only hashes photos inside same-content
    /// candidate groups. `progress` is called as chunks finish.
    static func scan(
        items: [CardItem],
        providers: DuplicateProviders = .live,
        progress: @Sendable (DuplicateProgress) -> Void = { _ in }
    ) async -> DuplicateScanResult {
        let needsNames = items.contains { $0.assetLocalID != nil } && items.contains { $0.assetLocalID == nil }
        var infos: [String: DuplicateInfo] = [:]
        let chunk = 120
        var index = 0
        progress(DuplicateProgress(phase: .reading, done: 0, total: items.count))
        while index < items.count {
            if Task.isCancelled { return DuplicateScanResult(groups: [], infos: infos) }
            let part = Array(items[index..<min(index + chunk, items.count)])
            index += part.count
            infos.merge(await providers.infos(part, needsNames)) { a, _ in a }
            progress(DuplicateProgress(phase: .reading, done: index, total: items.count))
        }

        let ordered = items.compactMap { infos[$0.id] }
        let candidates = DuplicateMatcher.hashCandidates(ordered)
        var hashes: [String: ImageHash] = [:]
        if !candidates.isEmpty {
            let toHash = items.filter { candidates.contains($0.id) }
            progress(DuplicateProgress(phase: .comparing, done: 0, total: toHash.count))
            var h = 0
            while h < toHash.count {
                if Task.isCancelled { return DuplicateScanResult(groups: [], infos: infos) }
                let part = Array(toHash[h..<min(h + chunk, toHash.count)])
                h += part.count
                hashes.merge(await providers.hashes(part)) { a, _ in a }
                progress(DuplicateProgress(phase: .comparing, done: h, total: toHash.count))
            }
        }
        return DuplicateScanResult(groups: DuplicateMatcher.group(ordered, hashes: hashes), infos: infos)
    }
}
