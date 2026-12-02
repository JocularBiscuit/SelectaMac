import Foundation
import SwiftUI
import SwiftData
import Observation
import os

/// Central view model: owns the open card, the item list, ratings, undo,
/// and filter/sort state.
@MainActor
@Observable
final class Library {

    // MARK: State

    /// Where the open "card" comes from: a folder on disk (SD card, Files),
    /// a Photos-library album browsed in place, or a project (which can mix
    /// members gathered from either — re-resolved live, nothing copied).
    enum SourceKind: Equatable { case folder, photoAlbum, project }

    /// What the open grid is *for*: culling (rate/flag/loupe — projects) or
    /// selecting (a Photos-gallery album or a folder/card; pick photos → add
    /// to a project → rate there). No rating happens in `.select` mode.
    enum BrowseMode: Equatable { case cull, select }
    private(set) var browseMode: BrowseMode = .cull
    var isSelectingFromGallery: Bool { browseMode == .select }

    /// Sub-view within an open project: everything, or the automatic
    /// Picks/Rejects smart folders (derived from each item's flag — no
    /// separate assignment step).
    enum ProjectFolder: Equatable { case all, picks, notPicks, rejects, numbered }
    var projectFolder: ProjectFolder = .all { didSet { pruneSelectionToFiltered() } }

    /// True while the photos on screen are in posting order (1, 2, 3 …): the
    /// Numbered tab, or the Number sort ascending. Only then can dragging a
    /// photo mean "put it here in the order".
    var isShowingPostingOrder: Bool {
        openedProject != nil && (projectFolder == .numbered || (sortKey == .postingOrder && sortAscending))
    }

    /// Filters shown only while picking photos from a source (`.select`
    /// mode) — narrowing a big album down before adding to a project.
    enum GalleryMediaFilter: Equatable { case all, photosOnly, videosOnly }
    enum GalleryRawFilter: Equatable { case all, rawOnly, normalOnly }
    /// Order of the photo picker: like Photos (newest additions first) or by
    /// when each photo was taken.
    enum GallerySort: String, CaseIterable, Equatable {
        case recentlyAdded = "Recently Added"
        case dateTaken = "Date Taken"
    }
    var gallerySort: GallerySort = .recentlyAdded
    var galleryMediaFilter: GalleryMediaFilter = .all { didSet { pruneSelectionToFiltered() } }
    var galleryRawFilter: GalleryRawFilter = .all {
        didSet {
            pruneSelectionToFiltered()
            // The RAW/Normal filters need every item's RAW status, not just
            // the visible cells' — otherwise unchecked items are hidden,
            // never scroll into view, and never get checked ("No matches").
            if galleryRawFilter != .all { backfillRawFlags() }
        }
    }
    /// (checked, total) while a whole-album RAW check runs; nil otherwise.
    /// Drives the "Checking for RAW…" progress instead of an empty grid.
    private(set) var rawScanProgress: (done: Int, total: Int)?

    private(set) var items: [CardItem] = []
    private(set) var cardName: String?
    private(set) var cardRootURL: URL?
    private(set) var cardKey: String = ""
    private(set) var sourceKind: SourceKind?
    /// Photos-library album backing the open card (nil for folder cards).
    private(set) var albumLocalID: String?
    /// The project currently open for culling (nil outside a project). Set by
    /// `openProject`, distinct from `activeProject` (a filter that can scope
    /// any already-open card down to one project's members).
    private(set) var openedProject: ProjectRecord?
    /// The project being gathered INTO by the current "add photos" flow
    /// (browsing a source in `.select` mode to add to a specific project).
    var targetProject: ProjectRecord?
    /// Bumped every time a card open/scan finishes delivering items (folder
    /// scan or album load). Lets views react to "the scan for the current
    /// card completed" instead of guessing from item counts.
    private(set) var scanGeneration = 0
    var isLoading = false
    var cardUnavailable = false
    var loadError: String?
    /// Non-error, informational note about the just-opened source (e.g. "N of
    /// this project's photos live on a card/folder and aren't shown here").
    /// Surfaced as a transient banner — never as the "Couldn't open" alert,
    /// which is reserved for genuine open failures (`loadError`).
    var infoNote: String?

    // Filter & sort. Changing any filter prunes the selection so batch
    // actions can never silently hit shots the user can no longer see.
    var ratingFilter: RatingFilterMode = .off { didSet { pruneSelectionToFiltered() } }
    var flagFilter: FlagFilter = .any { didSet { pruneSelectionToFiltered() } }
    /// Multi-select label filter: ColorLabel raw values, plus "none" for
    /// unlabeled. Empty set = label filter off.
    var labelFilter: Set<String> = [] { didSet { pruneSelectionToFiltered() } }
    var typeFilter: TypeFilter = .any { didSet { pruneSelectionToFiltered() } }
    var activeProject: ProjectRecord? { didSet { pruneSelectionToFiltered() } }
    var sortKey: SortKey = .captureTime {
        // Posting order reads naturally 1, 2, 3… so switching to it starts
        // ascending (every other key defaults to descending/newest first).
        didSet { if sortKey == .postingOrder && oldValue != .postingOrder { sortAscending = true } }
    }
    var sortAscending = false   // newest first by default

    static let unlabeledFilterToken = "none"

    // Selection (grid multi-select)
    var selectionMode = false
    var selection: Set<String> = [] {
        didSet { trackSelectionOrder(from: oldValue) }
    }
    /// Selected ids in the order they were selected (tap order). `selection`
    /// itself is an unordered Set used everywhere, so the order is derived by
    /// watching its changes — no call site that edits the Set needs to know.
    /// Used to number photos in posting order.
    @ObservationIgnored private(set) var selectionOrder: [String] = []
    /// The "current photo": where the keyboard is in the grid, the list and
    /// the loupe (see `MacCursor`). Not necessarily selected.
    var cursorID: String?

    private var indexByID: [String: Int] = [:]
    private var undoStack: [UndoEntry] = []
    private var sidecarTasks: [String: Task<Void, Never>] = [:]
    /// Guards openProject's async multi-source load: if the user opens a
    /// different source before it finishes, its result is discarded instead
    /// of stomping whatever loaded after it.
    private var openRequestToken = UUID()
    /// Result line of the last "add files" run, shown once the project has
    /// reloaded (opening a project resets `infoNote`).
    private var pendingAddNote: String?
    /// Photos from the last add that may duplicate others (same content, not
    /// exact). Handed to `duplicateReviewIDs` when the project reloads.
    private var pendingReviewIDs: Set<String>?
    /// Set while the info note offers "Review duplicates": the photos that
    /// were just added and look like copies of others.
    var duplicateReviewIDs: Set<String>?
    /// Where duplicate matching reads its facts. Tests swap in fakes.
    @ObservationIgnored var duplicateProviders: DuplicateProviders = .live
    private var isAddingSelection = false
    private let context: ModelContext

    /// Settings store. Injected so tests use a throwaway suite: the test
    /// bundle runs inside the app (TEST_HOST), so touching
    /// `UserDefaults.standard` there flips the user's real settings. That
    /// is exactly how "Write XMP sidecars" ended up stuck off.
    @ObservationIgnored private let defaults: UserDefaults
    private var writeSidecarsToCard: Bool {
        defaults.object(forKey: SettingsKeys.writeSidecarsToCard) as? Bool ?? true
    }
    private var sidecarIncludesExtension: Bool {
        defaults.bool(forKey: SettingsKeys.sidecarIncludesExtension)
    }
    /// Folders a sidecar write already failed in this run: each is logged
    /// and noted to the user once, not on every rating.
    @ObservationIgnored private var sidecarFailedFolders: Set<String> = []

    struct UndoEntry {
        let itemID: String
        let rating: Int
        let flag: Flag
        let label: ColorLabel?
    }

