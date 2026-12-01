import SwiftUI
import AppKit
import Photos
import UniformTypeIdentifiers

// Copying and dragging ORIGINAL files out of Selecta (⌘C, ⌥-drag), like
// Photos.app. Originals are never modified: folder / card items hand out
// their own URLs, Photos-library assets have their original resources
// written to a temp folder (Caches/CopyOut/<uuid>/) first.

// MARK: - Which file of a RAW+JPEG pair

/// Settings ▸ Export ▸ "When copying a RAW+JPEG pair".
enum PairCopyChoice: String, CaseIterable, Identifiable {
    case rawOnly, jpegOnly, both
    var id: String { rawValue }

    static let defaultsKey = "copyPairChoice"
    static let `default`: PairCopyChoice = .rawOnly

    var label: String {
        switch self {
        case .rawOnly: return "RAW only"
        case .jpegOnly: return "JPEG only"
        case .both: return "Both"
        }
    }

    /// The saved choice (RAW only when never set).
    static func stored(in defaults: UserDefaults = .standard) -> PairCopyChoice {
        defaults.string(forKey: defaultsKey).flatMap(PairCopyChoice.init(rawValue:)) ?? .default
    }

    /// The files to hand out for one shot, given what it has. A single
    /// RAW gives the RAW, a single JPEG / HEIC gives that file, a video
    /// gives the video, whatever the setting. Only a real pair follows the
    /// setting. The result keeps RAW before JPEG.
    func select<T>(raw: T?, photo: T?, video: T?) -> [T] {
        switch (raw, photo) {
        case let (raw?, photo?):
            switch self {
            case .rawOnly: return [raw]
            case .jpegOnly: return [photo]
            case .both: return [raw, photo]
            }
        case let (raw?, nil): return [raw]
        case let (nil, photo?): return [photo]
        case (nil, nil): return video.map { [$0] } ?? []
        }
    }
}

// MARK: - Planning (pure)

enum CopyOutPlan {
    /// Original file URLs of a folder / card item for `choice`. Empty for
    /// Photos-library items (they need PhotoKit, see `CopyOutCoordinator`).
    static func fileURLs(for item: CardItem, choice: PairCopyChoice) -> [URL] {
        guard item.assetLocalID == nil else { return [] }
        return choice.select(raw: item.rawURL, photo: item.jpegURL, video: item.videoURL)
    }

    /// File URLs for the pasteboard, in the order given; library items are
    /// skipped (listed in `libraryItems`) and duplicates are dropped.
    static func pasteboardURLs(for items: [CardItem], choice: PairCopyChoice)
        -> (urls: [URL], libraryItems: [CardItem]) {
        var seen = Set<URL>()
        var urls: [URL] = []
        var library: [CardItem] = []
        for item in items {
            if item.assetLocalID != nil { library.append(item); continue }
            for url in fileURLs(for: item, choice: choice) where seen.insert(url).inserted {
                urls.append(url)
            }
        }
        return (urls, library)
    }

    /// "Preparing 12 photos…"
    static func preparingMessage(count: Int) -> String {
        count == 1 ? "Preparing 1 photo…" : "Preparing \(count) photos…"
    }

    /// Temp folders older than this are removed on launch.
    static let tempMaxAge: TimeInterval = 24 * 3600

    /// Folder names (children of the CopyOut cache) that are old enough to
    /// delete, given their modification dates.
    static func staleFolders(_ folders: [(url: URL, modified: Date)], now: Date, maxAge: TimeInterval = tempMaxAge) -> [URL] {
        folders.filter { now.timeIntervalSince($0.modified) > maxAge }.map(\.url)
    }
}

// MARK: - Photos-library resources

enum CopyOutLibrary {
    static func asset(_ id: String) -> PHAsset? {
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject { return asset }
        let upper = id.uppercased()
        guard upper != id else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [upper], options: nil).firstObject
    }

    /// The original resources to hand out for an asset, by the pair rule
    /// (`.alternatePhoto` or a RAW type = RAW, `.photo` = the JPEG / HEIC).
    static func resources(assetID: String, choice: PairCopyChoice) -> [PHAssetResource] {
        guard let asset = asset(assetID) else { return [] }
        let all = PHAssetResource.assetResources(for: asset)
        let raw = all.first { $0.type == .alternatePhoto || isRaw($0) }
        let photo = all.first { $0.type == .photo && !isRaw($0) }
        let video = all.first { $0.type == .video }
        return choice.select(raw: raw, photo: photo, video: video)
    }

    private static func isRaw(_ resource: PHAssetResource) -> Bool {
        UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) == true
    }
}

// MARK: - Temp folders

enum CopyOutTemp {
    static var root: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("CopyOut", isDirectory: true)
    }

    static func newFolder() -> URL {
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Call at launch: removes temp folders from earlier sessions that are
    /// more than a day old (a pasteboard or drag may still point at newer
    /// ones).
    static func cleanup(now: Date = Date()) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let folders = children.map { url in
            (url: url, modified: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast)
        }
        for url in CopyOutPlan.staleFolders(folders, now: now) { try? fm.removeItem(at: url) }
    }
}

// MARK: - Copy (⌘C)

@MainActor
@Observable
final class CopyOutCoordinator {
    static let shared = CopyOutCoordinator()

    /// Shown as a small badge while Photos-library originals are fetched.
    private(set) var message: String?
    /// Newer copies cancel the pasteboard write of older ones.
    private var generation = 0

