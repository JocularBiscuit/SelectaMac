import SwiftUI
import SwiftData
import MapKit
import AppKit

// Mac port of the iOS app's PhotoMapView.swift: one photo's mini map, a
// project's photos on a map, and every project on one map. The map views are
// built to be shown as sheets (or in their own window): a header with the
// title and a Done button, Escape closes.

// MARK: - Finding locations

/// A photo with a known capture location.
struct LocatedPhoto: Identifiable {
    let item: CardItem
    let point: GeoPoint
    var id: String { item.id }
}

enum PhotoLocations {
    /// Capture locations for `items`, in their original order. Photos-library
    /// assets come from PhotoKit's index in batches (no download); card/folder
    /// files have their EXIF GPS read with ImageIO, a few at a time. Videos
    /// from a card are skipped (their location isn't in EXIF).
    static func locate(_ items: [CardItem]) async -> [LocatedPhoto] {
        var points: [String: GeoPoint] = [:]

        let assetPairs = items.compactMap { item in item.assetLocalID.map { (item.id, $0) } }
        if !assetPairs.isEmpty {
            let byAsset = await Task.detached(priority: .userInitiated) { () -> [String: GeoPoint] in
                var found: [String: GeoPoint] = [:]
                var index = 0
                while index < assetPairs.count {
                    let chunk = Array(assetPairs[index..<min(index + 500, assetPairs.count)])
                    index += chunk.count
                    found.merge(PhotoLibrarySource.shared.coordinates(for: chunk.map(\.1))) { a, _ in a }
                }
                return found
            }.value
            for (id, assetID) in assetPairs {
                if let point = byAsset[assetID] { points[id] = point }
            }
        }

        let files = items.compactMap { item -> (String, URL)? in
            guard item.assetLocalID == nil, item.kind != .video,
                  let url = item.jpegURL ?? item.rawURL else { return nil }
            return (item.id, url)
        }
        var next = 0
        while next < files.count {
            let chunk = files[next..<min(next + 8, files.count)]
            next += chunk.count
            await withTaskGroup(of: (String, GeoPoint?).self) { group in
                for (id, url) in chunk {
                    group.addTask { (id, await ThumbnailStore.metadata(for: url).coordinate) }
                }
                for await (id, point) in group {
                    if let point { points[id] = point }
                }
            }
        }

        return items.compactMap { item in points[item.id].map { LocatedPhoto(item: item, point: $0) } }
    }
}

/// A camera that shows every point with room to spare — MapKit's
/// `.automatic` fits pins edge to edge, cutting thumbnail pins in half. A
/// single point gets a neighborhood-sized view rather than street level.
///
/// Mac maps are landscape windows of varying shape, so both spans are grown
/// to match each other at a ~1.5 aspect (with Mercator's cos(latitude)
/// shrink of longitude): whichever side MapKit fits by, nothing falls off.
func fittedCamera(_ points: [GeoPoint]) -> MapCameraPosition {
    guard let first = points.first else { return .automatic }
    if points.count == 1 {
        return .region(MKCoordinateRegion(center: first.clCoordinate,
                                          latitudinalMeters: 3000, longitudinalMeters: 3000))
    }
    let lats = points.map(\.latitude), lons = points.map(\.longitude)
    let minLat = lats.min()!, maxLat = lats.max()!, minLon = lons.min()!, maxLon = lons.max()!
    let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
    let aspect = 1.5
    let shrink = max(0.05, cos(center.latitude * .pi / 180))
    let latSpan = (maxLat - minLat) * 1.6
    let lonSpan = (maxLon - minLon) * 1.6
    let span = MKCoordinateSpan(
        latitudeDelta: min(170, max(0.02, latSpan, lonSpan * shrink / aspect)),
        longitudeDelta: min(355, max(0.02, lonSpan, latSpan * aspect / shrink))
    )
    return .region(MKCoordinateRegion(center: center, span: span))
}