    init(context: ModelContext, defaults: UserDefaults = .standard) {
        self.context = context
        self.defaults = defaults
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var hasCard: Bool { sourceKind != nil }

    func item(id: String) -> CardItem? {
        guard let idx = indexByID[id] else { return nil }
        return items[idx]
    }

    // MARK: Filtered & sorted view

    /// Bumped whenever `items` is reassigned OR any single item's fields
    /// change in place (rating/flag/label edits, undo, the camera/RAW
    /// background backfills). Used INSTEAD of comparing the whole `items`
    /// array by value in the cache check below.
    ///
    /// That used to rely on Array's copy-on-write "same buffer" fast path
    /// staying intact — but a single in-place edit like `items[idx].x = y`
    /// forces Swift to COPY THE WHOLE ARRAY before mutating one element
    /// (since the cached fingerprint still held a reference to the old
    /// buffer), which breaks the fast path for every comparison afterward:
    /// every subsequent `filteredItems` read fell back to a full O(n)
    /// element-by-element comparison, found it changed, and did a full
    /// O(n log n) recompute — on EVERY single item mutation. For a
    /// background backfill touching thousands of items in small batches,
    /// that compounded into exactly the severe scroll lag reported ("super
    /// super laggy" picking from a real Photos library). A revision counter
    /// makes the cache check a single Int comparison regardless of library
    /// size, no matter how items were mutated.
    @ObservationIgnored private var itemsRevision = 0

    /// Everything the filtered/sorted view depends on. Compared on each
    /// access so one change recomputes at most once, no matter how many
    /// times a render pass reads `filteredItems`.
    private struct FilterFingerprint: Equatable {
        var itemsRevision: Int
        var ratingFilter: RatingFilterMode
        var flagFilter: FlagFilter
        var labelFilter: Set<String>
        var typeFilter: TypeFilter
        var projectItemIDs: [String]?
        var projectFolder: ProjectFolder
        var galleryMediaFilter: GalleryMediaFilter
        var galleryRawFilter: GalleryRawFilter
        var gallerySort: GallerySort
        var sortKey: SortKey
        var sortAscending: Bool
    }

    @ObservationIgnored private var filterCacheKey: FilterFingerprint?
    @ObservationIgnored private var filterCacheResult: [CardItem] = []

    /// Memoized: re-filters and re-sorts only when items or any filter/sort
    /// input actually changed; repeated reads within a render are free.
    var filteredItems: [CardItem] {
        let fingerprint = FilterFingerprint(
            itemsRevision: itemsRevision,
            ratingFilter: ratingFilter,
            flagFilter: flagFilter,
            labelFilter: labelFilter,
            typeFilter: typeFilter,
            projectItemIDs: activeProject?.itemIDs,
            projectFolder: projectFolder,
            galleryMediaFilter: galleryMediaFilter,
            galleryRawFilter: galleryRawFilter,
            gallerySort: gallerySort,
            sortKey: sortKey,
            sortAscending: sortAscending
        )
        if fingerprint == filterCacheKey { return filterCacheResult }
        let result = computeFilteredItems()
        filterCacheKey = fingerprint
        filterCacheResult = result
        return result
    }

    private func computeFilteredItems() -> [CardItem] {
        let projectIDs: Set<String>? = activeProject.map { Set($0.itemIDs) }
        var result = items.filter { item in
            if !ratingFilter.matches(item.rating) { return false }
            switch flagFilter {
            case .any: break
            case .pick: if item.flag != .pick { return false }
            case .reject: if item.flag != .reject { return false }
            case .unflagged: if item.flag != .none { return false }
            }
            if !labelFilter.isEmpty {
                let token = item.label?.rawValue ?? Self.unlabeledFilterToken
                if !labelFilter.contains(token) { return false }
            }
            switch typeFilter {
            case .any: break
            case .rawPlusJpeg: if item.kind != .rawPlusJpeg { return false }
            case .rawOnly: if item.kind != .rawOnly { return false }
            case .jpegOnly: if item.kind != .jpegOnly { return false }
            case .video: if item.kind != .video { return false }
            }
            if let projectIDs, !projectIDs.contains(item.id) { return false }
            switch projectFolder {
            case .all: break
            case .picks: if item.flag != .pick { return false }
            case .notPicks: if item.flag == .pick { return false }
            case .rejects: if item.flag != .reject { return false }
            case .numbered: if item.postOrder == nil { return false }
            }
            if browseMode == .select {
                switch galleryMediaFilter {
                case .all: break
                case .photosOnly: if item.kind == .video { return false }
                case .videosOnly: if item.kind != .video { return false }
                }
                switch galleryRawFilter {
                case .all: break
                // Not-yet-determined items (assetIsRaw == nil, still being
                // backfilled) are excluded from BOTH specific filters rather
                // than guessed at — they'll appear as soon as the check
                // completes, instead of briefly showing in the wrong bucket.
                case .rawOnly: if item.assetIsRaw != true { return false }
                case .normalOnly: if item.assetIsRaw != false { return false }
                }
            }
            return true
        }
        // The picker has its own order (newest first either way); the
        // culling sort menu doesn't apply there.
        if browseMode == .select {
            switch gallerySort {
            case .recentlyAdded:
                result.sort { ($0.addedOrder ?? -1, $0.fileDate) > ($1.addedOrder ?? -1, $1.fileDate) }
            case .dateTaken:
                result.sort { $0.fileDate > $1.fileDate }
            }
            return result
        }
        // The Numbered tab is the posting order itself: always 1, 2, 3 …,
        // whatever the sort menu says.
        if projectFolder == .numbered, openedProject != nil {
            result.sort { ($0.postOrder ?? .max, $0.baseName) < ($1.postOrder ?? .max, $1.baseName) }
            return result
        }
        result.sort { a, b in
            let ordered: Bool
            switch sortKey {
            case .captureTime: ordered = a.fileDate == b.fileDate ? a.baseName < b.baseName : a.fileDate < b.fileDate
            case .filename: ordered = a.baseName.localizedStandardCompare(b.baseName) == .orderedAscending
            case .rating: ordered = a.rating == b.rating ? a.baseName < b.baseName : a.rating < b.rating
            case .fileType:
                let oa = Self.typeOrder(a.kind), ob = Self.typeOrder(b.kind)
                ordered = oa == ob ? a.baseName < b.baseName : oa < ob
            case .camera:
                switch (a.camera, b.camera) {
                case (nil, _?): return false   // unknown camera sorts last, both directions
                case (_?, nil): return true
                case (nil, nil):
                    ordered = a.baseName < b.baseName
                case let (ca?, cb?):
                    ordered = ca == cb
                        ? a.baseName < b.baseName
                        : ca.localizedStandardCompare(cb) == .orderedAscending
                }
            case .postingOrder:
                switch (a.postOrder, b.postOrder) {
                case (nil, _?): return false   // unnumbered sorts last, both directions
                case (_?, nil): return true
                case (nil, nil):
                    ordered = a.baseName < b.baseName
                case let (na?, nb?):
                    ordered = na < nb
                }
            }
            return sortAscending ? ordered : !ordered
        }
        return result
    }

    /// Fixed ordering for the "File type" sort: RAW+JPEG < RAW < JPEG < video.
    private static func typeOrder(_ kind: FileKind) -> Int {
        switch kind {
        case .rawPlusJpeg: return 0
        case .rawOnly: return 1
        case .jpegOnly: return 2
        case .video: return 3
        }
    }

    var hasActiveFilter: Bool {
        ratingFilter != .off || flagFilter != .any || !labelFilter.isEmpty
            || typeFilter != .any || activeProject != nil
    }

    func clearFilters() {
        ratingFilter = .off
        flagFilter = .any
        labelFilter = []
        typeFilter = .any
        activeProject = nil
        galleryMediaFilter = .all
        galleryRawFilter = .all
    }

    /// Drop selected ids that the current filters hide, so BatchBar counts
    /// and batch actions always refer to visible shots only.
    private func pruneSelectionToFiltered() {
        guard !selection.isEmpty else { return }
        selection.formIntersection(filteredItems.map(\.id))
    }

    // MARK: Projects (app-internal collections)

    func projects() -> [ProjectRecord] {
        let descriptor = FetchDescriptor<ProjectRecord>(sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// True when another project already uses this name. Compared trimmed and
    /// case-insensitively, so "Summer" and " summer " count as the same.
    func isProjectNameTaken(_ name: String, excluding project: ProjectRecord? = nil) -> Bool {
        let key = Self.nameKey(name)
        return projects().contains { $0 !== project && Self.nameKey($0.name) == key }
    }

    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive], locale: nil)
    }

    @discardableResult
    func createProject(named name: String) -> ProjectRecord {
        let project = ProjectRecord(name: name)
        context.insert(project)
        try? context.save()
        return project
    }

    func add(ids: Set<String>, to project: ProjectRecord) {
        let merged = Set(project.itemIDs).union(ids)
        project.itemIDs = Array(merged)
        try? context.save()
    }

    func remove(ids: Set<String>, from project: ProjectRecord) {
        project.itemIDs.removeAll { ids.contains($0) }
        for id in ids { project.postOrder[id] = nil }
        try? context.save()
    }

    /// Take photos out of the open project (the photos themselves are never
    /// touched — they stay in Photos / on the card). Their posting numbers
    /// go too and the rest of the order closes up; they leave the grid now.
    func removeFromOpenProject(ids: Set<String>) {
        guard let project = openedProject, !ids.isEmpty else { return }
        let numbered = ids.compactMap { id in project.postOrder[id].map { (id, $0) } }
            .sorted { $0.1 > $1.1 }   // highest first so closing gaps doesn't shift the next
        for (id, _) in numbered { removePostOrderClosingGap(id: id) }
        remove(ids: ids, from: project)
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        rebuildIndex()
        itemsRevision += 1
        scanGeneration += 1
    }

    // MARK: Resolving duplicates

    /// Applies the user's choices from the duplicates sheet to the open
    /// project: marks and the posting number of each removed photo move onto
    /// the kept one if it has none (the kept photo's own values win), then
    /// the removed photos leave the project. The photos and files themselves
    /// are never touched. Returns how many photos left the project.
    @discardableResult
    func resolveDuplicates(_ resolutions: [DuplicateResolution]) -> Int {
        guard let project = openedProject else { return 0 }
        var valid: [DuplicateResolution] = []
        for r in resolutions {
            guard item(id: r.keep) != nil else { continue }
            let removed = r.remove.filter { $0 != r.keep && item(id: $0) != nil }
            if !removed.isEmpty { valid.append(DuplicateResolution(keep: r.keep, remove: removed)) }
        }
        guard !valid.isEmpty else { return 0 }

        for r in valid {
            guard let kept = item(id: r.keep) else { continue }
            let marks = DuplicateMerge.merged(kept: kept, removed: r.remove.compactMap { item(id: $0) })
            mutate(id: r.keep) {
                $0.rating = marks.rating
                $0.flag = marks.flag
                $0.label = marks.label
            }
        }
        commitPostOrder(DuplicateMerge.numbers(after: valid, order: project.postOrder), to: project)

        let gone = Set(valid.flatMap(\.remove))
        remove(ids: gone, from: project)
        items.removeAll { gone.contains($0.id) }
        selection.subtract(gone)
        rebuildIndex()
        applyPostOrder(from: project)
        scanGeneration += 1
        return gone.count
    }

