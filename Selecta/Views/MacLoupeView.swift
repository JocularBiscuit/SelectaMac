import SwiftUI
import AppKit
import AVKit

/// Full-size single-photo viewer, the Mac equivalent of iOS' LoupeScreen.
///
/// Trackpad pinch to zoom (never below fit), drag to pan when zoomed,
/// double-click toggles fit / 100%. Keyboard: ←/→ move, 0–5 stars, P pick,
/// X reject, U unflag, 6–9 color labels, I info overlay, H histogram,
/// F filmstrip, Z fit/100%, Delete remove from project, Escape close.
///
/// Every action is a named method (see "Actions") so menu commands and
/// keyboard shortcuts can call the same code paths.
struct MacLoupeView: View {
    @Bindable var library: Library
    /// Snapshot of the grid order at open time. @State so it can shrink when
    /// a photo is removed from the project here.
    @State private var itemIDs: [String]
    @State private var currentID: String
    /// The photo the loupe opened on, to tell on close whether it moved.
    private let openedID: String
    var onClose: () -> Void

    init(library: Library, itemIDs: [String], currentID: String, onClose: @escaping () -> Void) {
        self.library = library
        _itemIDs = State(initialValue: itemIDs)
        _currentID = State(initialValue: currentID)
        openedID = currentID
        self.onClose = onClose
    }

    @AppStorage("loupeInfoOverlay") private var infoOverlayVisible = false
    @AppStorage("loupeFilmstripVisible") private var filmstripVisible = true
    @AppStorage(SettingsKeys.histogramVisible) private var histogramVisible = false
    /// Settings ▸ "Black loupe background" (off = the dark chrome colour).
    @AppStorage(SettingsKeys.loupeBlackBackground) private var blackBackground = true

    @State private var image: PlatformImage?
    @State private var sharpState: SharpLoadState = .idle
    /// Long-side pixels of the image currently shown (nil = unknown/full).
    @State private var shownFull = false
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var canvasSize: CGSize = .zero
    @State private var player: AVPlayer?

    @State private var showDetails = false
    /// Project map sheet; clicking a pin jumps here to that photo.
    @State private var showProjectMap = false
    @State private var confirmRemove = false
    @State private var showNumberAlert = false
    @State private var numberText = ""

    @State private var histogram: HistogramData?

    // "…" menu flows
    @State private var shareCoordinator = MacShareCoordinator()
    @State private var showExport = false
    @State private var showAlbumPrompt = false
    @State private var albumName = ""
    @State private var isCreatingAlbum = false
    @State private var showNewProjectPrompt = false
    @State private var newProjectName = ""
    /// One alert for results and errors (share, album, name clashes).
    @State private var notice: LoupeNotice?

    /// Cheap per-item metadata for the info overlay. For Photos-library
    /// assets it is seeded with PHAsset facts; full EXIF (a possible iCloud
    /// download) is read only while the overlay is visible, once per item.
    @State private var metaCache: [String: ImageMeta] = [:]
    @State private var exifLoaded: Set<String> = []
    @State private var exifFailed: Set<String> = []
    /// Real original filename of a Photos-library asset ("IMG_1234.HEIC").
    @State private var filenameCache: [String: String] = [:]
    @State private var sizeCache: [String: Int64] = [:]

    @FocusState private var isFocused: Bool

    private static let maxZoom: CGFloat = 8

    private var index: Int { itemIDs.firstIndex(of: currentID) ?? 0 }
    private var currentItem: CardItem? { library.item(id: currentID) }
    private var isVideo: Bool { currentItem?.kind == .video }
    private var inProject: Bool { library.openedProject != nil }

    var body: some View {
        loupeBody
        .focusedSceneValue(\.macLoupeActions, menuActions)
        .sheet(isPresented: $showProjectMap) {
            MacProjectMapView(
                title: library.openedProject?.name ?? "Map",
                items: library.items,
                onSelect: { id in jump(to: id) },
                filter: MapFilter(folder: library.projectFolder)
            )
        }
    }

