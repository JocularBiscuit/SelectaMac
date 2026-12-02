import Foundation
import ImageIO
import CryptoKit
import Observation

// MARK: - Pure logic (unit-tested)

/// Cache file naming and staleness. A file is
/// `<idHash>-<stampHash>-<pixels>.jpg`; the stamp is the file's mtime+size or
/// the Photos asset's modification date, so an edited original produces a
/// different name and the old entry is treated as stale.
enum PreviewCacheKey {
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func fileStamp(modified: Date?, size: Int64) -> String {
        "f|\(Int((modified ?? .distantPast).timeIntervalSince1970))|\(size)"
    }

    static func assetStamp(modified: Date?) -> String {
        "a|\(Int((modified ?? .distantPast).timeIntervalSince1970))"
    }

    static func fileName(itemID: String, stamp: String, pixels: Int) -> String {
        "\(hash(itemID))-\(hash(stamp))-\(pixels).jpg"
    }

    struct Parsed: Equatable { var idHash: String; var stampHash: String; var pixels: Int }

    static func parse(_ fileName: String) -> Parsed? {
        let base = fileName.hasSuffix(".jpg") ? String(fileName.dropLast(4)) : fileName
        let parts = base.split(separator: "-")
        guard parts.count == 3, let px = Int(parts[2]) else { return nil }
        return Parsed(idHash: String(parts[0]), stampHash: String(parts[1]), pixels: px)
    }

    /// Fresh = same item, same stamp, and large enough for `minPixels`.
    static func isFresh(fileName: String, itemID: String, stamp: String, minPixels: Int) -> Bool {
        guard let p = parse(fileName) else { return false }
        return p.idHash == hash(itemID) && p.stampHash == hash(stamp) && p.pixels >= minPixels
    }
}

/// LRU eviction: drop least-recently-used files until the total fits the cap.
enum PreviewEviction {
    struct Entry: Equatable { var name: String; var size: Int64; var lastAccess: Date }

    static func plan(entries: [Entry], capBytes: Int64) -> [String] {
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > capBytes else { return [] }
        var doomed: [String] = []
        for entry in entries.sorted(by: { $0.lastAccess < $1.lastAccess }) {
            if total <= capBytes { break }
            doomed.append(entry.name)
            total -= entry.size
        }
        return doomed
    }
}

/// Which items to generate first: nearest the photo in focus, ties to the
/// later (newer) index. Pure index math so ordering is testable.
enum PreviewOrdering {
    static func prioritized(count: Int, focus: Int?) -> [Int] {
        guard count > 0 else { return [] }
        let f = min(max(focus ?? 0, 0), count - 1)
        return (0..<count).sorted {
            let da = abs($0 - f), db = abs($1 - f)
            return da != db ? da < db : $0 > $1
        }
    }
}

/// Pending generation work, ordered by priority (lower first, then FIFO).
struct PreviewJobQueue<Payload> {
    struct Job { var id: String; var priority: Int; var seq: Int; var payload: Payload }
    private(set) var jobs: [Job] = []
    private var nextSeq = 0

    var count: Int { jobs.count }
    func contains(_ id: String) -> Bool { jobs.contains { $0.id == id } }

    mutating func enqueue(id: String, priority: Int, payload: Payload) {
        guard !contains(id) else { return }
        jobs.append(Job(id: id, priority: priority, seq: nextSeq, payload: payload))
        nextSeq += 1
    }

    mutating func pop() -> Job? {
        guard let i = jobs.indices.min(by: {
            (jobs[$0].priority, jobs[$0].seq) < (jobs[$1].priority, jobs[$1].seq)
        }) else { return nil }
        return jobs.remove(at: i)
    }

    mutating func removeAll() { jobs.removeAll() }
}

// MARK: - Progress (UI)

/// Mutated on the main actor only; read by SwiftUI.
@Observable
final class PreviewProgress: @unchecked Sendable {
    var total = 0
    var done = 0
    var offline = 0       // Photos assets whose original could not be fetched
    var failed = 0        // files that could not be decoded
    var isRunning: Bool { done + offline + failed < total }
    var hasNote: Bool { offline + failed > 0 }