    /// Closes the info note and anything it offers.
    func dismissInfoNote() {
        infoNote = nil
        duplicateReviewIDs = nil
    }

    // MARK: Posting order (numbers within the open project)

    /// Keep `selectionOrder` in step with `selection`: ids that left the Set
    /// drop out, ids that joined are appended in the order they arrived. If
    /// several arrive at once (Select All, a range) they're appended in grid
    /// order so the result is deterministic rather than Set-iteration order.
    private func trackSelectionOrder(from old: Set<String>) {
        guard selection != old else { return }
        selectionOrder.removeAll { !selection.contains($0) }
        let added = selection.subtracting(old)
        guard !added.isEmpty else { return }
        if added.count == 1 {
            selectionOrder.append(added.first!)
        } else {
            let gridPosition = Dictionary(uniqueKeysWithValues: filteredItems.enumerated().map { ($1.id, $0) })
            selectionOrder += added.sorted { (gridPosition[$0] ?? .max) < (gridPosition[$1] ?? .max) }
        }
    }

    /// The selected photos in tap order.
    var orderedSelection: [String] {
        selectionOrder.filter { selection.contains($0) }
    }

    /// Smallest number that isn't used yet beyond the highest one — the
    /// natural "next" number to continue a posting sequence from.
    var nextFreePostOrder: Int {
        (openedProject?.postOrder.values.max() ?? 0) + 1
    }

    /// Number `ids` (in the given order) start, start+1, … in the open
    /// project's posting order. Photos already holding a number in that range
    /// move LATER to make room, and so does everything directly after them:
    /// walking up from `start`, each existing photo ends up at
    /// max(its own number, one past the previous one). A gap in the numbering
    /// stops the shifting, so only photos that actually collide move.
    /// Re-numbering a photo that already has a number simply moves it.
    func placePostOrder(ids: [String], startingAt start: Int) {
        guard let project = openedProject, !ids.isEmpty else { return }
        let start = max(1, start)
        var order = project.postOrder
        for id in ids { order[id] = nil }

        var cursor = start + ids.count - 1
        let displaced = order.filter { $0.value >= start }.sorted { $0.value < $1.value }
        for (id, old) in displaced {
            let new = max(old, cursor + 1)
            order[id] = new
            cursor = new
        }
        for (offset, id) in ids.enumerated() { order[id] = start + offset }
        commitPostOrder(order, to: project)
    }

    /// Remove the number from these photos (the rest keep theirs).
    func clearPostOrder(ids: Set<String>) {
        guard let project = openedProject else { return }
        var order = project.postOrder
        for id in ids { order[id] = nil }
        commitPostOrder(order, to: project)
    }

    /// Renumber 1…N keeping the current order, closing any gaps.
    func closePostOrderGaps() {
        guard let project = openedProject else { return }
        var order: [String: Int] = [:]
        for (index, entry) in project.postOrder.sorted(by: { $0.value < $1.value }).enumerated() {
            order[entry.key] = index + 1
        }
        commitPostOrder(order, to: project)
    }

    /// Numbered photos of the open project, in posting order.
    var numberedItems: [CardItem] {
        items.filter { $0.postOrder != nil }.sorted { $0.postOrder! < $1.postOrder! }
    }

    /// Tap-to-number: give the photo the next number after the highest in
    /// use. No-op if it already has one.
    func appendPostOrder(id: String) {
        guard let project = openedProject, project.postOrder[id] == nil else { return }
        commitPostOrder(MacPostOrderEdit.toggled(id, in: project.postOrder), to: project)
    }

    /// The number a click on an unnumbered photo would give right now.
    var nextClickNumber: Int { MacPostOrderEdit.nextNumber(in: openedProject?.postOrder ?? [:]) }

    /// The open project's numbers (empty without a project).
    var currentPostOrder: [String: Int] { openedProject?.postOrder ?? [:] }

    /// Replace the open project's numbers (click numbering, undo).
    func setPostOrder(_ order: [String: Int]) {
        guard let project = openedProject, project.postOrder != order else { return }
        commitPostOrder(order, to: project)
    }

    /// A typed number: insert the photo at that place, the rest shifts
    /// later, the order stays 1…N.
    func insertPostOrder(id: String, at number: Int) {
        guard let project = openedProject else { return }
        commitPostOrder(MacPostOrderEdit.placing(id, at: number, in: project.postOrder), to: project)
    }

    /// Give every photo of `ids` that has no number yet the next numbers, in
    /// the given order (click order). Numbered photos keep theirs. Returns
    /// the ids that were numbered.
    @discardableResult
    func appendPostOrder(ids: [String]) -> [String] {
        guard let project = openedProject else { return [] }
        let fresh = ids.filter { project.postOrder[$0] == nil }
        guard let order = MacPostOrderEdit.appending(ids, to: project.postOrder) else { return [] }
        commitPostOrder(order, to: project)
        return fresh
    }

    /// N on the keyboard: numbered → out with the gap closed, unnumbered →
    /// the next number. Returns true when the photo is now numbered.
    @discardableResult
    func togglePostOrder(id: String) -> Bool {
        guard let project = openedProject else { return false }
        let wasNumbered = project.postOrder[id] != nil
        commitPostOrder(MacPostOrderEdit.toggled(id, in: project.postOrder), to: project)
        return !wasNumbered
    }

    /// ⌥← / ⌥→: one place earlier (`delta` < 0) or later (> 0) in the
    /// posting order. False when the photo has no number or is at the end.
    @discardableResult
    func movePostOrder(id: String, by delta: Int) -> Bool {
        guard let project = openedProject,
              let order = MacPostOrderEdit.moving(id, by: delta, in: project.postOrder) else { return false }
        commitPostOrder(order, to: project)
        return true
    }

    /// Take a photo out of the order and close the gap it leaves: everything
    /// after it moves up one, so the sequence stays 1…N.
    func removePostOrderClosingGap(id: String) {
        guard let project = openedProject, let removed = project.postOrder[id] else { return }
        var order = project.postOrder
        order[id] = nil
        for (other, number) in order where number > removed { order[other] = number - 1 }
        commitPostOrder(order, to: project)
    }

    /// Make `ids` the posting order 1…N (drag-to-reorder). Numbered photos
    /// not in the list (e.g. from a card that isn't mounted, so not loaded)
    /// keep their relative order and follow after.
    func setPostOrderSequence(_ ids: [String]) {
        guard let project = openedProject else { return }
        let listed = Set(ids)
        let rest = project.postOrder
            .filter { !listed.contains($0.key) }
            .sorted { $0.value < $1.value }
            .map(\.key)
        var order: [String: Int] = [:]
        for (index, id) in (ids + rest).enumerated() { order[id] = index + 1 }
        commitPostOrder(order, to: project)
    }

    /// Remove every number in the open project.
    func clearAllPostOrder() {
        guard let project = openedProject else { return }
        commitPostOrder([:], to: project)
    }

    private func commitPostOrder(_ order: [String: Int], to project: ProjectRecord) {
        project.postOrder = order
        try? context.save()
        applyPostOrder(from: project)
    }

    /// Copy a project's numbers onto the loaded items (one cache
    /// invalidation for the whole batch).
    private func applyPostOrder(from project: ProjectRecord) {
        var changed = false
        for index in items.indices {
            let number = project.postOrder[items[index].id]
            if items[index].postOrder != number {
                items[index].postOrder = number
                changed = true
            }
        }
        if changed { itemsRevision += 1 }
    }

