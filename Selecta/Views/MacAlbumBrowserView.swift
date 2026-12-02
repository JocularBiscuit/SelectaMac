import SwiftUI
import Photos

/// Photos-library album/folder browser — the Mac equivalent of iOS'
/// AlbumBrowserSheet, reusing the same PhotosImportCoordinator engine.
/// Tapping an album opens it IN PLACE — nothing is copied.
struct MacAlbumBrowserView: View {
    var onOpenAlbum: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Phase { case loading, denied, browsing }
    @State private var phase: Phase = .loading

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .denied:
                    deniedView
                case .browsing:
                    BrowseLevelView(
                        title: "Albums",
                        loader: { PhotosImportCoordinator.fetchTopLevel() },
                        showsSharedAlbums: true,
                        onOpenAlbum: { id in
                            dismiss()
                            onOpenAlbum(id)
                        }
                    )
                }
            }
            .navigationTitle("Photos Library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 520)
        .task {
            phase = await PhotoLibrarySource.shared.requestAccess() ? .browsing : .denied
        }
    }

    private var deniedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock").font(.system(size: 32, weight: .light)).foregroundStyle(Theme.textTertiary)
            Text("Photos access is off").font(.headline)
            Text("Selecta needs read access to your photo library to list albums. Grant it in System Settings → Privacy & Security → Photos.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One level of the album hierarchy (top level, or inside a folder).
    private struct BrowseLevelView: View {
        let title: String
        let loader: () -> [PhotosImportCoordinator.BrowseEntry]
        var showsSharedAlbums = false
        let onOpenAlbum: (String) -> Void

        @State private var entries: [PhotosImportCoordinator.BrowseEntry] = []
        @State private var loaded = false
        @State private var shared: PhotosImportCoordinator.SharedSection?

        var body: some View {
            List {
                if loaded && entries.isEmpty {
                    Text("Nothing here.").foregroundStyle(Theme.textSecondary)
                }
                ForEach(entries) { entry in
                    switch entry {
                    case .folder(_, let ftitle, let list, let subCount):
                        NavigationLink {
                            BrowseLevelView(
                                title: ftitle,
                                loader: { PhotosImportCoordinator.fetchFolder(list) },
                                onOpenAlbum: onOpenAlbum
                            )
                        } label: {
                            Label {
                                HStack {
                                    Text(ftitle)
                                    Spacer()
                                    Text("\(subCount)").foregroundStyle(Theme.textTertiary)
                                }
                            } icon: {
                                Image(systemName: "folder.fill")
                            }
                        }
                    case .album(let a):
                        Button {
                            onOpenAlbum(a.id)
                        } label: {
                            Label {
                                HStack {
                                    Text(a.title)
                                    Spacer()
                                    Text("\(a.count)").foregroundStyle(Theme.textTertiary)
                                }
                            } icon: {
                                Image(systemName: "photo.on.rectangle")
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if showsSharedAlbums, let shared {
                    Section("Shared Albums") {
                        switch shared {
                        case .empty(let hint):
                            Text(hint).font(.footnote).foregroundStyle(Theme.textSecondary)
                        case .albums(let albums):
                            ForEach(albums) { a in
                                Button { onOpenAlbum(a.id) } label: {
                                    HStack(spacing: 10) {
                                        SharedAlbumCover(albumID: a.id)
                                        Text(a.title)
                                        Spacer()
                                        Text("\(a.count)").foregroundStyle(Theme.textTertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .task {
                guard !loaded else { return }
                entries = await Task.detached(priority: .userInitiated) { loader() }.value
                loaded = true
                if showsSharedAlbums {
                    shared = await Task.detached(priority: .userInitiated) {
                        PhotosImportCoordinator.fetchSharedAlbums()
                    }.value
                }
            }
        }
    }

    /// 2x2 cover collage for a shared album row.
    private struct SharedAlbumCover: View {
        let albumID: String
        @State private var images: [PlatformImage] = []

        var body: some View {
            let cell: CGFloat = 22
            VStack(spacing: 1) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 1) {
                        ForEach(0..<2, id: \.self) { col in
                            let i = row * 2 + col
                            Group {
                                if i < images.count {
                                    Image(nsImage: images[i]).resizable().scaledToFill()
                                } else {
                                    Rectangle().fill(Theme.textTertiary.opacity(0.2))
                                }
                            }
                            .frame(width: cell, height: cell)
                            .clipped()
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task {
                images = await PhotoLibrarySource.shared.coverImages(albumID: albumID, count: 4, maxPixel: 96)
            }
        }
    }
}