    /// For `.onCopyCommand`: returns file-URL providers for everything that
    /// is already a file, and, when the photos include Photos-library
    /// assets, fetches those originals in the background and then puts ALL
    /// URLs on the pasteboard. Never blocks the UI.
    func providers(forCopying items: [CardItem]) -> [NSItemProvider] {
        let plan = CopyOutPlan.pasteboardURLs(for: items, choice: PairCopyChoice.stored())
        generation += 1
        let mine = generation
        if !plan.libraryItems.isEmpty { fetchAndWrite(plan, generation: mine) }
        else { message = nil }
        return plan.urls.map { NSItemProvider(object: $0 as NSURL) }
    }

    private func fetchAndWrite(_ plan: (urls: [URL], libraryItems: [CardItem]), generation mine: Int) {
        message = CopyOutPlan.preparingMessage(count: plan.libraryItems.count)
        let choice = PairCopyChoice.stored()
        Task {
            let dir = CopyOutTemp.newFolder()
            var urls = plan.urls
            for item in plan.libraryItems {
                guard let id = item.assetLocalID else { continue }
                for resource in CopyOutLibrary.resources(assetID: id, choice: choice) {
                    if let url = await Self.write(resource, to: dir) { urls.append(url) }
                }
            }
            guard mine == generation else { return }
            message = nil
            guard !urls.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects(urls as [NSURL])
        }
    }

    nonisolated static func write(_ resource: PHAssetResource, to directory: URL) async -> URL? {
        let destination = ExportManager.uniqueDestination(for: resource.originalFilename, in: directory).url
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: destination, options: options)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
    }
}

// MARK: - Drag out (⌥-drag)

/// Starts a native drag session carrying the originals: file URLs for
/// folder / card items, file promises for Photos-library assets (written
/// when the drop target asks for them).
final class CopyOutDragSource: NSObject, NSDraggingSource, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private static var active: CopyOutDragSource?

    private let resources: [PHAssetResource]
    private let onEnd: () -> Void
    private let queue = OperationQueue()

    private init(resources: [PHAssetResource], onEnd: @escaping () -> Void) {
        self.resources = resources
        self.onEnd = onEnd
        super.init()
    }

    /// True when a session started. Call from a mouse-dragged event.
    @MainActor
    @discardableResult
    static func begin(items: [CardItem], onEnd: @escaping () -> Void) -> Bool {
        guard let event = NSApp.currentEvent,
              [.leftMouseDragged, .leftMouseDown].contains(event.type),
              let view = event.window?.contentView ?? NSApp.keyWindow?.contentView else { return false }
        let choice = PairCopyChoice.stored()
        var writers: [(NSPasteboardWriting, NSImage?)] = []
        var resources: [PHAssetResource] = []
        var seen = Set<URL>()
        var libraryWriters: [(index: Int, item: CardItem)] = []
        for item in items {
            if let id = item.assetLocalID {
                for resource in CopyOutLibrary.resources(assetID: id, choice: choice) {
                    libraryWriters.append((resources.count, item))
                    resources.append(resource)
                }
            } else {
                for url in CopyOutPlan.fileURLs(for: item, choice: choice) where seen.insert(url).inserted {
                    writers.append((url as NSURL, ThumbnailStore.shared.cachedPreview(for: item)))
                }
            }
        }
        guard !writers.isEmpty || !resources.isEmpty else { return false }
        let source = CopyOutDragSource(resources: resources, onEnd: onEnd)
        for entry in libraryWriters {
            let resource = resources[entry.index]
            let type = UTType(resource.uniformTypeIdentifier)?.identifier ?? UTType.data.identifier
            let provider = NSFilePromiseProvider(fileType: type, delegate: source)
            provider.userInfo = entry.index
            writers.append((provider, ThumbnailStore.shared.cachedPreview(for: entry.item)))
        }

        let point = view.convert(event.locationInWindow, from: nil)
        let dragItems: [NSDraggingItem] = writers.enumerated().map { index, entry in
            let dragItem = NSDraggingItem(pasteboardWriter: entry.0)
            // Only the first few show a picture, the rest ride along.
            let side: CGFloat = 64
            let shown = index < 4
            let offset = CGFloat(min(index, 3)) * 4
            let frame = NSRect(x: point.x - side / 2 + offset, y: point.y - side / 2 - offset,
                               width: shown ? side : 1, height: shown ? side : 1)
            dragItem.setDraggingFrame(frame, contents: shown ? (entry.1 ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)) : NSImage(size: NSSize(width: 1, height: 1)))
            return dragItem
        }
        active = source
        let session = view.beginDraggingSession(with: dragItems, event: event, source: source)
        session.draggingFormation = .pile
        return true
    }

    // NSDraggingSource
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        DispatchQueue.main.async { [self] in
            Self.active = nil
            onEnd()
        }
    }

    // NSFilePromiseProviderDelegate
    private func resource(_ provider: NSFilePromiseProvider) -> PHAssetResource? {
        (provider.userInfo as? Int).flatMap { resources.indices.contains($0) ? resources[$0] : nil }
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        resource(filePromiseProvider)?.originalFilename ?? "Photo"
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let resource = resource(filePromiseProvider) else {
            completionHandler(CocoaError(.fileNoSuchFile))
            return
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
            completionHandler(error)
        }
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }
}

// MARK: - Badge

private struct CopyOutBadge: ViewModifier {
    private var coordinator: CopyOutCoordinator { .shared }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message = coordinator.message {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Theme.textPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline, lineWidth: 1))
                .padding(.bottom, 44)
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// "Preparing N photos…" while ⌘C fetches Photos-library originals.
    func copyOutBadge() -> some View { modifier(CopyOutBadge()) }

    /// ⌘C (Edit ▸ Copy) copies the original files of the photos `ids`
    /// resolves to, in display order.
    func copiesOriginals(of items: @escaping () -> [CardItem]) -> some View {
        onCopyCommand { CopyOutCoordinator.shared.providers(forCopying: items()) }
    }
}