    /// Renames a project in place (membership, flags and numbers untouched).
    /// Blank names and names another project already uses are refused
    /// (returns false), so a project can never end up nameless or ambiguous.
    @discardableResult
    func renameProject(_ project: ProjectRecord, to newName: String) -> Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isProjectNameTaken(name, excluding: project) else { return false }
        guard name != project.name else { return true }
        project.name = name
        try? context.save()
        if openedProject === project { cardName = name }
        return true
    }

    func deleteProject(_ project: ProjectRecord) {
        if activeProject === project { activeProject = nil }
        if targetProject === project { targetProject = nil }
        if openedProject === project { closeCard() }
        context.delete(project)
        try? context.save()
    }

    func memberCount(of project: ProjectRecord) -> Int { project.itemIDs.count }

    func pickCount(of project: ProjectRecord) -> Int {
        project.itemIDs.reduce(0) { count, id in
            count + (fetchRecordFlag(for: id) == .pick ? 1 : 0)
        }
    }

    /// Reads one item's persisted flag directly (for project-card counts,
    /// without needing that item's source open).
    private func fetchRecordFlag(for itemID: String) -> Flag? {
        let parts = itemID.components(separatedBy: "|")
        guard parts.count > 1 else { return nil }
        let key = parts[0], baseLower = parts[1]
        let predicate = #Predicate<AssetRecord> { $0.cardKey == key && $0.baseNameLower == baseLower }
        var descriptor = FetchDescriptor<AssetRecord>(predicate: predicate)
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.flag
    }

    /// The project whose culling grid was open when the current "add photos"
    /// flow began, if any. Lets cancelling out of picking (see
    /// `cancelPicking()`) return to that grid instead of always dropping all
    /// the way out to the projects list — set only when `beginAddingPhotos`
    /// is called from inside an already-open project (via its own "Add
    /// Photos…" menu item), nil when it's called from the projects list
    /// itself (nothing to return to there).
    private(set) var returnToProject: ProjectRecord?

    /// Start an "add photos" flow: whichever source is opened next (a Photos
    /// album or a folder/card) will be for SELECTING photos to add to this
    /// project — the bottom bar reads `targetProject` to skip straight to it.
    func beginAddingPhotos(to project: ProjectRecord) {
        targetProject = project
        returnToProject = openedProject
    }

    /// Add the current multi-selection to a project (the bridge from gallery/
    /// folder selection → project, where the user then rates). Exact
    /// duplicates of photos already in the project are left out; photos that
    /// look like the same shot in another file are added and offered for
    /// review. The note shows once the project opens.
    @discardableResult
    func addSelectionToProject(_ project: ProjectRecord) async -> AddFilesResult {
        guard !isAddingSelection else { return AddFilesResult() }
        isAddingSelection = true
        defer { isAddingSelection = false }

        let chosen = selection
        let picked = items.filter { chosen.contains($0.id) }
        let existing = Set(project.itemIDs)
        var result = AddFilesResult()
        let fresh = picked.filter { !existing.contains($0.id) }
        result.duplicates = picked.count - fresh.count
        // Selected ids with no loaded item are added as they are.
        let unloaded = chosen.subtracting(picked.map(\.id)).subtracting(existing)

        let screen = await screenNewPhotos(fresh, for: project)
        result.duplicates += screen.dropped.count
        result.possibleDuplicates = screen.review.count
        let toAdd = Set(fresh.map(\.id)).subtracting(screen.dropped).union(unloaded)
        result.added = toAdd.count
        add(ids: toAdd, to: project)
        if result.duplicates > 0 || result.possibleDuplicates > 0 {
            pendingAddNote = result.note
            pendingReviewIDs = screen.review.isEmpty ? nil : screen.review
        }
        if targetProject === project { targetProject = nil }
        returnToProject = nil
        return result
    }

    /// What `screenNewPhotos` found among photos about to be added.
    struct AddScreening {
        /// New photos that are exact copies of one already there (or of an
        /// earlier new one): not added.
        var dropped: Set<String> = []
        /// New photos that look like the same shot as another (different
        /// file or format): added, offered for review.
        var review: Set<String> = []
    }

    /// Compares `newItems` with the project's members and with each other.
    /// Scans in the background; the project's own members come from the open
    /// grid when it is open, else they are loaded from their sources.
    func screenNewPhotos(_ newItems: [CardItem], for project: ProjectRecord) async -> AddScreening {
        guard !newItems.isEmpty else { return AddScreening() }
        let newIDs = Set(newItems.map(\.id))
        let members: [CardItem]
        if openedProject === project {
            members = items
        } else {
            members = await resolveMembers(project.itemIDs).resolved
        }
        let all = members.filter { !newIDs.contains($0.id) } + newItems
        let result = await DuplicateScanner.scan(items: all, providers: duplicateProviders)

        var screening = AddScreening()
        let order = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for group in result.groups {
            for part in group.exactParts {
                let sorted = part.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }
                let hasOld = sorted.contains { !newIDs.contains($0) }
                var keptNew = false
                for id in sorted where newIDs.contains(id) {
                    if hasOld || keptNew { screening.dropped.insert(id) } else { keptNew = true }
                }
            }
            if group.kind == .sameContent {
                for id in group.ids where newIDs.contains(id) && !screening.dropped.contains(id) {
                    screening.review.insert(id)
                }
            }
        }
        return screening
    }

    /// Cancel out of picking photos before anything's been selected: back to
    /// the project's own culling grid if that's where this flow started
    /// (tapped "Add Photos…" from inside an open project), otherwise out to
    /// the projects list — never "a screen to pick a different album", which
    /// is what dropping straight to closeCard() always did before.
    func cancelPicking() {
        if let project = returnToProject {
            returnToProject = nil
            openProject(project)
        } else {
            closeCard()
        }
    }

    /// Reset to the no-card state (shows the projects home screen).
    func closeCard() {
        clearItems()
        cardName = nil
        cardRootURL = nil
        sourceKind = nil
        browseMode = .cull
        albumLocalID = nil
        openedProject = nil
        targetProject = nil
        returnToProject = nil
        projectFolder = .all
        selection.removeAll()
        selectionMode = false
        cardKey = ""
        loadError = nil
        infoNote = nil
        cardUnavailable = false
        isLoading = false
        // A filter/project set for the old source must not leak into the next
        // one (FilterSortBar is hidden in .select, so it can't be cleared there).
        clearFilters()
    }

    /// Items matching the export "keepers" rule: never rejects; picks (if
    /// enabled) or anything at/above the star threshold. minStars == 0 means
    /// "everything that isn't rejected".
    func keepers(minStars: Int, includePicks: Bool) -> [CardItem] {
        items.filter { item in
            if item.flag == .reject { return false }
            if includePicks && item.flag == .pick { return true }
            return item.rating >= minStars
        }
    }

    // MARK: Opening a card

    /// Called with the URL from the folder picker. Persists a security-scoped
    /// bookmark and scans the folder.
    func openCard(pickedURL: URL) {
        let accessing = pickedURL.startAccessingSecurityScopedResource()
        do {
            let bookmark = try pickedURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let session = findOrCreateSession(for: pickedURL, bookmark: bookmark)
            session.lastOpened = Date()
            session.bookmarkData = bookmark
            try? context.save()
            startSession(url: pickedURL, key: session.cardKey, name: session.displayName)
        } catch {
            if accessing { pickedURL.stopAccessingSecurityScopedResource() }
            loadError = "Couldn't bookmark that folder: \(error.localizedDescription)"
        }
    }

    /// Open a Photos-library album for SELECTION (not culling). Tapping picks
    /// photos; the user then adds the selection to a project and rates there.
    func openPhotoAlbum(albumID: String, title: String, items newItems: [CardItem]) {
        cardKey = "photoslib"
        sourceKind = .photoAlbum
        browseMode = .select
        albumLocalID = albumID
        cardRootURL = nil
        cardName = title
        cardUnavailable = false
        loadError = nil
        infoNote = nil
        openedProject = nil   // browsing to select, not inside a project
        projectFolder = .all
        undoStack.removeAll()
        selection.removeAll()
        selectionMode = false
        // Filters belong to culling; a leaked filter/project from a previous
        // card would silently hide gallery items (no FilterSortBar in .select).
        clearFilters()

        items = mergeRecords(into: newItems, cardKey: cardKey)
        rebuildIndex()
        scanGeneration += 1
        // No eager RAW scan here: for a huge album (e.g. "Recents", often
        // thousands of assets) that whole-album PHAssetResource sweep is
        // itself the real cost, not just a caching issue — see
        // checkRawFlagIfNeeded, which paces the same check to visible cells.

        // Save/refresh the session so "Reopen last card" works, matched by album.
        let all = (try? context.fetch(FetchDescriptor<CardSession>())) ?? []
        let session: CardSession
        if let existing = all.first(where: { $0.albumLocalID == albumID }) {
            session = existing
        } else {
            session = CardSession(cardKey: cardKey, bookmarkData: Data(), displayName: title)
            session.albumLocalID = albumID
            context.insert(session)
        }
        session.displayName = title
        session.lastOpened = Date()
        try? context.save()
    }

    /// Open a project as its own view: loads every member LIVE from wherever
    /// it actually lives — Photos-library assets in place, and folder/card
    /// members by re-resolving that source's bookmark and re-scanning it.
    /// Nothing is ever copied. A member whose source can't be reached right
    /// now (a card unplugged, a photo deleted) is skipped and counted for a
    /// non-blocking info banner rather than failing the whole open.
    func openProject(_ project: ProjectRecord) {
        let allIDs = project.itemIDs
        infoNote = nil
        duplicateReviewIDs = nil
        guard !allIDs.isEmpty else {
            openEmptyProject(project)
            return
        }
        project.lastOpenedAt = Date()
        try? context.save()

        let token = UUID()
        openRequestToken = token
        isLoading = true

        Task {
            let (resolved, unresolvedCount) = await resolveMembers(allIDs)

            guard openRequestToken == token else { return }   // a newer open superseded this one
            isLoading = false

            guard !resolved.isEmpty else {
                pendingAddNote = nil
                pendingReviewIDs = nil
                loadError = unresolvedCount > 0
                    ? "None of this project's photos could be reached right now. Their source (Photos library or a card) may be unavailable."
                    : "This project is empty. Add photos from your Photos library or a card/folder."
                return
            }

            cardKey = "project:\(project.persistentModelID.hashValue)"
            sourceKind = .project
            browseMode = .cull   // a project is where you rate
            openedProject = project
            projectFolder = .all
            albumLocalID = nil
            cardRootURL = nil
            cardName = project.name
            cardUnavailable = false
            loadError = nil
            // A successful open must not raise the "Couldn't open" alert; an
            // unresolved-member count is informational, so it goes through
            // infoNote instead.
            let unreachable = unresolvedCount > 0
                ? "\(unresolvedCount) photo\(unresolvedCount == 1 ? "" : "s") in this project couldn't be reached right now."
                : nil
            let note = [pendingAddNote, unreachable].compactMap { $0 }.joined(separator: " ")
            infoNote = note.isEmpty ? nil : note
            duplicateReviewIDs = note.isEmpty ? nil : pendingReviewIDs
            pendingAddNote = nil
            pendingReviewIDs = nil
            undoStack.removeAll()
            selection.removeAll()
            selectionMode = false
            targetProject = nil
            // Reset any leaked filter before scoping to the project (which the
            // view IS — so no activeProject and no stray star/flag filter).
            clearFilters()   // also sets activeProject = nil
            items = mergeRecordsMixedOrigin(into: resolved)
            rebuildIndex()
            applyPostOrder(from: project)
            scanGeneration += 1
            backfillRawFlags()
        }
    }

    /// Loads the photos behind member ids ("<originCardKey>|<baseNameLower>")
    /// from their sources: Photos assets by identifier, files by re-scanning
    /// their folder (individually added files flat, only the wanted names).
    /// Returns what resolved and how many ids could not be reached.
    private func resolveMembers(_ ids: [String]) async -> (resolved: [CardItem], unresolved: Int) {
        // Group members by their originating source: each item's id is
        // "<originCardKey>|<baseNameLower>", the same key ratings for it
        // are stored under, whatever the Library's OWN current cardKey
        // happens to be while this loads.
        var byOrigin: [String: [String]] = [:]
        for id in ids {
            let key = id.components(separatedBy: "|").first ?? ""
            byOrigin[key, default: []].append(id)
        }

        var resolved: [CardItem] = []
        var unresolvedCount = 0

        if let photoIDs = byOrigin.removeValue(forKey: "photoslib") {
            if await PhotoLibrarySource.shared.requestAccess() {
                let assetIDs = photoIDs.map { String($0.dropFirst("photoslib|".count)) }
                let loaded = await PhotoLibrarySource.shared.loadAssets(lowercasedLocalIDs: assetIDs)
                resolved += loaded
                unresolvedCount += photoIDs.count - loaded.count
            } else {
                unresolvedCount += photoIDs.count
            }
        }

        if !byOrigin.isEmpty {
            let sessions = (try? context.fetch(FetchDescriptor<CardSession>())) ?? []
            let sessionByKey = Dictionary(sessions.map { ($0.cardKey, $0) }, uniquingKeysWith: { a, _ in a })
            for (originKey, ids) in byOrigin {
                let wantedBaseNames = Set(ids.compactMap { id -> String? in
                    let parts = id.components(separatedBy: "|")
                    return parts.count > 1 ? parts[1] : nil
                })
                guard let session = sessionByKey[originKey] else {
                    unresolvedCount += ids.count
                    continue
                }
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: session.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
                      url.startAccessingSecurityScopedResource() else {
                    unresolvedCount += ids.count
                    continue
                }
                // Parent folders of individually added files are read
                // flat and only for the wanted names.
                let flat = originKey.hasPrefix(Self.fileSessionPrefix)
                let scanned = await Task.detached(priority: .userInitiated) {
                    Self.scanFolder(root: url, cardKey: originKey, recursive: !flat,
                                    only: flat ? wantedBaseNames : nil)
                }.value
                let matched = scanned.filter { wantedBaseNames.contains($0.baseName.lowercased()) }
                resolved += matched
                unresolvedCount += ids.count - matched.count
            }
        }
        return (resolved, unresolvedCount)
    }

    /// An empty project is a normal state, not a failure: open it with no
    /// items (the view shows its "No Photos Yet" empty state with Add Photos
    /// buttons) and never raise `loadError`. Also supersedes any in-flight
    /// open so a slower earlier load can't overwrite this one.
    private func openEmptyProject(_ project: ProjectRecord) {
        openRequestToken = UUID()
        isLoading = false
        project.lastOpenedAt = Date()
        try? context.save()

        cardKey = "project:\(project.persistentModelID.hashValue)"
        sourceKind = .project
        browseMode = .cull
        openedProject = project
        projectFolder = .all
        albumLocalID = nil
        cardRootURL = nil
        cardName = project.name
        cardUnavailable = false
        loadError = nil
        infoNote = nil
        duplicateReviewIDs = nil
        undoStack.removeAll()
        selection.removeAll()
        selectionMode = false
        clearFilters()
        clearItems()
        scanGeneration += 1
    }

    /// Reopen the most recently used card from its persisted bookmark
    /// (folder cards) or by reloading its album (Photos-library cards).
    func reopenLastCard() {
        guard let session = lastSession() else { return }
        if let albumID = session.albumLocalID {
            isLoading = true
            Task {
                // Without authorization the PhotoKit fetches silently come
                // back empty — ask first so the user gets a real prompt or
                // a real "access is off" message instead of a bogus one.
                guard await PhotoLibrarySource.shared.requestAccess() else {
                    isLoading = false
                    loadError = "Photos access is off. Allow access in Settings, then reopen the album."
                    return
                }
                let result = await PhotoLibrarySource.shared.loadItems(albumID: albumID)
                isLoading = false
                guard !result.items.isEmpty else {
                    loadError = "The last album couldn't be loaded. Pick it again from your Photos library."
                    return
                }
                openPhotoAlbum(albumID: albumID, title: result.title, items: result.items)
            }
            return
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: session.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            loadError = "The last card couldn't be found. Plug it in and pick its folder again."
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            loadError = "Access to the last card expired. Pick its folder again."
            return
        }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            session.bookmarkData = fresh
        }
        session.lastOpened = Date()
        try? context.save()
        startSession(url: url, key: session.cardKey, name: session.displayName)
    }

    func lastSession() -> CardSession? {
        // Flat sessions of individually added files are no "card" to reopen.
        let descriptor = FetchDescriptor<CardSession>(sortBy: [SortDescriptor(\.lastOpened, order: .reverse)])
        return (try? context.fetch(descriptor))?.first { !$0.cardKey.hasPrefix(Self.fileSessionPrefix) }
    }

    private func findOrCreateSession(for url: URL, bookmark: Data) -> CardSession {
        let all = (try? context.fetch(FetchDescriptor<CardSession>())) ?? []
        // Match an existing session by resolving its bookmark to the same path,
        // so the same physical card keeps the same cardKey (and its ratings).
        for session in all where !session.cardKey.hasPrefix(Self.fileSessionPrefix) {
            var stale = false
            if let resolved = try? URL(resolvingBookmarkData: session.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
               resolved.standardizedFileURL.path == url.standardizedFileURL.path {
                return session
            }
        }
        let session = CardSession(cardKey: UUID().uuidString, bookmarkData: bookmark, displayName: url.lastPathComponent)
        context.insert(session)
        return session
    }

    private func startSession(url: URL, key: String, name: String) {
        cardRootURL = url
        cardKey = key
        cardName = name
        sourceKind = .folder
        // Folders/cards are opened to pick photos to gather into a project —
        // the same select-then-add flow as a Photos-library album.
        browseMode = .select
        albumLocalID = nil
        cardUnavailable = false
        loadError = nil
        infoNote = nil
        openedProject = nil
        projectFolder = .all
        undoStack.removeAll()
        selection.removeAll()
        selectionMode = false
        // A filter/project from the previous source must not carry into this
        // one and silently hide shots.
        clearFilters()
        // Clear the previous card's items immediately: nothing from the old
        // card may stay tappable under the new cardKey while the scan runs
        // (that window used to let ratings land on the wrong card's records).
        clearItems()
        isLoading = true
        Task { await scan() }
    }

    /// Re-check that the card is still reachable (call on foreground).
    /// Photos-library albums and projects don't go "unavailable" the way an
    /// unplugged folder card does — a project's unreachable members are
    /// already surfaced individually via `infoNote` when it opens.
    func checkCardStillPresent() {
        if sourceKind == .photoAlbum || sourceKind == .project {
            cardUnavailable = false
            return
        }
        guard let root = cardRootURL else { return }
        cardUnavailable = !FileManager.default.fileExists(atPath: root.path)
    }

    func rescan() {
        if sourceKind == .project {
            guard let project = openedProject, !isLoading else { return }
            openProject(project)
            return
        }
        if sourceKind == .photoAlbum {
            // Album cards have no folder to re-enumerate: reload the album
            // from PhotoKit instead of silently doing nothing.
            guard let albumID = albumLocalID, !isLoading else { return }
            isLoading = true
            Task {
                let result = await PhotoLibrarySource.shared.loadItems(albumID: albumID)
                isLoading = false
                guard sourceKind == .photoAlbum, albumLocalID == albumID else { return }
                guard !result.items.isEmpty else {
                    loadError = "The album couldn't be reloaded from your Photos library."
                    return
                }
                cardName = result.title
                items = mergeRecords(into: result.items, cardKey: cardKey)
                rebuildIndex()
                scanGeneration += 1
            }
            return
        }
        Task { await scan() }
    }

    // MARK: Adding single files (drop, picker, paste)

    /// Sessions created for individually added files carry this cardKey
    /// prefix: they bookmark the files' parent folder, but only the chosen
    /// base names are members and the folder is read flat, never recursively.
    nonisolated static let fileSessionPrefix = "files-"

    /// What `addFiles` did, for the note under the grid and for tests.
    struct AddFilesResult: Equatable {
        var added = 0
        var duplicates = 0
        var unsupported = 0
        var unreachable = 0
        /// Added, but look like the same shot as another photo.
        var possibleDuplicates = 0

        var note: String {
            var parts = [added == 0 ? "No photos added" : "Added \(added) photo\(added == 1 ? "" : "s")"]
            if duplicates > 0 { parts.append("\(duplicates) already in project") }
            if unsupported > 0 { parts.append("\(unsupported) skipped (unsupported)") }
            if unreachable > 0 { parts.append("\(unreachable) skipped (no access)") }
            if possibleDuplicates > 0 { parts.append("\(possibleDuplicates) possible duplicate\(possibleDuplicates == 1 ? "" : "s")") }
            return parts.joined(separator: " · ")
        }
    }

    /// Dropped / picked / pasted URLs sorted into folders and supported files
    /// (grouped by parent folder, as lowercased base names, so RAW+JPEG pairs
    /// of the same folder collapse into one photo).
    struct AddFilesPlan {
        var folders: [URL] = []
        var namesByParent: [String: (parent: URL, names: Set<String>)] = [:]
        var unsupported = 0
    }

    /// Pure and file-system only: safe to run off the main actor.
    nonisolated static func planAddFiles(_ urls: [URL]) -> AddFilesPlan {
        var plan = AddFilesPlan()
        var seen = Set<String>()
        for raw in urls where raw.isFileURL {
            let url = raw.standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true, values?.isPackage != true {
                plan.folders.append(url)
                continue
            }
            let ext = url.pathExtension.lowercased()
            if ext == "xmp" { continue }   // a sidecar travels with its photo
            guard FileTypes.raw.contains(ext) || FileTypes.image.contains(ext) || FileTypes.video.contains(ext),
                  !url.lastPathComponent.hasPrefix(".") else {
                plan.unsupported += 1
                continue
            }
            let parent = url.deletingLastPathComponent()
            var entry = plan.namesByParent[parent.path] ?? (parent, [])
            entry.names.insert(url.deletingPathExtension().lastPathComponent.lowercased())
            plan.namesByParent[parent.path] = entry
        }
        return plan
    }

    /// Add individual files and/or whole folders to `project`. Only the
    /// chosen files become members (ids "<parent session key>|<base name>"),
    /// each parent folder is bookmarked once, duplicates and unsupported
    /// files are skipped. Planning and folder scanning run off the main
    /// actor. If `project` is the open one it reloads to show the new photos;
    /// the result line then appears as its info note.
    @discardableResult
    func addFiles(_ urls: [URL], to project: ProjectRecord) async -> AddFilesResult {
        let plan = await Task.detached(priority: .userInitiated) { Self.planAddFiles(urls) }.value
        var result = AddFilesResult(unsupported: plan.unsupported)
        var newIDs: [String] = []

        // Individually chosen files: one flat session per parent folder.
        var fileSessions: [(key: String, names: Set<String>)] = []
        for entry in plan.namesByParent.values {
            guard let key = findOrCreateFileSession(for: entry.parent) else {
                result.unreachable += entry.names.count
                continue
            }
            fileSessions.append((key, entry.names))
        }
        for (key, names) in fileSessions { newIDs += names.map { "\(key)|\($0)" } }

        // Whole folders: same session as "open this folder", every photo in it.
        for folder in plan.folders {
            let accessing = folder.startAccessingSecurityScopedResource()
            guard let bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
                if accessing { folder.stopAccessingSecurityScopedResource() }
                result.unreachable += 1
                continue
            }
            let session = findOrCreateSession(for: folder, bookmark: bookmark)
            session.bookmarkData = bookmark
            let key = session.cardKey
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scanFolder(root: folder, cardKey: key)
            }.value
            newIDs += scanned.map(\.id)
        }

        let existing = Set(project.itemIDs)
        var fresh: [String] = []
        var seen = existing
        for id in newIDs {
            if seen.insert(id).inserted { fresh.append(id) } else { result.duplicates += 1 }
        }
        // Same photo through another door (a folder and a single file, a
        // file and its Photos asset): skip it. Same shot in another file:
        // add it and offer a review.
        var review: Set<String> = []
        if !fresh.isEmpty {
            let screen = await screenNewPhotos(await resolveMembers(fresh).resolved, for: project)
            result.duplicates += screen.dropped.count
            fresh.removeAll { screen.dropped.contains($0) }
            review = screen.review
            result.possibleDuplicates = review.count
        }
        result.added = fresh.count
        try? context.save()
        guard !fresh.isEmpty else {
            if openedProject === project { infoNote = result.note }
            return result
        }
        add(ids: Set(fresh), to: project)
        pendingAddNote = result.note
        pendingReviewIDs = review.isEmpty ? nil : review
        if openedProject === project { openProject(project) }
        return result
    }

    /// The flat session for files in `parent` (created with a bookmark of the
    /// folder on first use), or nil if the folder can't be bookmarked.
    private func findOrCreateFileSession(for parent: URL) -> String? {
        let all = (try? context.fetch(FetchDescriptor<CardSession>())) ?? []
        for session in all where session.cardKey.hasPrefix(Self.fileSessionPrefix) {
            var stale = false
            if let resolved = try? URL(resolvingBookmarkData: session.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
               resolved.standardizedFileURL.path == parent.standardizedFileURL.path {
                return session.cardKey
            }
        }
        guard let bookmark = try? parent.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        let session = CardSession(cardKey: Self.fileSessionPrefix + UUID().uuidString, bookmarkData: bookmark, displayName: parent.lastPathComponent)
        context.insert(session)
        return session.cardKey
    }

    // MARK: Scanning & pairing

    private func scan() async {
        guard sourceKind == .folder, let root = cardRootURL else { return }
        isLoading = true
        defer { isLoading = false }

        let key = cardKey
        let scanned = await Task.detached(priority: .userInitiated) {
            Self.scanFolder(root: root, cardKey: key)
        }.value

        guard cardKey == key else { return } // user opened a different card meanwhile

        if scanned.isEmpty {
            clearItems()
            cardUnavailable = !FileManager.default.fileExists(atPath: root.path)
            scanGeneration += 1
            return
        }

        items = mergeRecords(into: scanned, cardKey: key)
        rebuildIndex()
        scanGeneration += 1
        backfillCameras()
    }

    /// Merge persisted ratings into freshly loaded items (DB wins over
    /// sidecar; sidecar values seed new records). Shared by folder scans
    /// and Photos-album loads — everything here shares one origin cardKey.
    private func mergeRecords(into loaded: [CardItem], cardKey key: String) -> [CardItem] {
        var merged = loaded
        let records = fetchRecords(cardKey: key)
        for i in merged.indices {
            let baseLower = merged[i].baseName.lowercased()
            if let record = records[baseLower] {
                merged[i].rating = record.rating
                merged[i].flag = record.flag
                merged[i].label = record.label
            } else if merged[i].rating > 0 || merged[i].label != nil {
                // Came from an XMP sidecar on the card — seed a DB record.
                let record = AssetRecord(cardKey: key, baseNameLower: baseLower)
                record.rating = merged[i].rating
                record.label = merged[i].label
                context.insert(record)
            }
        }
        try? context.save()
        return merged
    }

    /// Stored stars/flags/labels applied to items loaded outside an open
    /// project (e.g. for the all-projects map). Read-only: unlike
    /// `mergeRecordsMixedOrigin` it never creates records.
    func withStoredMarks(_ items: [CardItem]) -> [CardItem] {
        var out = items
        let groups = Dictionary(grouping: out.indices) { idx in
            out[idx].id.components(separatedBy: "|").first ?? ""
        }
        for (originKey, indices) in groups {
            let records = fetchRecords(cardKey: originKey)
            for i in indices {
                guard let record = records[out[i].baseName.lowercased()] else { continue }
                out[i].rating = record.rating
                out[i].flag = record.flag
                out[i].label = record.label
            }
        }
        return out
    }

    /// Same as `mergeRecords`, but for a project's items, which can span
    /// several different origins at once. Each item's own id encodes its
    /// true origin cardKey — the same key `upsertRecord` writes ratings
    /// under — so records are looked up per-origin group rather than under
    /// one shared key (which would silently disconnect ratings).
    private func mergeRecordsMixedOrigin(into loaded: [CardItem]) -> [CardItem] {
        var merged = loaded
        let groups = Dictionary(grouping: merged.indices) { idx in
            merged[idx].id.components(separatedBy: "|").first ?? ""
        }
        for (originKey, indices) in groups {
            let records = fetchRecords(cardKey: originKey)
            for i in indices {
                let baseLower = merged[i].baseName.lowercased()
                if let record = records[baseLower] {
                    merged[i].rating = record.rating
                    merged[i].flag = record.flag
                    merged[i].label = record.label
                } else if merged[i].rating > 0 || merged[i].label != nil {
                    let record = AssetRecord(cardKey: originKey, baseNameLower: baseLower)
                    record.rating = merged[i].rating
                    record.label = merged[i].label
                    context.insert(record)
                }
            }
        }
        try? context.save()
        return merged
    }

    /// Fill in `camera` for file-based items by reading EXIF in the
    /// background (Photos assets carry their camera from PhotoKit). Aborts
    /// quietly if the user opens a different card meanwhile.
    func backfillCameras() {
        let key = cardKey
        let targets: [(id: String, url: URL)] = items.compactMap { item in
            guard item.assetLocalID == nil, item.camera == nil, let url = item.previewURL else { return nil }
            return (item.id, url)
        }
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            var index = 0
            while index < targets.count {
                // Batches of ~4 concurrent metadata reads.
                let chunk = Array(targets[index..<min(index + 4, targets.count)])
                index += chunk.count
                let found = await withTaskGroup(of: (String, String)?.self) { group -> [(String, String)] in
                    for target in chunk {
                        group.addTask {
                            guard let model = await ThumbnailStore.metadata(for: target.url).cameraModel else { return nil }
                            return (target.id, model)
                        }
                    }
                    var out: [(String, String)] = []
                    for await pair in group {
                        if let pair { out.append(pair) }
                    }
                    return out
                }
                let aborted = await MainActor.run { () -> Bool in
                    guard let self, self.cardKey == key else { return true }
                    self.applyCameras(found)
                    return false
                }
                if aborted { return }
            }
        }
    }

    private func applyCameras(_ pairs: [(String, String)]) {
        guard !pairs.isEmpty else { return }
        for (id, camera) in pairs {
            if let idx = indexByID[id] { items[idx].camera = camera }
        }
        itemsRevision += 1   // one cache invalidation per batch, not per item
    }

    /// Fill in `assetIsRaw` for Photos-library items by checking each
    /// asset's resources in the background (a per-asset PHAssetResource
    /// lookup — too slow to do inline for a whole album, so it happens
    /// progressively after the grid is already showing). Powers the RAW
    /// filter and the RAW badge in gallery `.select` mode. Aborts quietly if
    /// the user opens a different card/album meanwhile.
    func backfillRawFlags() {
        let key = cardKey
        // Newest first, so the top of a date-sorted album fills in first.
        let targets: [(id: String, assetID: String)] = items
            .filter { $0.assetLocalID != nil && $0.assetIsRaw == nil }
            .sorted { $0.fileDate > $1.fileDate }
            .map { ($0.id, $0.assetLocalID!) }
        guard !targets.isEmpty, rawBackfillKey != key else { return }
        rawBackfillKey = key
        rawScanProgress = (0, targets.count)
        Task.detached(priority: .userInitiated) { [weak self] in
            // Batches of 300: one PHAsset fetch per batch (see
            // PhotoLibrarySource.rawFlags), and one `items` mutation + cache
            // invalidation per batch rather than per asset.
            var index = 0
            while index < targets.count {
                let chunk = targets[index..<min(index + 300, targets.count)]
                index += chunk.count
                let flags = PhotoLibrarySource.shared.rawFlags(for: chunk.map(\.assetID))
                let pairs = chunk.map { ($0.id, flags[$0.assetID] ?? false) }
                let done = index
                let aborted = await MainActor.run { () -> Bool in
                    guard let self, self.cardKey == key else { return true }
                    self.applyRawFlags(pairs)
                    self.rawScanProgress = done < targets.count ? (done, targets.count) : nil
                    return false
                }
                if aborted { break }
            }
            await MainActor.run {
                guard let self, self.rawBackfillKey == key else { return }
                self.rawBackfillKey = nil
                if self.cardKey != key { self.rawScanProgress = nil }
            }
        }
    }

    /// Card/album key of the RAW backfill currently running, so re-picking
    /// the RAW filter mid-scan doesn't start a second one.
    @ObservationIgnored private var rawBackfillKey: String?

    private func applyRawFlags(_ pairs: [(String, Bool)]) {
        guard !pairs.isEmpty else { return }
        for (id, isRaw) in pairs {
            guard let idx = indexByID[id] else { continue }
            items[idx].assetIsRaw = isRaw
            if isRaw { items[idx].assetFormat = "RAW" }
        }
        itemsRevision += 1   // one cache invalidation per batch, not per item
    }

    /// In-flight guard for `checkRawFlagIfNeeded`, so a cell that appears
    /// more than once (LazyVGrid recycling during a fast scroll) doesn't
    /// fire a duplicate PHAssetResource lookup for the same asset.
    @ObservationIgnored private var rawCheckInFlight: Set<String> = []

    /// Progressive, on-demand RAW check for a single item — fired as its
    /// thumbnail scrolls into view (see ThumbCell), instead of scanning a
    /// whole album up front. A big album like "Recents" can hold thousands
    /// of assets; checking every one of them the moment the album opens is
    /// real, unavoidable per-asset work that stalls scrolling no matter how
    /// cheaply it's cached. Pacing the same check to only the handful of
    /// cells actually on screen keeps it invisible, the same way thumbnail
    /// decoding already is.
    func checkRawFlagIfNeeded(itemID: String) {
        guard let idx = indexByID[itemID],
              items[idx].assetIsRaw == nil,
              let assetID = items[idx].assetLocalID,
              !rawCheckInFlight.contains(itemID) else { return }
        rawCheckInFlight.insert(itemID)
        let key = cardKey
        Task.detached(priority: .utility) { [weak self] in
            let isRaw = await PhotoLibrarySource.shared.assetHasRaw(assetID)
            await MainActor.run {
                guard let self else { return }
                self.rawCheckInFlight.remove(itemID)
                guard self.cardKey == key else { return }
                self.applyRawFlags([(itemID, isRaw)])
            }
        }
    }

    /// Runs off the main actor. Enumerates recursively, groups by
    /// case-insensitive base name, pairs RAW+JPEG, and reads XMP sidecars.
    /// Internal (not private) so unit tests can exercise pairing directly.
    /// `recursive: false` reads only the folder's own files (used for the
    /// parent folders of individually added files, which may be huge).
    /// `only` limits the result to those lowercased base names and skips
    /// reading anything else.
    nonisolated static func scanFolder(root: URL, cardKey: String, recursive: Bool = true, only: Set<String>? = nil) -> [CardItem] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: options) else {
            return []
        }

        struct Group {
            var baseName: String = ""
            var rawURL: URL?
            var jpegURL: URL?
            var videoURL: URL?
            var rawSize: Int64 = 0
            var jpegSize: Int64 = 0
            var jpegPriority: Int = .max   // lower = preferred sibling format
            var date: Date = .distantFuture
        }
        var groups: [String: Group] = [:]
        var sidecars: [String: URL] = [:]

        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            let base = url.deletingPathExtension().lastPathComponent
            let baseLower = base.lowercased()
            if let only {
                var owner = baseLower
                if ext == "xmp" {
                    let inner = (base as NSString).pathExtension.lowercased()
                    if FileTypes.raw.contains(inner) || FileTypes.image.contains(inner) {
                        owner = (base as NSString).deletingPathExtension.lowercased()
                    }
                }
                if !only.contains(owner) { continue }
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            if ext == "xmp" {
                // Both DSC01234.xmp and DSC01234.ARW.xmp map to their base name.
                let inner = (base as NSString).pathExtension.lowercased()
                let sidecarBase = FileTypes.raw.contains(inner) || FileTypes.image.contains(inner)
                    ? (base as NSString).deletingPathExtension.lowercased()
                    : baseLower
                sidecars[sidecarBase] = url
                continue
            }

            let isRaw = FileTypes.raw.contains(ext)
            let isImage = FileTypes.image.contains(ext)
            let isVideo = FileTypes.video.contains(ext)
            guard isRaw || isImage || isVideo else { continue }

            var group = groups[baseLower] ?? Group()
            if group.baseName.isEmpty { group.baseName = base }
            let size = Int64(values.fileSize ?? 0)
            if isRaw {
                group.rawURL = url
                group.rawSize = size
            } else if isImage {
                // Several stills can share a base name (JPG + HEIC + PNG);
                // the classic JPEG wins as the pair sibling.
                let priority = FileTypes.imagePriority.firstIndex(of: ext) ?? 98
                if priority < group.jpegPriority {
                    group.jpegURL = url
                    group.jpegSize = size
                    group.jpegPriority = priority
                }
            } else {
                group.videoURL = url
                if group.rawSize == 0 && group.jpegSize == 0 { group.rawSize = size }
            }
            if let date = values.creationDate ?? values.contentModificationDate, date < group.date {
                group.date = date
            }
            groups[baseLower] = group
        }

        return groups.map { baseLower, group in
            var item = CardItem(
                id: "\(cardKey)|\(baseLower)",
                baseName: group.baseName,
                rawURL: group.rawURL,
                jpegURL: group.jpegURL,
                videoURL: group.videoURL,
                rawSize: group.rawSize,
                jpegSize: group.jpegSize,
                fileDate: group.date == .distantFuture ? Date() : group.date
            )
            if let sidecar = sidecars[baseLower], let values = XMP.read(from: sidecar) {
                item.rating = values.rating
                item.label = values.label
            }
            return item
        }
    }

    private func rebuildIndex() {
        indexByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        itemsRevision += 1
    }

    /// Reset to no items (card close / empty scan result) — the direct-
    /// assignment counterpart to rebuildIndex(), so itemsRevision is bumped
    /// here too instead of only after a non-empty scan.
    private func clearItems() {
        items = []
        indexByID = [:]
        itemsRevision += 1
    }

    #if DEBUG
    /// Test hook: inject items directly so rating/undo/keepers logic can be
    /// unit-tested without a real card scan.
    func _setItemsForTesting(_ newItems: [CardItem], cardKey key: String = "test-card") {
        cardKey = key
        cardRootURL = URL(fileURLWithPath: NSTemporaryDirectory())
        sourceKind = .folder
        items = newItems
        rebuildIndex()
    }

    /// Test hook: mark `project` as the open project (and load its posting
    /// order onto the current items) without resolving real sources.
    func _setOpenedProjectForTesting(_ project: ProjectRecord) {
        openedProject = project
        applyPostOrder(from: project)
    }

    /// Test hook: run `openProject` and await its completion by polling
    /// `isLoading` (set synchronously true at the top of `openProject`, and
    /// false exactly once at the end of its internal Task, on every path).
    func _openProjectForTesting(_ project: ProjectRecord, timeout: TimeInterval = 5) async {
        openProject(project)
        let deadline = Date().addingTimeInterval(timeout)
        while isLoading, Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    #endif

    // MARK: Rating / flag / label (optimistic, undoable, debounced persistence)

    func setRating(_ rating: Int, for id: String) {
        mutate(id: id) { $0.rating = max(0, min(5, rating)) }
    }

    func setFlag(_ flag: Flag, for id: String) {
        mutate(id: id) { $0.flag = ($0.flag == flag ? .none : flag) }
    }

    func setLabel(_ label: ColorLabel?, for id: String) {
        mutate(id: id) { $0.label = ($0.label == label ? nil : label) }
    }

    func incrementRating(for id: String) {
        guard let item = item(id: id) else { return }
        setRating(min(5, item.rating + 1), for: id)
    }

    /// Batch versions for multi-select. One undo entry per item.
    func batchSetRating(_ rating: Int, ids: Set<String>) { for id in ids { setRating(rating, for: id) } }
    func batchSetFlag(_ flag: Flag, ids: Set<String>) {
        for id in ids { mutate(id: id) { $0.flag = flag } }
    }

    /// What P / X (and their buttons and menu items) do to `ids`: when every
    /// photo already has `flag` it is removed from all of them, otherwise it
    /// is set on all (Lightroom's rule). One photo toggles the same way.
    /// Never touches the selection or the cursor.
    func batchToggleFlag(_ flag: Flag, ids: Set<String>) {
        let known = ids.filter { item(id: $0) != nil }
        guard !known.isEmpty else { return }
        let allHaveIt = flag != .none && known.allSatisfy { item(id: $0)?.flag == flag }
        batchSetFlag(allHaveIt || flag == .none ? .none : flag, ids: known)
    }
    func batchSetLabel(_ label: ColorLabel?, ids: Set<String>) {
        for id in ids { mutate(id: id) { $0.label = label } }
    }

    func undo() {
        guard let entry = undoStack.popLast(), let idx = indexByID[entry.itemID] else { return }
        items[idx].rating = entry.rating
        items[idx].flag = entry.flag
        items[idx].label = entry.label
        itemsRevision += 1
        persist(items[idx])
    }

    private func mutate(id: String, _ change: (inout CardItem) -> Void) {
        guard let idx = indexByID[id] else { return }
        let old = items[idx]
        change(&items[idx])
        guard items[idx].rating != old.rating || items[idx].flag != old.flag || items[idx].label != old.label else { return }
        itemsRevision += 1
        undoStack.append(UndoEntry(itemID: id, rating: old.rating, flag: old.flag, label: old.label))
        if undoStack.count > 200 { undoStack.removeFirst(undoStack.count - 200) }
        persist(items[idx])
    }

    /// DB write is immediate (cheap); the sidecar write next to the original
    /// is debounced per item so a swipe-up burst produces one file write.
    /// Runs for any file-based item, whatever is open (a folder or a project
    /// mixing several origins): the item's own URLs say where it lives.
    private func persist(_ item: CardItem) {
        upsertRecord(for: item)
        // Photos-library assets have no folder to drop a sidecar into.
        guard writeSidecarsToCard, !cardUnavailable, item.assetLocalID == nil,
              item.directoryURL != nil else { return }
        let includeExt = sidecarIncludesExtension
        sidecarTasks[item.id]?.cancel()
        sidecarTasks[item.id] = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            do {
                try XMP.writeSidecar(for: item, includeExtension: includeExt)
            } catch {
                guard let folder = item.directoryURL else { return }
                await self?.noteSidecarFailure(folder: folder, error: error)
            }
        }
    }

    /// Log once and show a one-time, non-blocking note per folder. Ratings
    /// stay in the database and are written as sidecars again at export.
    private func noteSidecarFailure(folder: URL, error: Error) {
        let path = folder.standardizedFileURL.path
        guard sidecarFailedFolders.insert(path).inserted else { return }
        Self.log.error("XMP sidecar write failed in \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        infoNote = "Couldn't write XMP sidecars to \(folder.lastPathComponent). Ratings are kept in Selecta and written at export."
    }

    private static let log = Logger(subsystem: "de.wollschlaeger.selectamac", category: "sidecar")

    #if DEBUG
    /// Test hook: wait until every pending debounced sidecar write finished.
    func _awaitSidecarWritesForTesting() async {
        for task in sidecarTasks.values { await task.value }
    }
    #endif

    private func upsertRecord(for item: CardItem) {
        // Derive the card key from the item's own id ("cardKey|…") rather
        // than the Library's current cardKey, so a rating applied in any
        // transient window can never be stamped onto a different card.
        let key = item.id.components(separatedBy: "|").first ?? cardKey
        let baseLower = item.baseName.lowercased()
        let predicate = #Predicate<AssetRecord> { $0.cardKey == key && $0.baseNameLower == baseLower }
        var descriptor = FetchDescriptor<AssetRecord>(predicate: predicate)
        descriptor.fetchLimit = 1
        let record: AssetRecord
        if let existing = (try? context.fetch(descriptor))?.first {
            record = existing
        } else {
            record = AssetRecord(cardKey: key, baseNameLower: baseLower)
            context.insert(record)
        }
        record.rating = item.rating
        record.flag = item.flag
        record.label = item.label
        record.updatedAt = Date()
        try? context.save()
    }

    private func fetchRecords(cardKey key: String) -> [String: AssetRecord] {
        let predicate = #Predicate<AssetRecord> { $0.cardKey == key }
        let records = (try? context.fetch(FetchDescriptor<AssetRecord>(predicate: predicate))) ?? []
        return Dictionary(records.map { ($0.baseNameLower, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

enum SettingsKeys {
    static let writeSidecarsToCard = "writeSidecarsToCard"
    static let sidecarIncludesExtension = "sidecarIncludesExtension"
    /// Marker for the one-time repair in `SettingsRepair`.
    static let sidecarSettingRepairedV1 = "sidecarSettingRepairedV1"
    static let exportMinStars = "exportMinStars"
    static let exportIncludePicks = "exportIncludePicks"
    static let showFilenames = "showFilenames"
    static let thumbSize = "thumbSize"
    static let projectLayout = "projectLayout"
    static let listPreviewWidth = "listPreviewWidth"
    static let hapticsEnabled = "hapticsEnabled"
    static let followSystemAppearance = "followSystemAppearance"
    static let projectSort = "projectSort"
    static let histogramVisible = "histogramVisible"
    static let loupeBlackBackground = "loupeBlackBackground"
    /// "high" (default, background preview cache) or "fast".
    static let previewQuality = "previewQuality"
    static let previewCacheCapGB = "previewCacheCapGB"
    static let exportDestBookmark = "exportDestBookmark"
    static let exportAlbumName = "exportAlbumName"
}

/// One-time fixes for settings damaged by earlier builds.
enum SettingsRepair {
    /// Unit tests used to switch "Write XMP sidecars" off in the app's real
    /// defaults (the test bundle runs inside the app) and did not always
    /// switch it back, e.g. when a run was interrupted. So a stored `false`
    /// from before this fix cannot be trusted: reset it once to the default
    /// (on). A user who really wants it off can turn it off again in
    /// Settings, and that choice then sticks.
    static func run(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: SettingsKeys.sidecarSettingRepairedV1) else { return }
        if defaults.object(forKey: SettingsKeys.writeSidecarsToCard) as? Bool == false {
            defaults.removeObject(forKey: SettingsKeys.writeSidecarsToCard)
        }
        defaults.set(true, forKey: SettingsKeys.sidecarSettingRepairedV1)
    }
}