    private var loupeBody: some View {
        HStack(spacing: 0) {
            ZStack {
                canvasBackground

                canvas

                VStack(spacing: 0) {
                    topBar
                    if showsOverlayRow {
                        HStack(alignment: .top, spacing: 8) {
                            if infoOverlayVisible, let item = currentItem {
                                infoOverlay(for: item)
                            }
                            Spacer(minLength: 0)
                            if histogramVisible, let histogram {
                                HistogramView(data: histogram)
                                    .frame(width: 180, height: 96)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                    }
                    Spacer(minLength: 0)
                    // Filmstrip sits above the rating bar so toggling it
                    // never moves the rating buttons.
                    if filmstripVisible {
                        MacFilmstrip(library: library, itemIDs: itemIDs, currentID: currentID) { id in
                            currentID = id
                            isFocused = true
                        }
                    }
                    if let item = currentItem {
                        bottomBar(for: item)
                    }
                }

                canvasHints

                if shareCoordinator.isPreparing || isCreatingAlbum {
                    preparingBadge
                }
            }
            .clipped()

            if showDetails, let item = currentItem {
                MacInfoPanel(item: item) { showDetails = false }
            }
        }
        .background(canvasBackground)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .copiesOriginals { currentItem.map { [$0] } ?? [] }
        .copyOutBadge()
        .onAppear { MacContentFocus.claim($isFocused) }
        .onDisappear {
            player?.pause(); player = nil
            ThumbnailStore.shared.prefetchSharp(items: [], maxPixel: nil)
        }
        // Holding ← / → keeps stepping through the photos; other keys act
        // on the first press only.
        .onKeyPress(phases: MacKeyNavigation.phases) { press in
            guard MacKeyNavigation.accepts(press.key, phase: press.phase) else { return .ignored }
            return handleKey(press)
        }
        // The loupe's photo is the current photo (cursor) everywhere, so the
        // grid / list is on it when the loupe closes.
        .onAppear { library.cursorID = currentID }
        .onChange(of: currentID) { _, id in library.cursorID = id }
        .task(id: currentID) { await loadCurrent() }
        .task(id: currentID) { await loadMetadata() }
        .task(id: zoom > 1.001) { await upgradeToFull() }
        .task(id: image) { await recomputeHistogram() }
        .onChange(of: infoOverlayVisible) { _, visible in
            if visible { Task { await loadMetadata() } }
        }
        .onChange(of: histogramVisible) { _, _ in
            Task { await recomputeHistogram() }
        }
        .onChange(of: showExport) { _, shown in if !shown { isFocused = true } }
        .onChange(of: showAlbumPrompt) { _, shown in if !shown { isFocused = true } }
        .onChange(of: showNewProjectPrompt) { _, shown in if !shown { isFocused = true } }
        .onChange(of: notice?.id) { _, id in if id == nil { isFocused = true } }
        .onChange(of: showNumberAlert) { _, shown in if !shown { isFocused = true } }
        .onChange(of: confirmRemove) { _, shown in if !shown { isFocused = true } }
        .onChange(of: showProjectMap) { _, shown in if !shown { isFocused = true } }
        .alert("Remove this photo from the project?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { performRemoveFromProject() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("It stays in your Photos library or on the card.")
        }
        .alert("Posting Order", isPresented: $showNumberAlert) {
            TextField("Number", text: $numberText)
            Button("Set") { applyNumber() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Number for this photo. A photo already using it moves later, and so does everything right after it.")
        }
        .alert("New Album", isPresented: $showAlbumPrompt) {
            TextField("Album name", text: $albumName)
            Button("Create") { performCreateAlbum() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Creates a new album in your Photos library with this photo.")
        }
        .alert("New Project", isPresented: $showNewProjectPrompt) {
            TextField("Project name", text: $newProjectName)
            Button("Create") { performCreateProject() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Adds this photo to a new project.")
        }
        .alert(notice?.title ?? "", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        ), presenting: notice) { shown in
            Button("OK", role: .cancel) {
                if let then = shown.then {
                    // Let this alert dismiss before the next one presents.
                    DispatchQueue.main.async { then() }
                }
            }
        } message: { shown in
            Text(shown.message)
        }
        .onChange(of: shareCoordinator.errorMessage) { _, message in
            guard let message else { return }
            shareCoordinator.errorMessage = nil
            notice = LoupeNotice(title: "Share", message: message)
        }
        .sheet(isPresented: $showExport) {
            if let item = currentItem {
                MacExportView(library: library, fixedItems: [item])
            }
        }
    }

    private var canvasBackground: Color { blackBackground ? .black : Theme.bg }

    // MARK: Canvas

    @ViewBuilder
    private var canvas: some View {
        GeometryReader { geo in
            Group {
                if isVideo, let player {
                    // AppKit's AVPlayerView, not SwiftUI's VideoPlayer: the
                    // latter aborts during type setup on macOS 26 (crash in
                    // _AVKit_SwiftUI metadata init when a video opens).
                    MacPlayerView(player: player)
                } else if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoom)
                        .offset(offset)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(magnifyGesture)
                        .simultaneousGesture(panGesture)
                        .onTapGesture(count: 2) { toggleZoom() }
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay { MacSharpLoadBadge(state: sharpState) }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, size in canvasSize = size }
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = max(1, min(Self.maxZoom, lastZoom * value.magnification))
            }
            .onEnded { _ in
                lastZoom = zoom
                if zoom <= 1 { zoomToFit() }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoom > 1 else { return }
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in lastOffset = offset }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            barButton("xmark", help: "Close (Esc)") { close() }
                .shortcutHint(ShortcutCatalog.closeLoupe, alignment: .bottom)

            // No title text up here: name, date and position live in the
            // info box (I), so nothing gets truncated.
            Spacer(minLength: 8)

            if inProject {
                barButton("map", active: showProjectMap, help: "Project Map (\(ShortcutCatalog.projectMap.keys))") {
                    openProjectMap()
                }
                .shortcutHint(ShortcutCatalog.projectMap, alignment: .bottom)
            }
            // Always shown (disabled for video) so the buttons never shift.
            barButton("chart.bar.xaxis", active: histogramVisible && !isVideo, help: "Histogram (H)") {
                toggleHistogram()
            }
            .disabled(isVideo)
            .shortcutHint(ShortcutCatalog.histogram, alignment: .bottom)
            barButton("film", active: filmstripVisible, help: "Filmstrip (F)") {
                toggleFilmstrip()
            }
            .shortcutHint(ShortcutCatalog.filmstrip, alignment: .bottom)
            barButton("info.circle", active: infoOverlayVisible, help: "Info Overlay (I)") {
                toggleInfo()
            }
            .shortcutHint(ShortcutCatalog.info, alignment: .bottom)
            barButton("sidebar.right", active: showDetails, help: "Details (\(ShortcutCatalog.details.keys))") {
                toggleDetails()
            }
            .shortcutHint(ShortcutCatalog.details, alignment: .bottom)
            Menu {
                Button("Share…") { share() }
                Button("Export…") { export() }
                Button("Create Album…") { createAlbum() }
                Menu("Add to Project") {
                    let others = library.projects().filter { $0 !== library.openedProject }
                    ForEach(others) { project in
                        Button(project.name) { addToProject(project) }
                            .disabled(project.itemIDs.contains(currentID))
                    }
                    if !others.isEmpty { Divider() }
                    Button("New Project…") { newProject() }
                }
                if currentItem?.assetLocalID != nil {
                    Button("Open Photos App") { showInPhotos() }
                }
                Divider()
                Button("Details") { showDetailsPanel() }
                if inProject {
                    Divider()
                    Button("Remove from Project…") { removeFromProject() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        // The share picker pops out of the "…" button's spot.
        .background(alignment: .trailing) {
            MacShareAnchor(coordinator: shareCoordinator)
                .frame(width: 30, height: 30)
                .padding(.trailing, 10)
                .allowsHitTesting(false)
        }
        .background(Theme.surface.opacity(0.92))
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    /// Hold ⌥: the keys that have no button (step, zoom, unflag, remove),
    /// floating over the photo between the bars.
    private var canvasHints: some View {
        ZStack {
            ShortcutHintLabel(entry: ShortcutCatalog.previousPhoto)
                .frame(maxWidth: .infinity, alignment: .leading)
            ShortcutHintLabel(entry: ShortcutCatalog.nextPhoto)
                .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(spacing: 6) {
                ShortcutHintLabel(entry: ShortcutCatalog.zoom)
                ShortcutHintLabel(entry: ShortcutCatalog.unflag)
                if inProject {
                    ShortcutHintLabel(entry: ShortcutCatalog.loupeRemove)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 60)
        .allowsHitTesting(false)
    }

    private func barButton(
        _ systemImage: String,
        active: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Theme.accent : Theme.textPrimary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var preparingBadge: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(isCreatingAlbum ? "Creating album…" : "Preparing…")
                .font(.callout)
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline, lineWidth: 1))
    }

    private var showsOverlayRow: Bool {
        (infoOverlayVisible && currentItem != nil) || (histogramVisible && histogram != nil)
    }

    // MARK: Info overlay

    private func infoOverlay(for item: CardItem) -> some View {
        let meta = metaCache[item.id]
        let line = item.kind == .video ? videoInfoLine(item, meta) : settingsLine(meta)
        return VStack(alignment: .leading, spacing: 3) {
            titleText(for: item)
                .font(.caption.weight(.semibold).monospaced())
            HStack(spacing: 5) {
                Text(verbatim: "\(index + 1) of \(itemIDs.count)")
                    .foregroundStyle(Theme.textSecondary)
                Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                typeBadge(for: item)
                // The title has the day; a file's capture time adds the time.
                if item.assetLocalID == nil, let date = meta?.captureDate {
                    Text(LoupeDate.dateTime(date))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .font(.caption2)
            if let line {
                Text(line)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Theme.textSecondary)
            }
            if let device = deviceLine(item, meta) {
                Text(device)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Theme.textTertiary)
            }
            Button("Details…") { showDetailsPanel() }
                .buttonStyle(.plain)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.top, 2)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.scrim, in: RoundedRectangle(cornerRadius: Theme.radius))
    }

    /// Distinguishing name first (prominent), then the numeric day. Photos
    /// assets use their real original filename once fetched; until then
    /// the date shows alone rather than a meaningless UUID prefix.
    private func titleText(for item: CardItem) -> Text {
        let day = LoupeDate.day(item.fileDate)
        let name: String? = item.assetLocalID != nil ? filenameCache[item.id] : item.baseName
        guard let name else { return Text(day).foregroundColor(Theme.textPrimary) }
        return Text(name).foregroundColor(Theme.textPrimary)
            + Text("  \(day)").foregroundColor(Theme.textSecondary)
    }

    private func typeBadge(for item: CardItem) -> some View {
        let tint: Color
        switch item.kind {
        case .rawPlusJpeg, .rawOnly: tint = Theme.rawBadge
        case .jpegOnly, .video: tint = Theme.textSecondary
        }
        return Text(item.badge)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(tint)
    }

    /// "ILCE-7M4 · 4032×3024": camera model (stills only) next to the
    /// resolution. Either part may be missing.
    private func deviceLine(_ item: CardItem, _ meta: ImageMeta?) -> String? {
        var parts: [String] = []
        if item.kind != .video, let model = meta?.cameraModel ?? item.camera { parts.append(model) }
        if let size = meta?.pixelSize { parts.append(LoupeFormat.resolution(size)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "ƒ/2.8 · 1/250 s · ISO 400 · 35 mm", omitting whatever is missing.
    private func settingsLine(_ meta: ImageMeta?) -> String? {
        guard let meta else { return nil }
        var parts: [String] = []
        if let f = meta.fNumber { parts.append(LoupeFormat.aperture(f)) }
        if let t = meta.exposureSeconds { parts.append(LoupeFormat.shutter(t)) }
        if let iso = meta.iso { parts.append("ISO \(iso)") }
        if let mm = meta.focalLength35mm { parts.append("\(mm) mm") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "0:42 · 812 MB" (resolution sits on the device line).
    private func videoInfoLine(_ item: CardItem, _ meta: ImageMeta?) -> String? {
        var parts: [String] = []
        if let secs = meta?.durationSeconds, secs > 0 {
            let total = Int(secs.rounded())
            parts.append(String(format: "%d:%02d", total / 60, total % 60))
        }
        if let bytes = sizeCache[item.id], bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Bottom bar (pick/reject · stars · labels · posting number)

    private func bottomBar(for item: CardItem) -> some View {
        HStack(spacing: 4) {
            flagButton("flag.fill", color: Theme.pick, isActive: item.flag == .pick, help: "Pick (P)") {
                togglePick()
            }
            .shortcutHint(ShortcutCatalog.pick, alignment: .top)
            flagButton("xmark.circle", color: Theme.reject, isActive: item.flag == .reject, help: "Reject (X)") {
                toggleReject()
            }
            .shortcutHint(ShortcutCatalog.reject, alignment: .top)

            divider

            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        setRating(item.rating == star ? 0 : star)
                    } label: {
                        Image(systemName: star <= item.rating ? "star.fill" : "star")
                            .font(.system(size: 14))
                            .foregroundStyle(star <= item.rating ? Theme.star : Theme.textTertiary)
                            .frame(width: 24, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(star) star\(star == 1 ? "" : "s") (\(star))")
                    .shortcutHint(ShortcutCatalog.rating(star), alignment: .top, outset: 3)
                }
            }
            // 0 clears the rating; it has no button of its own.
            .shortcutHint(ShortcutCatalog.rating(0), alignment: .bottomLeading, outset: 0)

            divider

            HStack(spacing: 2) {
                ForEach(ColorLabel.allCases) { colorLabel in
                    Button {
                        setLabel(colorLabel)
                    } label: {
                        // Shape carries the state: filled = set, ring = not set.
                        Circle()
                            .fill(item.label == colorLabel ? labelTint(colorLabel) : Color.clear)
                            .overlay(Circle().strokeBorder(labelTint(colorLabel), lineWidth: 1.5))
                            .frame(width: 12, height: 12)
                            .frame(width: 22, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(labelHelp(colorLabel))
                    .shortcutHint(ShortcutCatalog.label(colorLabel), alignment: .top, outset: 3)
                }
            }

            if inProject {
                divider
                numberMenu(for: item)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(Theme.surface.opacity(0.92))
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
        .transaction { $0.animation = nil }
    }

    private var divider: some View {
        Theme.hairline.frame(width: 1, height: 20).padding(.horizontal, 6)
    }

    private func flagButton(
        _ systemImage: String,
        color: Color,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isActive ? Color.black : Theme.textSecondary)
                .frame(width: 30, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(isActive ? color : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .stroke(isActive ? Color.clear : Theme.hairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Posting number of this shot: the number in a filled circle, or a
    /// placeholder glyph. Fixed frame so it never resizes when set.
    private func numberMenu(for item: CardItem) -> some View {
        Menu {
            Button("Set Number…") { setNumber() }
            if item.postOrder != nil {
                Button("Clear Number") { clearNumber() }
            }
            Divider()
            Button("Close Gaps (renumber 1…N)") { library.closePostOrderGaps() }
        } label: {
            Group {
                if let number = item.postOrder {
                    Text(verbatim: "\(number)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: 24, height: 24)
                        .background(Theme.accent, in: Circle())
                } else {
                    Image(systemName: "list.number")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Posting Order")
        .shortcutHint(ShortcutCatalog.setNumber, alignment: .top)
    }

    private func labelHelp(_ label: ColorLabel) -> String {
        switch label {
        case .red: return "Red (6)"
        case .yellow: return "Yellow (7)"
        case .green: return "Green (8)"
        case .blue: return "Blue (9)"
        case .purple: return "Purple"
        }
    }

    // MARK: Actions (named so menus and shortcuts can call them)

    func nextPhoto() { move(1) }
    func previousPhoto() { move(-1) }

    func setRating(_ rating: Int) {
        guard currentItem != nil else { return }
        library.setRating(rating, for: currentID)
    }

    func togglePick() {
        guard currentItem != nil else { return }
        library.setFlag(.pick, for: currentID)
    }

    func toggleReject() {
        guard currentItem != nil else { return }
        library.setFlag(.reject, for: currentID)
    }

    func unflag() {
        guard currentItem != nil else { return }
        library.setFlag(.none, for: currentID)
    }

    /// Toggles: setting the label a photo already has clears it.
    func setLabel(_ label: ColorLabel?) {
        guard currentItem != nil else { return }
        library.setLabel(label, for: currentID)
    }

    func toggleInfo() { infoOverlayVisible.toggle() }
    func toggleFilmstrip() { filmstripVisible.toggle() }
    func toggleHistogram() { histogramVisible.toggle() }

    /// Shares the original file(s) through the macOS sharing picker.
    func share() {
        guard let item = currentItem else { return }
        shareCoordinator.begin([item])
    }

    /// Export panel (files, XMP sidecars, Photos album) for this photo.
    func export() {
        guard currentItem != nil else { return }
        showExport = true
    }

    /// Asks for a name, then creates a Photos album holding this photo.
    func createAlbum() {
        guard currentItem != nil, !isCreatingAlbum else { return }
        albumName = library.openedProject?.name ?? "Selecta Album"
        showAlbumPrompt = true
    }

    func addToProject(_ project: ProjectRecord) {
        guard currentItem != nil else { return }
        library.add(ids: [currentID], to: project)
    }

    /// Asks for a name, then adds this photo to a new project.
    func newProject() {
        guard currentItem != nil else { return }
        newProjectName = ""
        showNewProjectPrompt = true
    }

    /// macOS has no public API to reveal one asset in Photos, so this opens
    /// the Photos app itself (best effort, same as iOS).
    func showInPhotos() {
        guard currentItem?.assetLocalID != nil,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func showDetailsPanel() { showDetails = true }
    func toggleDetails() { showDetails.toggle() }

    /// Opens the "Set Number" prompt, prefilled with the photo's current
    /// number or the next free one.
    func setNumber() {
        guard inProject, let item = currentItem else { return }
        numberText = String(item.postOrder ?? library.nextFreePostOrder)
        showNumberAlert = true
    }

    func clearNumber() {
        guard inProject, currentItem != nil else { return }
        library.clearPostOrder(ids: [currentID])
    }

    /// Asks for confirmation, then takes the photo out of the open project.
    func removeFromProject() {
        guard inProject, currentItem != nil else { return }
        confirmRemove = true
    }

    func zoomToFit() {
        zoom = 1; lastZoom = 1; offset = .zero; lastOffset = .zero
    }

    /// One image pixel per screen pixel (Lightroom's 1:1). Never below fit.
    func zoom100() {
        zoom = max(1, min(Self.maxZoom, actualPixelsZoom))
        lastZoom = zoom
        offset = .zero; lastOffset = .zero
    }

    func toggleZoom() {
        if zoom > 1 { zoomToFit() } else { zoom100() }
    }

    func close() {
        // Leaving on another photo than the one opened: a single selection
        // follows it (a larger one is kept).
        if currentID != openedID, library.selection.count <= 1, library.item(id: currentID) != nil {
            library.selection = [currentID]
        }
        library.cursorID = currentID
        onClose()
    }

    /// N: the photo gets the next number, or loses its number.
    func toggleNumber() {
        guard inProject, currentItem != nil else { return }
        library.togglePostOrder(id: currentID)
    }

    /// ⌥← / ⌥→: the numbered photo moves one place earlier / later.
    func moveNumber(by delta: Int) {
        guard inProject else { return }
        library.movePostOrder(id: currentID, by: delta)
    }

    func openProjectMap() {
        guard inProject else { return }
        showProjectMap = true
    }

    /// Shows `id` (picked on the map). A photo outside this loupe's list
    /// (hidden by the grid filters) clears them and takes the new order.
    func jump(to id: String) {
        guard library.item(id: id) != nil else { return }
        if !itemIDs.contains(id) {
            if !library.filteredItems.contains(where: { $0.id == id }) { library.clearFilters() }
            if !library.filteredItems.contains(where: { $0.id == id }) { library.projectFolder = .all }
            itemIDs = library.filteredItems.map(\.id)
        }
        currentID = id
        isFocused = true
    }

    /// The loupe's actions for the menu bar (`SelectaCommands`).
    private var menuActions: MacLoupeActions {
        let hasItem = currentItem != nil
        return MacLoupeActions(
            next: index < itemIDs.count - 1 ? { nextPhoto() } : nil,
            previous: index > 0 ? { previousPhoto() } : nil,
            setRating: { setRating($0) },
            pick: { togglePick() },
            reject: { toggleReject() },
            unflag: { unflag() },
            setLabel: { setLabel($0) },
            setNumber: inProject && hasItem ? { setNumber() } : nil,
            clearNumber: inProject && currentItem?.postOrder != nil ? { clearNumber() } : nil,
            toggleNumber: inProject && hasItem ? { toggleNumber() } : nil,
            moveNumber: inProject && currentItem?.postOrder != nil ? { moveNumber(by: $0) } : nil,
            toggleInfo: { toggleInfo() },
            toggleDetails: hasItem ? { toggleDetails() } : nil,
            toggleZoom: isVideo || image == nil ? nil : { toggleZoom() },
            toggleFilmstrip: { toggleFilmstrip() },
            toggleHistogram: isVideo ? nil : { toggleHistogram() },
            share: hasItem ? { share() } : nil,
            export: hasItem ? { export() } : nil,
            createAlbum: hasItem && !isCreatingAlbum ? { createAlbum() } : nil,
            removeFromProject: inProject && hasItem ? { removeFromProject() } : nil,
            openProjectMap: inProject && !library.items.isEmpty ? { openProjectMap() } : nil
        )
    }

    // MARK: Action helpers

    private func move(_ delta: Int) {
        let newIndex = index + delta
        guard itemIDs.indices.contains(newIndex) else { return }
        currentID = itemIDs[newIndex]
    }

    private func performCreateAlbum() {
        let name = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let item = currentItem else { return }
        if MacAlbumNames.isTaken(name) {
            notice = LoupeNotice(
                title: "Name Already Used",
                message: "An album called “\(name)” already exists. Choose another name."
            ) { showAlbumPrompt = true }
            return
        }
        isCreatingAlbum = true
        Task {
            defer { isCreatingAlbum = false }
            do {
                let (added, _) = try await PhotosSaver.createAlbum(named: name, from: [item])
                notice = LoupeNotice(
                    title: "Create Album",
                    message: added > 0
                        ? "Created “\(name)” with this photo."
                        : "Created “\(name)”, but this photo couldn't be added."
                )
            } catch {
                notice = LoupeNotice(title: "Create Album", message: "Couldn't create the album: \(error.localizedDescription)")
            }
        }
    }

    private func performCreateProject() {
        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, currentItem != nil else { return }
        if library.isProjectNameTaken(name) {
            notice = LoupeNotice(
                title: "Name Already Used",
                message: "A project called “\(name)” already exists. Choose another name."
            ) { showNewProjectPrompt = true }
            return
        }
        addToProject(library.createProject(named: name))
    }

    private func applyNumber() {
        guard let number = Int(numberText.trimmingCharacters(in: .whitespaces)), number >= 1 else { return }
        library.placePostOrder(ids: [currentID], startingAt: number)
    }

    /// Removes the shown photo from the project, moves on to the next one
    /// (or the previous, at the end) and closes when none are left.
    private func performRemoveFromProject() {
        let id = currentID
        let oldIndex = index
        library.removeFromOpenProject(ids: [id])
        itemIDs.removeAll { $0 == id }
        guard !itemIDs.isEmpty else { onClose(); return }
        currentID = itemIDs[min(oldIndex, itemIDs.count - 1)]
    }

    /// Zoom factor (relative to fit) at which one image pixel maps to one
    /// device pixel.
    private var actualPixelsZoom: CGFloat {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return 2 }
        let pixels: CGSize
        if let size = metaCache[currentID]?.pixelSize, size.width > 0, size.height > 0 {
            pixels = size
        } else if let rep = image?.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            pixels = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            return 2
        }
        let fit = min(canvasSize.width / pixels.width, canvasSize.height / pixels.height)
        let backing = NSScreen.main?.backingScaleFactor ?? 2
        return 1 / (fit * backing)
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // Leave ⌘/⌃/⌥ combinations to menu commands.
        if let numberKey = MacNumberKeys.action(
            key: press.key, characters: press.characters, modifiers: press.modifiers,
            isNumbering: false, isList: false), inProject {
            switch numberKey {
            case .toggleCurrent: toggleNumber()
            case .move(let delta): moveNumber(by: delta)
            case .numberSelection, .digit: return .ignored
            }
            return .handled
        }
        if !press.modifiers.intersection([.command, .control, .option]).isEmpty { return .ignored }
        switch press.key {
        case .escape:
            if showDetails { showDetails = false } else { close() }
            return .handled
        case .leftArrow:
            previousPhoto()
            return .handled
        case .rightArrow:
            nextPhoto()
            return .handled
        case .delete, .deleteForward:
            guard inProject else { return .ignored }
            removeFromProject()
            return .handled
        default:
            break
        }
        switch press.characters.lowercased() {
        case "0", "1", "2", "3", "4", "5":
            setRating(Int(press.characters) ?? 0)
        case "6": setLabel(.red)
        case "7": setLabel(.yellow)
        case "8": setLabel(.green)
        case "9": setLabel(.blue)
        case "p": togglePick()
        case "x": toggleReject()
        case "u": unflag()
        case "i": toggleInfo()
        case "h": toggleHistogram()
        case "f": toggleFilmstrip()
        case "z": toggleZoom()
        default: return .ignored
        }
        return .handled
    }

    // MARK: Loading

    /// Decode target for the photo on screen, in device pixels (nil = original).
    private func decodeTarget(for id: String, zoomed: Bool) -> Int? {
        ImageSizing.decodeTarget(
            view: canvasSize == .zero ? ImageSizing.fallbackViewSize : canvasSize,
            scale: ImageSizing.currentScale,
            imagePixels: metaCache[id]?.pixelSize,
            zoomed: zoomed
        )
    }

    private func loadCurrent() async {
        zoomToFit()
        player?.pause()
        player = nil
        sharpState = .idle
        shownFull = false
        guard let item = currentItem else { image = nil; return }
        let id = item.id
        if item.kind == .video {
            image = ThumbnailStore.shared.cachedPreview(for: item)
            await loadVideo(item)
            return
        }
        let target = decodeTarget(for: id, zoomed: false)
        if let hit = ThumbnailStore.shared.cachedSharp(for: item, maxPixel: target) {
            image = hit
            prefetchNeighbors(target: target)
            return
        }
        // Fast preview first (stretched, so show progress), then the sharp pass.
        image = ThumbnailStore.shared.cachedPreview(for: item)
        sharpState = .loading(progress: nil)
        if image == nil {
            let quick = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 640)
            guard currentID == id, !Task.isCancelled else { return }
            image = quick
        }
        let result = await ThumbnailStore.shared.sharpImage(for: item, maxPixel: target) { p in
            Task { @MainActor in
                if currentID == id, case .loading = sharpState { sharpState = .loading(progress: p) }
            }
        }
        guard currentID == id, !Task.isCancelled else { return }
        if let sharp = result.image { image = sharp }
        sharpState = result.isFinal ? .idle : (item.assetLocalID != nil ? .unavailable : .idle)
        prefetchNeighbors(target: target)
    }

    /// Zooming past fit needs every pixel: load the original on demand.
    private func upgradeToFull() async {
        guard zoom > 1.001, !shownFull, let item = currentItem, item.kind != .video else { return }
        let id = item.id
        if let hit = ThumbnailStore.shared.cachedSharp(for: item, maxPixel: nil) {
            image = hit; shownFull = true; return
        }
        sharpState = .loading(progress: nil)
        let result = await ThumbnailStore.shared.sharpImage(for: item, maxPixel: nil) { p in
            Task { @MainActor in
                if currentID == id, case .loading = sharpState { sharpState = .loading(progress: p) }
            }
        }
        guard currentID == id, !Task.isCancelled else { return }
        if let full = result.image, result.isFinal { image = full; shownFull = true }
        sharpState = result.isFinal ? .idle : .unavailable
    }

    /// macOS has no audio session to configure (that iOS fix is for the
    /// mute switch); just make sure the player is never muted.
    private func loadVideo(_ item: CardItem) async {
        let id = item.id
        var newPlayer: AVPlayer?
        if let url = item.videoURL {
            newPlayer = AVPlayer(url: url)
        } else if let assetID = item.assetLocalID,
                  let playerItem = await PhotoLibrarySource.shared.playerItem(assetID: assetID) {
            newPlayer = AVPlayer(playerItem: playerItem)
        }
        guard currentID == id, !Task.isCancelled, let newPlayer else { return }
        newPlayer.isMuted = false
        newPlayer.volume = 1
        player = newPlayer
        newPlayer.play()
    }

    private func prefetchNeighbors(target: Int?) {
        var neighbors: [CardItem] = []
        for delta in [1, -1, 2] {
            let n = index + delta
            if itemIDs.indices.contains(n), let item = library.item(id: itemIDs[n]) { neighbors.append(item) }
        }
        ThumbnailStore.shared.prefetchSharp(items: neighbors, maxPixel: target)
    }

    /// Only while the histogram is visible, and never for videos.
    private func recomputeHistogram() async {
        guard histogramVisible, !isVideo, let image else {
            histogram = nil
            return
        }
        let id = currentID
        let result = await HistogramEngine.compute(from: image)
        guard currentID == id, !Task.isCancelled else { return }
        histogram = result
    }

    private func loadMetadata() async {
        guard let item = currentItem else { return }
        let id = item.id
        if let assetID = item.assetLocalID {
            if metaCache[id] == nil {
                var meta = ImageMeta()
                if let info = await PhotoLibrarySource.shared.basicInfo(assetID: assetID) {
                    meta.pixelSize = info.pixelSize
                    meta.captureDate = info.creationDate
                    meta.durationSeconds = info.durationSeconds
                }
                meta.cameraModel = item.camera
                metaCache[id] = meta
            }
            if filenameCache[id] == nil, let name = await PhotoLibrarySource.shared.originalFilename(assetID: assetID) {
                filenameCache[id] = name
            }
            // Full EXIF needs the original bytes: only while the overlay
            // shows, at most once per item, never retried after a failure.
            guard infoOverlayVisible, item.kind != .video,
                  !exifLoaded.contains(id), !exifFailed.contains(id) else { return }
            guard let data = await PhotoLibrarySource.shared.imageData(assetID: assetID) else {
                exifFailed.insert(id)
                return
            }
            var meta = ThumbnailStore.assetMeta(from: data)
            if meta.cameraModel == nil { meta.cameraModel = item.camera }
            if meta.pixelSize == nil { meta.pixelSize = metaCache[id]?.pixelSize }
            if meta.captureDate == nil { meta.captureDate = metaCache[id]?.captureDate }
            metaCache[id] = meta
            exifLoaded.insert(id)
            return
        }
        if item.kind == .video, sizeCache[id] == nil, let url = item.videoURL {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
            sizeCache[id] = bytes ?? 0
        }
        guard metaCache[id] == nil, let url = item.videoURL ?? item.previewURL else { return }
        metaCache[id] = await ThumbnailStore.metadata(for: url)
    }
}

// MARK: - Focused loupe actions (menu bar)

/// What the menu bar can do to the photo shown in the loupe, published as
/// the focused scene value `\.macLoupeActions` while the loupe is open.
/// Nil closures are unavailable right now (menu item disabled).
struct MacLoupeActions {
    var next: (() -> Void)?
    var previous: (() -> Void)?
    var setRating: (Int) -> Void
    var pick: () -> Void
    var reject: () -> Void
    var unflag: () -> Void
    var setLabel: (ColorLabel) -> Void
    var setNumber: (() -> Void)?
    var clearNumber: (() -> Void)?
    var toggleNumber: (() -> Void)?
    var moveNumber: ((Int) -> Void)?
    var toggleInfo: () -> Void
    var toggleDetails: (() -> Void)?
    var toggleZoom: (() -> Void)?
    var toggleFilmstrip: () -> Void
    var toggleHistogram: (() -> Void)?
    var share: (() -> Void)?
    var export: (() -> Void)?
    var createAlbum: (() -> Void)?
    var removeFromProject: (() -> Void)?
    var openProjectMap: (() -> Void)?
}

private struct MacLoupeActionsKey: FocusedValueKey {
    typealias Value = MacLoupeActions
}

extension FocusedValues {
    var macLoupeActions: MacLoupeActions? {
        get { self[MacLoupeActionsKey.self] }
        set { self[MacLoupeActionsKey.self] = newValue }
    }
}

/// Title + message for the loupe's single result/error alert. `then` runs
/// after OK (e.g. reopen a name prompt after a name clash, text kept).
private struct LoupeNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var then: (() -> Void)? = nil
}

/// Label swatch colors (local so this file doesn't depend on, or collide
/// with, a shared ColorLabel color extension).
private func labelTint(_ label: ColorLabel) -> Color {
    switch label {
    case .red: return .red
    case .yellow: return .yellow
    case .green: return .green
    case .blue: return .blue
    case .purple: return .purple
    }
}

/// Native macOS video player (inline controls), wrapped for SwiftUI.
struct MacPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
