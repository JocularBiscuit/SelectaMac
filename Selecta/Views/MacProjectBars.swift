import SwiftUI

/// Bars above a project's photos, the same in the grid and the list: the
/// project folder tabs (All / Picks / Not Picks / Rejects) with the Grid /
/// List switch and the numbering toggle, then the filter and sort bar.
struct MacProjectHeader: View {
    @Bindable var library: Library
    let actions: MacProjectActions
    @AppStorage(SettingsKeys.projectLayout) private var layoutRaw = MacProjectLayout.grid.rawValue

    var body: some View {
        VStack(spacing: 0) {
            if library.openedProject != nil {
                projectFolderTabs
                    .zIndex(1) // ⌥ hints may hang over the filter bar
            }
            filterBar
        }
    }

    // MARK: Project folder tabs (All / Picks / Not Picks / Rejects)

    private var projectFolderTabs: some View {
        HStack(spacing: 6) {
            folderTab("All", folder: .all, hint: ShortcutCatalog.showAll)
            folderTab("Picks", folder: .picks, hint: ShortcutCatalog.showPicks)
            folderTab("Not Picks", folder: .notPicks, hint: ShortcutCatalog.showNotPicks)
            folderTab("Rejects", folder: .rejects, hint: ShortcutCatalog.showRejects)
            Spacer(minLength: 0)
            layoutSwitch
            numberingToggle
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private func folderTab(_ title: String, folder: Library.ProjectFolder, hint: ShortcutEntry) -> some View {
        let active = library.projectFolder == folder
        return Button {
            actions.setFolder(folder)
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.black : Theme.textSecondary)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(active ? Theme.accent : Theme.surfaceElevated, in: Capsule())
        }
        .buttonStyle(.plain)
        .animation(nil, value: active)
        .shortcutHint(hint, alignment: .bottom, outset: 6)
    }

    /// Grid / List, two fixed icons: only the fill moves between them.
    private var layoutSwitch: some View {
        HStack(spacing: 0) {
            ForEach(MacProjectLayout.allCases) { layout in
                let active = layoutRaw == layout.rawValue
                Button {
                    actions.setLayout(layout)
                } label: {
                    Image(systemName: layout.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? Color.black : Theme.textSecondary)
                        .frame(width: 30, height: 22)
                        .background(active ? Theme.accent : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(layout == .grid ? "Grid (G)" : "List (L)")
                .shortcutHint(layout == .grid ? ShortcutCatalog.gridKey : ShortcutCatalog.listKey,
                              alignment: .bottom, outset: 7)
                .accessibilityLabel(layout.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(1)
        .background(Theme.surfaceElevated, in: Capsule())
        .animation(nil, value: layoutRaw)
    }

    /// Same label and size on or off, only the fill changes.
    private var numberingToggle: some View {
        Button {
            actions.toggleNumbering()
        } label: {
            Label("Number", systemImage: "list.number")
                .font(.caption.weight(.semibold))
                .foregroundStyle(actions.isNumbering ? Color.black : Theme.textSecondary)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(actions.isNumbering ? Theme.accent : Theme.surfaceElevated, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(actions.isNumbering ? "Stop numbering" : "Number photos in posting order")
        .shortcutHint(ShortcutCatalog.numbering, alignment: .bottom, outset: 6)
        .accessibilityLabel(actions.isNumbering ? "Stop numbering" : "Number photos")
    }

    // MARK: Filter / sort bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Any rating") { library.ratingFilter = .off }
                ForEach(1...5, id: \.self) { n in
                    Button("★\(n)+") { library.ratingFilter = .atLeast(n) }
                }
                Button("Unrated") { library.ratingFilter = .exactly(0) }
            } label: {
                Label(ratingFilterLabel, systemImage: "star")
            }

            Picker("", selection: $library.flagFilter) {
                ForEach(FlagFilter.allCases) { f in Text(f.rawValue).tag(f) }
            }
            .labelsHidden()
            .frame(width: 130)

            Picker("", selection: $library.typeFilter) {
                ForEach(TypeFilter.allCases) { t in Text(t.rawValue).tag(t) }
            }
            .labelsHidden()
            .frame(width: 130)

            Spacer(minLength: 8)

            Picker("Sort", selection: Binding(
                get: { library.sortKey },
                set: { actions.setSort($0) }
            )) {
                ForEach(actions.sortKeys) { k in Text(MacProjectActions.title(for: k)).tag(k) }
            }
            .labelsHidden()
            .frame(width: 130)
            .help("Sort by")

            Button {
                actions.toggleSortDirection()
            } label: {
                Image(systemName: library.sortAscending ? "arrow.up" : "arrow.down")
                    .frame(width: 14)
            }
            .help(library.sortAscending ? "Ascending" : "Descending")

            if library.ratingFilter != .off || library.flagFilter != .any || library.typeFilter != .any {
                Button("Clear") { library.clearFilters() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private var ratingFilterLabel: String {
        switch library.ratingFilter {
        case .off: return "Rating"
        case .atLeast(let n): return "★\(n)+"
        case .exactly(0): return "Unrated"
        case .exactly(let n): return "★\(n)"
        }
    }
}

/// Bar below a project's photos, the same in the grid and the list: the
/// numbering bar while numbering, the batch bar while photos are selected,
/// otherwise the photo count with a key hint.
struct MacProjectFooter: View {
    @Bindable var library: Library
    let actions: MacProjectActions
    let count: Int
    let hint: String

    var body: some View {
        Group {
            if actions.isNumbering {
                numberingBar
            } else if !library.selection.isEmpty {
                batchBar
            } else {
                statusBar
            }
        }
        .animation(nil, value: actions.isNumbering)
        .animation(nil, value: library.selection)
    }

    private var statusBar: some View {
        HStack {
            Text("\(count) shots")
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            MacPreviewProgressView(progress: PreviewCache.shared.progress)
            Spacer()
            Text(hint)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.surface)
    }

    private var numberingBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Click photos in posting order")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(verbatim: "Next: \(library.nextFreePostOrder) · Type a number · N add/remove · ⌥←/→ move")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                actions.undoLastNumber()
            } label: {
                Label("Undo Last", systemImage: "arrow.uturn.backward")
            }
            .disabled(!actions.canUndoLastNumber)
            .help("Take the last number back (⌘Z)")
            .shortcutHint(ShortcutCatalog.undoLastNumber, alignment: .top)
            Button("Arrange…") { actions.showPostingOrder() }
                .shortcutHint(ShortcutCatalog.postingOrder, alignment: .top)
            // Escape also ends numbering (see the grid's onKeyPress); Return
            // stays "open in loupe" so it never means two things here.
            Button("Done") { actions.setNumbering(false) }
                .shortcutHint(ShortcutCatalog.stopNumbering, alignment: .top)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Theme.surfaceElevated)
    }

    private var batchBar: some View {
        HStack(spacing: 10) {
            Text("\(library.selection.count) selected")
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)

            Spacer(minLength: 8)

            ForEach(0...5, id: \.self) { n in
                Button {
                    library.batchSetRating(n, ids: library.selection)
                } label: {
                    Image(systemName: n == 0 ? "star.slash" : "star.fill")
                }
                .help(n == 0 ? "Clear rating" : "Rate \(n)")
                .shortcutHint(ShortcutCatalog.rating(n), alignment: .top)
            }

            Divider().frame(height: 16)

            Button {
                library.batchSetFlag(.pick, ids: library.selection)
            } label: {
                Label("Pick", systemImage: "flag.fill")
            }
            .tint(Theme.pick)
            .shortcutHint(ShortcutCatalog.pick, alignment: .top)

            Button {
                library.batchSetFlag(.reject, ids: library.selection)
            } label: {
                Label("Reject", systemImage: "xmark")
            }
            .tint(Theme.reject)
            .shortcutHint(ShortcutCatalog.reject, alignment: .top)

            if library.openedProject != nil {
                Divider().frame(height: 16)

                Menu {
                    MacPostOrderMenuItems(actions: actions, ids: library.orderedSelection)
                } label: {
                    Label("Number", systemImage: "number")
                }
                .fixedSize()
                .help("Posting order for the selection")
                .shortcutHint(ShortcutCatalog.setNumber, alignment: .top)

                Button {
                    actions.removeSelectionFromProject()
                } label: {
                    Label("Remove", systemImage: "minus.circle")
                }
                .help("Remove from Project (photos stay in Photos or on the card)")
                .shortcutHint(ShortcutCatalog.removeFromProject, alignment: .top)
            }

            Divider().frame(height: 16)

            Button("Deselect") { library.selection.removeAll() }
                .shortcutHint(ShortcutCatalog.clearSelection, alignment: .top)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.surfaceElevated)
    }
}


/// "Preparing previews 34 of 107" with a thin bar. Fixed width and height, so
/// it fades in and out without moving anything around it.
struct MacPreviewProgressView: View {
    let progress: PreviewProgress

    private var finished: Int { progress.done + progress.offline + progress.failed }

    private var label: String {
        if progress.isRunning { return "Preparing previews \(finished) of \(progress.total)" }
        var notes: [String] = []
        if progress.offline > 0 { notes.append("\(progress.offline) not available offline") }
        if progress.failed > 0 { notes.append("\(progress.failed) failed") }
        return notes.joined(separator: ", ")
    }

    var body: some View {
        let visible = progress.total > 0 && (progress.isRunning || progress.hasNote)
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            ProgressView(value: Double(finished), total: Double(max(progress.total, 1)))
                .progressViewStyle(.linear)
                .controlSize(.mini)
                .opacity(progress.isRunning ? 1 : 0)
        }
        .frame(width: 240, height: 24, alignment: .leading)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false)
    }
}