    func reset() { total = 0; done = 0; offline = 0; failed = 0 }
}

// MARK: - Cache

enum PreviewQuality: String {
    case fast, high
    static var current: PreviewQuality {
        PreviewQuality(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.previewQuality) ?? "") ?? .high
    }
}

/// Bridge-style background preview cache in Caches/Previews.
final class PreviewCache: @unchecked Sendable {
    static let shared = PreviewCache()

    let progress = PreviewProgress()

    private let dir: URL
    private let lock = NSLock()
    private var index: [String: (name: String, pixels: Int)] = [:]   // idHash -> file
    private var queue = PreviewJobQueue<CardItem>()
    private var known = Set<String>()        // ids queued/done/failed this session
    private var workers = 0
    private var paused = false
    private var generation = 0               // bumps on cancel so stale workers stop
    private var writes = 0
    static let maxWorkers = 2

    /// Long edge of generated previews, device pixels.
    private(set) var previewPixels = 2560

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = caches.appendingPathComponent("Previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            if let p = PreviewCacheKey.parse(name) { index[p.idHash] = (name, p.pixels) }
        }
    }

    var isEnabled: Bool { PreviewQuality.current == .high }

    var capBytes: Int64 {
        let gb = UserDefaults.standard.object(forKey: SettingsKeys.previewCacheCapGB) as? Int ?? 5
        return Int64(max(1, gb)) * 1_000_000_000
    }

    /// Screen-matched generation size, snapped to the sizing buckets.
    @MainActor func configure(screenLongSidePixels: CGFloat) {
        let b = ImageSizing.bucketed(screenLongSidePixels)
        previewPixels = min(max(b, 2560), 3072)
    }

    // MARK: Stamps

    func stamp(for item: CardItem) -> String? {
        if let assetID = item.assetLocalID {
            return PhotoLibrarySource.shared.modificationStamp(assetID: assetID)
        }
        guard let url = item.previewURL else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let attrs else { return nil }
        return PreviewCacheKey.fileStamp(modified: attrs[.modificationDate] as? Date,
                                         size: (attrs[.size] as? Int64) ?? 0)
    }

    // MARK: Lookup

    /// URL of a fresh cached preview with at least `minPixels`, if any.
    func freshURL(itemID: String, stamp: String, minPixels: Int) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = index[PreviewCacheKey.hash(itemID)],
              PreviewCacheKey.isFresh(fileName: entry.name, itemID: itemID, stamp: stamp, minPixels: minPixels)
        else { return nil }
        return dir.appendingPathComponent(entry.name)
    }

    /// Cached preview image, decoded from disk, or nil. `maxPixel` downsamples
    /// (filmstrip, grid); nil returns the stored size.
    func image(for item: CardItem, minPixels: Int, downsampleTo maxPixel: Int? = nil, cover: Bool = false) -> PlatformImage? {
        guard isEnabled, let stamp = stamp(for: item),
              let url = freshURL(itemID: item.id, stamp: stamp, minPixels: minPixels) else { return nil }
        var result: PlatformImage?
        if let maxPixel {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            var longSide = maxPixel
            if cover, let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                longSide = ImageSizing.coverLongSide(shortSide: maxPixel, width: w, height: h)
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: longSide
            ]
            result = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map { PlatformImage.fromCGImage($0) }
        } else if let data = try? Data(contentsOf: url) {
            result = PlatformImage(data: data)
        }
        if result != nil {   // LRU: touch on use
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return result
    }

    // MARK: Queue

    /// Queues previews for every item without a fresh one. Items nearest
    /// `focusID` go first. Safe to call repeatedly (open, add photos).
    func enqueue(items: [CardItem], focusID: String? = nil) {
        guard isEnabled else { return }
        let ordered = items.filter { $0.kind != .video }
        let focus = focusID.flatMap { id in ordered.firstIndex { $0.id == id } }
        let order = PreviewOrdering.prioritized(count: ordered.count, focus: focus)
        let px = previewPixels
        var added = 0
        lock.lock()
        for (rank, i) in order.enumerated() {
            let item = ordered[i]
            if known.contains(item.id) { continue }
            if let entry = index[PreviewCacheKey.hash(item.id)], entry.pixels >= px,
               let stamp = stamp(for: item),
               PreviewCacheKey.isFresh(fileName: entry.name, itemID: item.id, stamp: stamp, minPixels: px) {
                known.insert(item.id)
                continue
            }
            known.insert(item.id)
            queue.enqueue(id: item.id, priority: rank, payload: item)
            added += 1
        }
        lock.unlock()
        guard added > 0 else { return }
        Task { @MainActor in
            if !progress.isRunning { progress.reset() }
            progress.total += added
        }
        startWorkers()
    }

    /// Project closed: drop pending work (in-flight items finish quietly).
    func cancelAll() {
        lock.lock()
        queue.removeAll()
        known.removeAll()
        generation += 1
        lock.unlock()
        Task { @MainActor in progress.reset() }
    }

    func setPaused(_ value: Bool) {
        lock.lock(); paused = value; lock.unlock()
        if !value { startWorkers() }
    }

    private func startWorkers() {
        lock.lock()
        var starts = 0
        while workers < Self.maxWorkers, queue.count > starts, !paused {
            workers += 1; starts += 1
        }
        let gen = generation
        lock.unlock()
        for _ in 0..<starts {
            Task.detached(priority: .utility) { [self] in await work(generation: gen) }
        }
    }

    private func nextJob(generation gen: Int) -> PreviewJobQueue<CardItem>.Job? {
        lock.lock(); defer { lock.unlock() }
        if paused || gen != generation { workers -= 1; return nil }
        guard let job = queue.pop() else { workers -= 1; return nil }
        return job
    }

    private func work(generation gen: Int) async {
        while let job = nextJob(generation: gen) {
            let outcome = await generate(job.payload)
            await MainActor.run {
                switch outcome {
                case .done: progress.done += 1
                case .offline: progress.offline += 1
                case .failed: progress.failed += 1
                }
            }
            lock.lock(); let stale = gen != generation; lock.unlock()
            if stale { continue }
        }
    }

    enum Outcome { case done, offline, failed }

    private func generate(_ item: CardItem) async -> Outcome {
        guard let stamp = stamp(for: item) else { return .failed }
        let px = previewPixels
        let image: PlatformImage?
        if let assetID = item.assetLocalID {
            let r = await PhotoLibrarySource.shared.sharpImage(assetID: assetID, maxPixel: px) { _ in }
            guard r.isFinal, let img = r.image else { return .offline }
            image = img
        } else if let url = item.previewURL {
            image = ThumbnailStore.generatePreview(url: url, maxPixel: px)
        } else {
            image = nil
        }
        guard let image, let data = image.jpegDataCompat(compressionQuality: 0.85) else { return .failed }
        let name = PreviewCacheKey.fileName(itemID: item.id, stamp: stamp, pixels: px)
        let idHash = PreviewCacheKey.hash(item.id)
        do { try data.write(to: dir.appendingPathComponent(name), options: .atomic) } catch { return .failed }
        lock.lock()
        let old = index[idHash]?.name
        index[idHash] = (name, px)
        writes += 1
        let evictNow = writes % 25 == 0
        lock.unlock()
        if let old, old != name { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
        if evictNow { evictIfNeeded() }
        return .done
    }

    // MARK: Size and eviction

    func sizeBytes() -> Int64 {
        entries().reduce(0) { $0 + $1.size }
    }

    private func entries() -> [PreviewEviction.Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return [] }
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return PreviewEviction.Entry(name: url.lastPathComponent,
                                         size: Int64(v.fileSize ?? 0),
                                         lastAccess: v.contentModificationDate ?? .distantPast)
        }
    }

    func evictIfNeeded() {
        let doomed = PreviewEviction.plan(entries: entries(), capBytes: capBytes)
        guard !doomed.isEmpty else { return }
        lock.lock()
        for name in doomed {
            if let p = PreviewCacheKey.parse(name), index[p.idHash]?.name == name { index[p.idHash] = nil }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            // Allow regeneration later in this session.
        }
        known.removeAll()
        lock.unlock()
    }

    func clear() {
        cancelAll()
        lock.lock()
        index.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