extension GeoPoint {
    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Opens this spot in Apple Maps (macOS routes maps.apple.com to the
    /// Maps app).
    var appleMapsURL: URL? {
        URL(string: "https://maps.apple.com/?ll=\(latitude),\(longitude)&q=Photo")
    }
}

// MARK: - Map filters

/// What the map's filter row narrows pins to: a flag/number scope plus a
/// minimum star rating. Applied to the photos' own marks.
struct MapFilter: Hashable {
    enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case picks = "Picks"
        case notPicks = "Not Picks"
        case rejects = "Rejects"
        case numbered = "Numbered"
        var id: String { rawValue }
    }
    var scope: Scope = .all
    var minStars = 0

    var isActive: Bool { scope != .all || minStars > 0 }

    func matches(_ item: CardItem, number: Int?) -> Bool {
        guard item.rating >= minStars else { return false }
        switch scope {
        case .all: return true
        case .picks: return item.flag == .pick
        case .notPicks: return item.flag != .pick
        case .rejects: return item.flag == .reject
        case .numbered: return number != nil
        }
    }

    /// Starts the map on whatever tab the grid had open.
    init(folder: Library.ProjectFolder = .all) {
        switch folder {
        case .all: scope = .all
        case .picks: scope = .picks
        case .notPicks: scope = .notPicks
        case .rejects: scope = .rejects
        case .numbered: scope = .numbered
        }
    }
}

/// Always-visible filter row for the maps: scope chips + a stars menu.
/// Chips keep one font weight and size in both states, so nothing shifts
/// when one is clicked.
struct MapFilterBar: View {
    @Binding var filter: MapFilter

