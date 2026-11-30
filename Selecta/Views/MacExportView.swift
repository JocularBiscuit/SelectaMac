import SwiftUI

/// Export panel — the Mac equivalent of iOS' ExportSheet, driving the same
/// shared `ExportManager` (byte-for-byte copies, optional XMP sidecars,
/// optional "also add to a Photos album").
struct MacExportView: View {
    let library: Library
    /// Preselected items (e.g. the current selection) — falls back to
    /// "everything currently shown" when empty.
    let fixedItems: [CardItem]?
    @Environment(\.dismiss) private var dismiss

    enum Scope: Hashable { case fixed, filtered, keepers }

    @State private var exportManager = ExportManager()
    @State private var scope: Scope
    @State private var choice: ExportManager.FileChoice = .both
    @State private var destination: URL?
    @State private var showFolderPicker = false
    // Per-export copies of the Settings → Export defaults: start from the
    // setting, changing them here never writes back.
    @State private var keeperMinStars: Int
    @State private var keeperIncludePicks: Bool
    @State private var writeSidecars: Bool
    @State private var sidecarIncludesExtension: Bool
    @State private var addToPhotos = false
    @State private var albumName: String

    /// Last export folder. Settings → Export → "Forget" clears this key.
    @AppStorage(SettingsKeys.exportDestBookmark) private var exportDestBookmark = Data()

    private static let defaultAlbumName = "Selecta Picks"

    init(library: Library, fixedItems: [CardItem]?) {
        self.library = library
        self.fixedItems = fixedItems
        let defaults = UserDefaults.standard
        _scope = State(initialValue: fixedItems == nil ? .keepers : .fixed)
        _keeperMinStars = State(initialValue: defaults.object(forKey: SettingsKeys.exportMinStars) as? Int ?? 3)
        _keeperIncludePicks = State(initialValue: defaults.object(forKey: SettingsKeys.exportIncludePicks) as? Bool ?? true)
        _writeSidecars = State(initialValue: defaults.object(forKey: SettingsKeys.writeSidecarsToCard) as? Bool ?? true)
        _sidecarIncludesExtension = State(initialValue: defaults.bool(forKey: SettingsKeys.sidecarIncludesExtension))
        let album = defaults.string(forKey: SettingsKeys.exportAlbumName)?.trimmingCharacters(in: .whitespaces) ?? ""
        _albumName = State(initialValue: album.isEmpty ? Self.defaultAlbumName : album)
        _destination = State(initialValue: Self.resolveFolder(defaults.data(forKey: SettingsKeys.exportDestBookmark)))
    }

    private var scopeItems: [CardItem] {
        switch scope {
        case .fixed: return fixedItems ?? []
        case .filtered: return library.filteredItems
        case .keepers: return library.keepers(minStars: keeperMinStars, includePicks: keeperIncludePicks)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What to export") {
                    Picker("Shots", selection: $scope) {
                        if let fixedItems {
                            Text(fixedItems.count == 1 ? "This photo" : "These \(fixedItems.count) photos").tag(Scope.fixed)
                        }
                        Text("Current filter (\(library.filteredItems.count))").tag(Scope.filtered)
                        Text("Keepers rule").tag(Scope.keepers)
                    }
                    // Always shown (disabled outside the keepers rule) so the
                    // form never jumps when the scope changes.
                    Picker("Minimum rating", selection: $keeperMinStars) {
                        Text("Any").tag(0)
                        ForEach(1...5, id: \.self) { n in
                            Text(String(repeating: "★", count: n) + (n < 5 ? " and up" : "")).tag(n)
                        }
                    }
                    .disabled(scope != .keepers)
                    Toggle("Include flagged picks", isOn: $keeperIncludePicks)
                        .disabled(scope != .keepers)
                    LabeledContent("Will export") {
                        Text("\(scopeItems.count) shot\(scopeItems.count == 1 ? "" : "s")")
                            .monospacedDigit()
                    }
                    Picker("Files", selection: $choice) {
                        ForEach(ExportManager.FileChoice.allCases) { c in
                            Text(c.rawValue).tag(c)
                        }
                    }
                }
                Section("Destination") {
                    HStack {
                        Text(destination?.path ?? "No folder chosen")
                            .foregroundStyle(destination == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Button("Choose…") { showFolderPicker = true }
                    }
                }
                Section("Lightroom") {
                    Toggle("Write XMP sidecars (rating + label)", isOn: $writeSidecars)
                    Toggle("Sidecar filename includes extension", isOn: $sidecarIncludesExtension)
                        .disabled(!writeSidecars)
                }
                Section("Photos") {
                    Toggle("Also add to a Photos album", isOn: $addToPhotos)
                    if addToPhotos {
                        TextField("Album name", text: $albumName, prompt: Text(Self.defaultAlbumName))
                    }
                }
                if exportManager.phase == .running {
                    Section {
                        ProgressView(value: exportManager.fractionComplete)
                        Text(exportManager.currentFile).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let summary = exportManager.summary {
                    Section("Done") {
                        Text("\(summary.copied) file\(summary.copied == 1 ? "" : "s") copied to \(summary.destination.lastPathComponent)")
                        if summary.sidecars > 0 { Text("\(summary.sidecars) XMP sidecar\(summary.sidecars == 1 ? "" : "s") written") }
                        if summary.addedToPhotos > 0 { Text("\(summary.addedToPhotos) added to Photos") }
                        if !summary.failures.isEmpty {
                            Text("\(summary.failures.count) failed").foregroundStyle(.red)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Export")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { runExport() }
                        .disabled(destination == nil || scopeItems.isEmpty || exportManager.phase == .running)
                }
            }
        }
        .frame(minWidth: 460, minHeight: 480)
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { rememberFolder(url) }
        }
    }

    /// Use the picked folder now and remember it for the next export.
    private func rememberFolder(_ url: URL) {
        destination = url
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if let bookmark = (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) {
            exportDestBookmark = bookmark
        }
    }

    /// Resolves the remembered folder the same way Settings does; nil when
    /// nothing is remembered or the folder is gone.
    private static func resolveFolder(_ bookmark: Data?) -> URL? {
        guard let bookmark, !bookmark.isEmpty else { return nil }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                            relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: [],
                         relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func runExport() {
        guard let destination else { return }
        exportManager.export(
            items: scopeItems,
            choice: choice,
            destination: destination,
            // Picked and bookmarked folders may carry a security scope;
            // starting access on a plain URL is a harmless no-op.
            destinationIsSecurityScoped: true,
            subfolderName: nil,
            writeSidecars: writeSidecars,
            sidecarIncludesExtension: sidecarIncludesExtension,
            addToPhotos: addToPhotos,
            albumName: albumName.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultAlbumName : albumName
        )
    }
}
