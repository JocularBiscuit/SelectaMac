import SwiftUI

/// The Mac equivalent of iOS' SettingsView, reached via the standard
/// Selecta → Settings… menu item (⌘,). Native tabbed Settings window with
/// three panes: General, Viewing, Export. Keys are shared with iOS through
/// `SettingsKeys`, so both apps describe the same preferences.
struct MacSettingsView: View {
    @AppStorage(SettingsKeys.followSystemAppearance) private var followSystemAppearance = false

    private enum Tab: Hashable { case general, viewing, export }
    @State private var tab: Tab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsPane()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            ViewingSettingsPane()
                .tabItem { Label("Viewing", systemImage: "eye") }
                .tag(Tab.viewing)
            ExportSettingsPane()
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                .tag(Tab.export)
        }
        .tint(Theme.accent)
        // The Settings scene is its own window, so it needs the same
        // appearance rule as the main window.
        .preferredColorScheme(followSystemAppearance ? nil : .dark)
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @AppStorage(SettingsKeys.followSystemAppearance) private var followSystemAppearance = false
    @State private var cacheSize: Int64 = 0

    var body: some View {
        Form {
            Section {
                Toggle("Follow system appearance", isOn: $followSystemAppearance)
            } header: {
                Text("Appearance")
            } footer: {
                SettingsFootnote("Off keeps Selecta always dark, the standard for photo review.")
            }

            Section {
                LabeledContent("Thumbnail cache") {
                    HStack(spacing: 12) {
                        Text(ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Clear Cache") {
                            ThumbnailStore.shared.clearCache()
                            cacheSize = ThumbnailStore.shared.cacheSizeBytes()
                        }
                        .disabled(cacheSize == 0)
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                SettingsFootnote("Thumbnails are cached on this Mac so reopening a card is instant. Clearing is always safe.")
            }

            Section("Keyboard Shortcuts") {
                LabeledContent("Shortcut list") {
                    Text("Help → Keyboard Shortcuts (\(ShortcutCatalog.shortcuts.keys))")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("On screen") {
                    Text(MacShortcutsSheet.holdOptionHint)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Version", value: appVersion)
                    .monospacedDigit()
            } header: {
                Text("About")
            } footer: {
                SettingsFootnote("Selecta never modifies, re-encodes, or deletes your originals. Exports are byte-for-byte copies, plus optional XMP sidecars.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 440)
        .task { cacheSize = ThumbnailStore.shared.cacheSizeBytes() }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
}

// MARK: - Viewing

private struct ViewingSettingsPane: View {
    @AppStorage(SettingsKeys.showFilenames) private var showFilenames = false
    @AppStorage(SettingsKeys.thumbSize) private var thumbSize = 160.0
    @AppStorage(SettingsKeys.loupeBlackBackground) private var loupeBlackBackground = true
    @AppStorage(SettingsKeys.histogramVisible) private var histogramVisible = false
    @AppStorage(SettingsKeys.previewQuality) private var previewQuality = "high"
    @AppStorage(SettingsKeys.previewCacheCapGB) private var previewCapGB = 5
    @State private var previewCacheSize: Int64 = 0

    var body: some View {
        Form {
            Section("Grid") {
                Toggle("Show filenames on thumbnails", isOn: $showFilenames)
                LabeledContent("Thumbnail size") {
                    HStack(spacing: 10) {
                        Image(systemName: "square.grid.3x3")
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                        Slider(value: $thumbSize, in: 100...320, step: 10)
                            .frame(width: 160)
                        Image(systemName: "square.grid.2x2")
                            .foregroundStyle(.secondary)
                        Text("\(Int(thumbSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }

            Section {
                Toggle("Black loupe background", isOn: $loupeBlackBackground)
                Toggle("Show histogram", isOn: $histogramVisible)
            } header: {
                Text("Loupe")
            } footer: {
                SettingsFootnote("Pure black behind photos gives maximum contrast. Off uses the dark chrome colour.")
            }

            Section {
                Picker("Preview quality", selection: $previewQuality) {
                    Text("Fast").tag("fast")
                    Text("High").tag("high")
                }
                .pickerStyle(.segmented)
                Picker("Cache size limit", selection: $previewCapGB) {
                    ForEach([1, 2, 5, 10, 20], id: \.self) { Text("\($0) GB").tag($0) }
                }
                LabeledContent("Preview cache") {
                    HStack(spacing: 12) {
                        Text(ByteCountFormatter.string(fromByteCount: previewCacheSize, countStyle: .file))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Clear Preview Cache") {
                            PreviewCache.shared.clear()
                            previewCacheSize = PreviewCache.shared.sizeBytes()
                        }
                        .disabled(previewCacheSize == 0)
                    }
                }
            } header: {
                Text("Previews")
            } footer: {
                SettingsFootnote("High prepares large previews in the background so photos open sharp and work offline, including iCloud originals. Fast skips that and uses embedded or low-resolution previews. The oldest previews are removed when the limit is reached.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 560)
        .task { previewCacheSize = PreviewCache.shared.sizeBytes() }
        .onChange(of: previewQuality) { _, _ in
            if previewQuality == "fast" { PreviewCache.shared.cancelAll() }
        }
        .onChange(of: previewCapGB) { _, _ in
            PreviewCache.shared.evictIfNeeded()
            previewCacheSize = PreviewCache.shared.sizeBytes()
        }
    }
}

// MARK: - Export

private struct ExportSettingsPane: View {
    @AppStorage(SettingsKeys.exportMinStars) private var exportMinStars = 3
    @AppStorage(SettingsKeys.exportIncludePicks) private var exportIncludePicks = true
    @AppStorage(SettingsKeys.writeSidecarsToCard) private var writeSidecarsToCard = true
    @AppStorage(SettingsKeys.sidecarIncludesExtension) private var sidecarIncludesExtension = false
    @AppStorage(SettingsKeys.exportAlbumName) private var exportAlbumName = "Selecta Picks"
    @AppStorage(SettingsKeys.exportDestBookmark) private var exportDestBookmark = Data()
    @AppStorage(PairCopyChoice.defaultsKey) private var pairCopy = PairCopyChoice.default.rawValue

    @State private var rememberedFolderName: String?

    var body: some View {
        Form {
            Section("Keepers") {
                Picker("Minimum rating", selection: $exportMinStars) {
                    Text("Any").tag(0)
                    ForEach(1...5, id: \.self) { n in
                        Text(String(repeating: "★", count: n) + (n < 5 ? " and up" : "")).tag(n)
                    }
                }
                Toggle("Include flagged picks", isOn: $exportIncludePicks)
            }

            Section {
                Toggle("Write XMP sidecars next to originals", isOn: $writeSidecarsToCard)
                Picker("Sidecar naming", selection: $sidecarIncludesExtension) {
                    Text("DSC01234.xmp (Adobe default)").tag(false)
                    Text("DSC01234.ARW.xmp").tag(true)
                }
                .pickerStyle(.radioGroup)
                .disabled(!writeSidecarsToCard)
            } header: {
                Text("Sidecars")
            } footer: {
                SettingsFootnote("Sidecars carry star ratings and colour labels into Lightroom Classic and Bridge. Pick and reject flags are not part of standard XMP and stay inside Selecta.")
            }

            Section {
                Picker("When copying a RAW+JPEG pair", selection: $pairCopy) {
                    ForEach(PairCopyChoice.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("Copy and drag out")
            } footer: {
                SettingsFootnote("⌘C and ⌥-drag hand out the original files, never changed. A single RAW, JPEG, HEIC or video is always copied as it is.")
            }

            Section("Destination") {
                TextField("Photos album", text: $exportAlbumName, prompt: Text("Selecta Picks"))
                LabeledContent("Export folder") {
                    HStack(spacing: 12) {
                        Text(folderLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Forget") {
                            exportDestBookmark = Data()
                            rememberedFolderName = nil
                        }
                        .disabled(exportDestBookmark.isEmpty)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 600)
        .task { resolveRememberedFolder() }
    }

    private var folderLabel: String {
        if exportDestBookmark.isEmpty { return "None remembered" }
        return rememberedFolderName ?? "Currently unavailable"
    }

    private func resolveRememberedFolder() {
        guard !exportDestBookmark.isEmpty else {
            rememberedFolderName = nil
            return
        }
        var stale = false
        let url = (try? URL(
            resolvingBookmarkData: exportDestBookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )) ?? (try? URL(
            resolvingBookmarkData: exportDestBookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ))
        rememberedFolderName = url?.lastPathComponent
    }
}

// MARK: - Helpers

private struct SettingsFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