    var body: some View {
        HStack(spacing: 6) {
            ForEach(MapFilter.Scope.allCases) { scope in
                let active = filter.scope == scope
                Button {
                    filter.scope = scope
                } label: {
                    Text(scope.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(active ? Color.black : Theme.textSecondary)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(active ? Theme.accent : Theme.surfaceElevated, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Menu {
                Picker("Minimum stars", selection: $filter.minStars) {
                    Text("Any rating").tag(0)
                    ForEach(1...5, id: \.self) { n in
                        Text(String(repeating: "★", count: n) + (n < 5 ? " or more" : "")).tag(n)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                // Fixed width so "Stars" ↔ "≥3" never resizes the control.
                HStack(spacing: 4) {
                    Image(systemName: filter.minStars > 0 ? "star.fill" : "star")
                    Text(filter.minStars > 0 ? "≥\(filter.minStars)" : "Stars")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(filter.minStars > 0 ? Color.black : Theme.textSecondary)
                .frame(width: 58)
                .padding(.vertical, 5)
                .background(filter.minStars > 0 ? Theme.star : Theme.surfaceElevated, in: Capsule())
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }
}

/// Shown on a map when filters leave nothing to pin.
private struct NoMatchingPins: View {
    var onReset: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text("No photos match this filter")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Button("Show All", action: onReset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared states for the two big maps.
private struct MapPlaceholder: View {
    enum Kind { case loading, empty(String) }
    let kind: Kind

    var body: some View {
        VStack(spacing: 10) {
            switch kind {
            case .loading:
                ProgressView().controlSize(.small)
                Text("Finding locations…")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            case .empty(let message):
                Image(systemName: "mappin.slash")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                Text("No location data")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Sheet header: title on the left, Done on the right (Escape closes).
private struct MapSheetHeader: View {
    let title: String
    var onDone: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer()
            Button("Done", action: onDone)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }
}

/// Small rounded caption pinned to the bottom of a map.
private struct MapCaption: View {
    let lines: [String]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(lines, id: \.self) { Text(verbatim: $0) }
        }
        .font(.caption.monospacedDigit())
        .multilineTextAlignment(.center)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .allowsHitTesting(false)
    }
}

// MARK: - One photo's location (Details / info panel)

/// Small map with a pin, the coordinates, and an "Open in Maps" button.
/// Map tiles come from Apple and need a connection; without one the pin and
/// coordinates still show on an empty grid.
struct MacLocationMiniMap: View {
    let point: GeoPoint
    @Environment(\.openURL) private var openURL

    init(point: GeoPoint) {
        self.point = point
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Map(initialPosition: .region(MKCoordinateRegion(
                center: point.clCoordinate,
                latitudinalMeters: 1500,
                longitudinalMeters: 1500
            ))) {
                Marker("", coordinate: point.clCoordinate)
                    .tint(Theme.accent)
            }
            .mapControls { MapZoomStepper() }
            .frame(height: 180)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .id(point)   // recenter when the shown photo changes

            HStack {
                Text(point.displayText)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                Spacer()
                Button {
                    if let url = point.appleMapsURL { openURL(url) }
                } label: {
                    Label("Open in Maps", systemImage: "map")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.link)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - All of a project's photos on a map

/// Every located photo in `items` as a thumbnail pin. Clicking a pin hands
/// its id to `onSelect` (the loupe jumps there) and closes the map.
struct MacProjectMapView: View {
    let title: String
    let items: [CardItem]
    var onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var located: [LocatedPhoto]?
    @State private var filter: MapFilter

    init(title: String, items: [CardItem], onSelect: @escaping (String) -> Void, filter: MapFilter = MapFilter()) {
        self.title = title
        self.items = items
        self.onSelect = onSelect
        _filter = State(initialValue: filter)
    }

    /// Pins left after the filter row (marks are read live from the items
    /// passed in, numbers from each item's postOrder).
    private var shownPins: [LocatedPhoto] {
        (located ?? []).filter { filter.matches($0.item, number: $0.item.postOrder) }
    }

    var body: some View {
        VStack(spacing: 0) {
            MapSheetHeader(title: title) { dismiss() }
            MapFilterBar(filter: $filter)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .frame(minWidth: 700, idealWidth: 960, minHeight: 500, idealHeight: 680)
        .preferredColorScheme(.dark)
        .task { located = await PhotoLocations.locate(items) }
    }

    @ViewBuilder
    private var content: some View {
        if let located {
            if located.isEmpty {
                MapPlaceholder(kind: .empty("None of these \(items.count) photos has a geotag."))
            } else if shownPins.isEmpty {
                NoMatchingPins { filter = MapFilter() }
            } else {
                let shown = shownPins
                Map(initialPosition: fittedCamera(shown.map(\.point))) {
                    ForEach(shown) { photo in
                        Annotation("", coordinate: photo.point.clCoordinate) {
                            MapThumb(item: photo.item)
                                .help(photo.item.baseName)
                                .onTapGesture {
                                    onSelect(photo.id)
                                    dismiss()
                                }
                        }
                    }
                }
                .mapControls {
                    MapZoomStepper()
                    MapCompass()
                }
                .id(filter)   // refit the camera to what the filter shows
                .overlay(alignment: .bottom) {
                    MapCaption(lines: [filter.isActive
                        ? "\(shown.count) of \(located.count) located \(located.count == 1 ? "photo matches" : "photos match")"
                        : "\(located.count) of \(items.count) \(items.count == 1 ? "photo has" : "photos have") a location · click one to view it"])
                }
            }
        } else {
            MapPlaceholder(kind: .loading)
        }
    }
}

/// A pin that is the photo itself: small rounded thumbnail with a border.
private struct MapThumb: View {
    let item: CardItem
    var border: Color = .white
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Theme.cell
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(border, lineWidth: border == .white ? 2 : 3))
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .contentShape(Rectangle())
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 120)
        }
    }
}

// MARK: - Every project on one map (project overview)

/// All projects' located photos on one map, color-coded by project, with a
/// chip row to show/hide projects. Covers Photos-library members (located
/// straight from PhotoKit); photos that live on a card/folder need that card
/// mounted, so they're counted in a note instead of pinned. Clicking a pin
/// opens its project.
struct MacAllProjectsMapView: View {
    let projects: [ProjectRecord]
    /// Applies stored stars/flags to items loaded for the map (projects
    /// that aren't open don't have their marks in memory).
    var annotate: ([CardItem]) -> [CardItem]
    var onOpenProject: (ProjectRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter = MapFilter()
    @State private var pins: [ProjectPin]?
    @State private var cardOnlyCount = 0
    @State private var hidden: Set<PersistentIdentifier> = []

    init(projects: [ProjectRecord],
         annotate: @escaping ([CardItem]) -> [CardItem],
         onOpenProject: @escaping (ProjectRecord) -> Void) {
        self.projects = projects
        self.annotate = annotate
        self.onOpenProject = onOpenProject
    }

    /// Distinct, dark-theme-friendly project colors, cycled by position.
    static let palette: [Color] = [
        Color(red: 0.38, green: 0.64, blue: 1.00),  // blue
        Color(red: 1.00, green: 0.62, blue: 0.26),  // orange
        Color(red: 0.36, green: 0.84, blue: 0.52),  // green
        Color(red: 0.95, green: 0.38, blue: 0.55),  // pink
        Color(red: 0.72, green: 0.52, blue: 1.00),  // violet
        Color(red: 0.98, green: 0.86, blue: 0.30),  // yellow
        Color(red: 0.30, green: 0.85, blue: 0.88),  // teal
        Color(red: 0.92, green: 0.40, blue: 0.32),  // red
    ]

    struct ProjectPin: Identifiable {
        let id: String           // project + photo id (a photo can be in several projects)
        let projectID: PersistentIdentifier
        let item: CardItem
        let point: GeoPoint
        /// Posting number within this pin's project, if any.
        let number: Int?
    }

    /// What the camera is fitted to; changing it refits.
    private struct FitKey: Hashable {
        let hidden: Set<PersistentIdentifier>
        let filter: MapFilter
    }

    private func color(for projectID: PersistentIdentifier) -> Color {
        let index = projects.firstIndex { $0.persistentModelID == projectID } ?? 0
        return Self.palette[index % Self.palette.count]
    }

    private var visiblePins: [ProjectPin] {
        (pins ?? []).filter { pin in
            !hidden.contains(pin.projectID) && filter.matches(pin.item, number: pin.number)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            MapSheetHeader(title: "All Projects") { dismiss() }
            chipBar
            MapFilterBar(filter: $filter)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .frame(minWidth: 700, idealWidth: 1000, minHeight: 500, idealHeight: 700)
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    // MARK: Chips (show/hide projects)

    private var chipBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                chip(title: "All", color: nil, active: hidden.isEmpty) {
                    hidden = []
                }
                ForEach(projects, id: \.persistentModelID) { project in
                    let id = project.persistentModelID
                    let count = (pins ?? []).filter { $0.projectID == id }.count
                    chip(title: pins == nil ? project.name : "\(project.name) \(count)",
                         color: color(for: id),
                         active: !hidden.contains(id)) {
                        toggle(id)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.never)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    /// From "All", clicking a project shows just that one; after that,
    /// clicks add or remove projects; hiding the last one returns to All.
    private func toggle(_ id: PersistentIdentifier) {
        if hidden.isEmpty {
            hidden = Set(projects.map(\.persistentModelID)).subtracting([id])
        } else if hidden.contains(id) {
            hidden.remove(id)
        } else {
            hidden.insert(id)
            if hidden.count == projects.count { hidden = [] }
        }
    }

    private func chip(title: String, color: Color?, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let color {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Text(title)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Theme.textPrimary : Theme.textTertiary)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(active ? Theme.surfaceElevated : Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(active ? (color ?? Theme.accent) : Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Map

    @ViewBuilder
    private var content: some View {
        if let pins {
            if pins.isEmpty {
                MapPlaceholder(kind: .empty("None of your projects' photos has a geotag."))
            } else if visiblePins.isEmpty {
                NoMatchingPins {
                    filter = MapFilter()
                    hidden = []
                }
            } else {
                let shown = visiblePins
                // Thumbnails for a manageable number of pins; colored dots
                // beyond that, so a big library stays smooth.
                let useThumbs = shown.count <= 150
                Map(initialPosition: fittedCamera(shown.map(\.point))) {
                    ForEach(shown) { pin in
                        Annotation("", coordinate: pin.point.clCoordinate) {
                            Group {
                                if useThumbs {
                                    MapThumb(item: pin.item, border: color(for: pin.projectID))
                                } else {
                                    Circle()
                                        .fill(color(for: pin.projectID))
                                        .frame(width: 14, height: 14)
                                        .overlay(Circle().stroke(.white, lineWidth: 2))
                                        .contentShape(Circle())
                                }
                            }
                            .help(projects.first { $0.persistentModelID == pin.projectID }?.name ?? "")
                            .onTapGesture { open(pin.projectID) }
                        }
                    }
                }
                .mapControls {
                    MapZoomStepper()
                    MapCompass()
                }
                .id(FitKey(hidden: hidden, filter: filter))   // refit to what's shown
                .overlay(alignment: .bottom) {
                    MapCaption(lines: captionLines(shown: shown.count))
                }
            }
        } else {
            MapPlaceholder(kind: .loading)
        }
    }

    private func captionLines(shown: Int) -> [String] {
        var lines = ["\(shown) \(shown == 1 ? "photo" : "photos") with a location · click one to open its project"]
        if cardOnlyCount > 0 {
            lines.append("\(cardOnlyCount) card/folder \(cardOnlyCount == 1 ? "photo isn't" : "photos aren't") shown here — open their project to map them")
        }
        return lines
    }

    private func open(_ projectID: PersistentIdentifier) {
        guard let project = projects.first(where: { $0.persistentModelID == projectID }) else { return }
        dismiss()
        onOpenProject(project)
    }

    // MARK: Loading

    private func load() async {
        let prefix = "photoslib|"
        var assetIDsByProject: [(PersistentIdentifier, [String])] = []
        var numbersByProject: [PersistentIdentifier: [String: Int]] = [:]
        var cardOnly = 0
        for project in projects {
            let id = project.persistentModelID
            let photoIDs = project.itemIDs.filter { $0.hasPrefix(prefix) }
            cardOnly += project.itemIDs.count - photoIDs.count
            assetIDsByProject.append((id, photoIDs.map { String($0.dropFirst(prefix.count)) }))
            numbersByProject[id] = project.postOrder
        }
        let allAssetIDs = Array(Set(assetIDsByProject.flatMap(\.1)))

        // Locations first (cheap, batched), then items only for located ones.
        let points = await Task.detached(priority: .userInitiated) { () -> [String: GeoPoint] in
            var found: [String: GeoPoint] = [:]
            var index = 0
            while index < allAssetIDs.count {
                let chunk = Array(allAssetIDs[index..<min(index + 500, allAssetIDs.count)])
                index += chunk.count
                found.merge(PhotoLibrarySource.shared.coordinates(for: chunk)) { a, _ in a }
            }
            return found
        }.value
        let items = annotate(await PhotoLibrarySource.shared.loadAssets(lowercasedLocalIDs: Array(points.keys)))
        var itemByAsset: [String: CardItem] = [:]
        for item in items { itemByAsset[String(item.id.dropFirst(prefix.count))] = item }

        var result: [ProjectPin] = []
        for (projectIndex, (projectID, assetIDs)) in assetIDsByProject.enumerated() {
            for assetID in assetIDs {
                guard let point = points[assetID], let item = itemByAsset[assetID] else { continue }
                result.append(ProjectPin(
                    id: "\(projectIndex)#\(assetID)",
                    projectID: projectID,
                    item: item,
                    point: point,
                    number: numbersByProject[projectID]?[prefix + assetID]
                ))
            }
        }
        cardOnlyCount = cardOnly
        pins = result
    }
}
