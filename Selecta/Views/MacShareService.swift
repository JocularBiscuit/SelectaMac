import SwiftUI
import AppKit
import Photos

/// Send actual original file(s) via the native macOS sharing picker
/// (AirDrop, Mail, Messages, "Open In…", etc.) — the Mac equivalent of iOS'
/// ShareCoordinator/ShareSheet. Originals are never re-encoded: file-based
/// shots share their URLs directly; Photos-library assets have their
/// original resources written to a temp folder first, same as iOS.
@MainActor
@Observable
final class MacShareCoordinator {
    var isPreparing = false
    /// Non-nil → the picker should present for these URLs.
    var pendingURLs: [URL]?
    var errorMessage: String?

    private var tempDir: URL?

    func begin(_ items: [CardItem]) {
        guard !items.isEmpty, !isPreparing else { return }
        isPreparing = true
        Task {
            var result: [URL] = []
            for item in items {
                if let assetID = item.assetLocalID {
                    let dir = ensureTempDir()
                    let exported = await PhotoLibrarySource.shared.exportResources(
                        assetID: assetID, to: dir, includeRAW: true, includeNonRAW: true
                    )
                    result += exported.written
                } else {
                    result += [item.rawURL, item.jpegURL, item.videoURL].compactMap { $0 }
                }
            }
            isPreparing = false
            if result.isEmpty {
                errorMessage = "Couldn't prepare the file(s) to share."
            } else {
                pendingURLs = result
            }
        }
    }

    /// Called once the sharing picker has been shown (or the caller gave up
    /// waiting) — clears the trigger so it doesn't re-present.
    func consumed() {
        pendingURLs = nil
    }

    /// Temp originals are only cleaned up when the app quits (the picker's
    /// own lifecycle — Mail compose window etc. — can outlive this call by
    /// a while, unlike iOS' one-shot share sheet), rather than risking
    /// deleting a file mid-attachment.
    private func ensureTempDir() -> URL {
        if let tempDir { return tempDir }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectaMacShare-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.tempDir = dir
        return dir
    }
}

/// Invisible anchor view that shows `NSSharingServicePicker` as soon as
/// `coordinator.pendingURLs` is set — SwiftUI's `ShareLink` can't be
/// triggered imperatively after an async "prepare the files" step, so this
/// wraps the AppKit picker directly instead.
struct MacShareAnchor: NSViewRepresentable {
    @Bindable var coordinator: MacShareCoordinator

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let urls = coordinator.pendingURLs, !urls.isEmpty else { return }
        coordinator.consumed()
        DispatchQueue.main.async {
            let picker = NSSharingServicePicker(items: urls)
            picker.show(relativeTo: nsView.bounds, of: nsView, preferredEdge: .minY)
        }
    }
}

/// Duplicate-album check for "Create Album" (same rule as iOS'
/// AlbumCreationCoordinator.albumNameTaken and project names: trimmed,
/// case-insensitive via `Library.nameKey`). Call before
/// `PhotosSaver.createAlbum`; on a hit, show "Name Already Used" and reopen
/// the name prompt with the typed text kept. Without Photos access nothing is
/// visible, so this returns false.
@MainActor
enum MacAlbumNames {
    static func isTaken(_ name: String) -> Bool {
        let key = Library.nameKey(name)
        guard !key.isEmpty else { return false }
        var taken = false
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        albums.enumerateObjects { collection, _, stop in
            if let title = collection.localizedTitle, Library.nameKey(title) == key {
                taken = true
                stop.pointee = true
            }
        }
        return taken
    }
}
