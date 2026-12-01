import SwiftUI
import SwiftData
import AppKit

/// Root window: a projects sidebar (like the iOS app's "photo albums" home
/// screen) and a detail pane that opens whichever project is selected.
/// Everything reads/writes through the same `Library` engine as iOS —
/// this app keeps its own independent SwiftData store (a separate app, no
/// sync with the iPhone app, by design).
struct MacRootView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var library: Library?

    @Query private var projects: [ProjectRecord]
    @State private var selectedProject: ProjectRecord?
    @AppStorage(SettingsKeys.projectSort) private var projectSort: ProjectSort = .recentlyOpened
    /// "Recently Opened" order is taken from this snapshot, not live: opening
    /// a project stamps `lastOpenedAt`, and re-sorting on that would make
    /// the row jump to the top under the click. Refreshed on launch, when the
    /// sort changes and when projects are added or removed.
    @State private var openedSnapshot: [PersistentIdentifier: Date] = [:]

    @State private var showNewProjectAlert = false
    @State private var newProjectName = ""
    @State private var renameTarget: ProjectRecord?
    @State private var renameText = ""
    /// Non-nil → the "Name Already Used" alert is up for this name.
    @State private var duplicateName: String?
    /// Which prompt to reopen after it: a rename (this project) or, when nil,
    /// the New Project prompt.
    @State private var retryRenameTarget: ProjectRecord?
    @State private var showAllProjectsMap = false
    /// The project just made with New Project: its detail view opens the
    /// "Add Photos to …" chooser once, then clears this.
    @State private var justCreatedProject: PersistentIdentifier?
    /// Non-nil → "Delete “name”?" is up. Held by id, not by row, so nothing
    /// about the row (or the one that slides into its place) drives it.
    @State private var pendingDelete: MacProjectDeletion?
    /// True when the open project was chosen with the arrow keys in the
    /// sidebar: then the sidebar keeps focus so browsing goes on. A click
    /// (or any other way of opening) sends keys to the photos.
    @State private var openedFromSidebarKeys = false
    /// Each new value moves keyboard focus back into the open project's
    /// photos (after the window's own alerts and sheets close).
    @State private var contentFocusRequest = 0

    var body: some View {
        Group {
            if let library {
                NavigationSplitView {
                    sidebar(library: library)
                } detail: {
                    if let selectedProject {
                        MacProjectView(
                            library: library,
                            project: selectedProject,
                            offerAddPhotos: justCreatedProject == selectedProject.persistentModelID,
                            onOfferedAddPhotos: { justCreatedProject = nil },
                            claimsFocusOnOpen: !openedFromSidebarKeys,
                            externalFocusRequest: contentFocusRequest
                        )
                        .id(selectedProject.persistentModelID)
                    } else {
                        ContentUnavailableView(
                            projects.isEmpty ? "No Projects Yet" : "Select a Project",
                            systemImage: "photo.stack",
                            description: Text(projects.isEmpty
                                ? "Create a project with + or ⌘N, then add photos to it. Drop photos from Finder onto a project to add them."
                                : "Choose a project on the left, or create a new one.")
                        )
                    }
                }
                .sheet(isPresented: $showAllProjectsMap) {
                    MacAllProjectsMapView(
                        projects: sortedProjects,
                        annotate: { library.withStoredMarks($0) },
                        onOpenProject: { project in open(project) }
                    )
                }
            } else {
                ProgressView().onAppear {
                    library = Library(context: modelContext)
                }
            }
        }
        .onAppear {
            snapshotOpenDates()
            ShortcutHintState.shared.start()
        }
        .onChange(of: projectSort) { _, _ in snapshotOpenDates() }
        .onChange(of: projects.count) { _, _ in snapshotOpenDates() }
        .onChange(of: isPresentingModal) { _, shown in
            if !shown, !openedFromSidebarKeys { contentFocusRequest &+= 1 }
        }
        .focusedSceneValue(\.macProjectOverviewActions, overviewActions)
        .alert("New Project", isPresented: $showNewProjectAlert) {
            TextField("Project name", text: $newProjectName)
            Button("Create") { createProject() }
            Button("Cancel", role: .cancel) { newProjectName = "" }
        }
        .alert("Rename Project", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Project name", text: $renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        // Duplicate name: explain, then reopen the prompt that was used with
        // the typed text still in it so it can just be tweaked.
        .alert("Name Already Used", isPresented: Binding(
            get: { duplicateName != nil },
            set: { if !$0 { duplicateName = nil } }
        )) {
            Button("OK", role: .cancel) { reopenAfterDuplicate() }
        } message: {
            Text("A project named “\(duplicateName ?? "")” already exists. Choose a different name.")
        }
        // Deleting always asks first. Return means Cancel, never Delete.
        .alert(pendingDelete?.title ?? "", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { deletion in
            Button("Delete", role: .destructive) { confirmDelete(deletion) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
                .keyboardShortcut(.defaultAction)
        } message: { _ in
            Text(MacProjectDeletion.message)
        }
    }

    // MARK: Sidebar

    private func sidebar(library: Library) -> some View {
        List(selection: sidebarSelection) {
            Section("Projects") {
                ForEach(sortedProjects) { project in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name)
                            .lineLimit(1)
                        Text(Self.countText(library.memberCount(of: project)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .tag(project)
                    // Drop photos from Finder straight onto a project.
                    .dropDestination(for: URL.self) { urls, _ in
                        let files = urls.filter(\.isFileURL)
                        guard !files.isEmpty else { return false }
                        Task {
                            await library.addFiles(files, to: project)
                            if selectedProject !== project { open(project) }
                        }
                        return true
                    }
                    .contextMenu {
                        Button("Rename…") { rename(project) }
                        Divider()
                        // Only asks; the delete runs from the alert, after
                        // this menu is long gone.
                        Button("Delete…", role: .destructive) { requestDelete(project) }
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        // Hold ⌥: where the shortcut list lives (no button of its own).
        .overlay(alignment: .bottomLeading) {
            ShortcutHintLabel(entry: ShortcutCatalog.shortcuts)
                .padding(10)
        }
        // Two fixed items so the narrow sidebar part of the toolbar never
        // overflows. Sorting and the all-projects map are also in the View
        // menu.
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Section("Sort Projects") {
                        Picker("Sort Projects", selection: $projectSort) {
                            ForEach(ProjectSort.allCases) { sort in
                                Text(sort.rawValue).tag(sort)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        .disabled(projects.count < 2)
                    }
                    Divider()
                    Button("All Projects Map") { showAllProjectsMapSheet() }
                        .disabled(projects.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("Sort Projects, All Projects Map")

                Button {
                    newProject()
                } label: {
                    Label("New Project", systemImage: "plus")
                }
                // ⌘N lives on File ▸ New Project (SelectaCommands), one source.
                .help("New Project (⌘N)")
                .shortcutHint(ShortcutCatalog.newProject, alignment: .bottomTrailing, outset: 0)
            }
        }
        .navigationTitle("Selecta")
    }

    /// The sidebar's selection. Notes whether the change came from the
    /// keyboard (the event is still current inside the setter), so a click
    /// sends focus to the photos while ↑/↓ in a focused sidebar keep browsing.
    private var sidebarSelection: Binding<ProjectRecord?> {
        Binding(
            get: { selectedProject },
            set: { project in
                openedFromSidebarKeys = NSApp.currentEvent?.type == .keyDown
                selectedProject = project
            }
        )
    }

    /// Opens a project from anywhere but the sidebar; keys go to its photos.
    private func open(_ project: ProjectRecord) {
        openedFromSidebarKeys = false
        selectedProject = project
    }

    /// True while one of the window's own alerts or sheets is up.
    private var isPresentingModal: Bool {
        showNewProjectAlert || renameTarget != nil || duplicateName != nil
            || pendingDelete != nil || showAllProjectsMap
    }

    /// "0 photos", "1 photo", "12 photos".
    static func countText(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count) photos"
    }

    // MARK: Sorting

    private var sortedProjects: [ProjectRecord] {
        guard projectSort == .recentlyOpened else { return projectSort.sorted(projects) }
        return projects.sorted { a, b in
            let da = openedSnapshot[a.persistentModelID] ?? (a.lastOpenedAt ?? a.createdAt)
            let db = openedSnapshot[b.persistentModelID] ?? (b.lastOpenedAt ?? b.createdAt)
            if da == db { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return da > db
        }
    }

    private func snapshotOpenDates() {
        var dates: [PersistentIdentifier: Date] = [:]
        for project in projects {
            dates[project.persistentModelID] = project.lastOpenedAt ?? project.createdAt
        }
        openedSnapshot = dates
    }

    // MARK: Actions (named so a Commands menu can bind them)

    /// Everything the overview can do, published as a focused scene value so
    /// a menu bar `Commands` can call it.
    private var overviewActions: MacProjectOverviewActions {
        MacProjectOverviewActions(
            newProject: { newProject() },
            renameSelectedProject: selectedProject.map { project in { rename(project) } },
            deleteSelectedProject: selectedProject.map { project in { requestDelete(project) } },
            showAllProjectsMap: projects.isEmpty ? nil : { showAllProjectsMapSheet() },
            projectSort: projectSort,
            setProjectSort: { setSort($0) }
        )
    }

    /// Opens the New Project prompt (empty).
    func newProject() {
        newProjectName = ""
        retryRenameTarget = nil
        showNewProjectAlert = true
    }

    /// Opens the Rename prompt for `project`, prefilled with its name.
    func rename(_ project: ProjectRecord) {
        renameText = project.name
        renameTarget = project
    }

    /// Rename prompt for the project open in the detail pane, if any.
    func renameSelectedProject() {
        guard let selectedProject else { return }
        rename(selectedProject)
    }

    /// Asks "Delete “name”?" for `project`. Presented on the next run loop
    /// turn so a context menu that triggered it has fully closed first.
    func requestDelete(_ project: ProjectRecord) {
        let deletion = MacProjectDeletion(project: project)
        DispatchQueue.main.async { pendingDelete = deletion }
    }

    /// The confirmed delete: looks the project up by id (it may already be
    /// gone) and clears the selection first so nothing points at it.
    private func confirmDelete(_ deletion: MacProjectDeletion) {
        pendingDelete = nil
        guard let library,
              let project = projects.first(where: { $0.persistentModelID == deletion.id }) else { return }
        if selectedProject?.persistentModelID == deletion.id { selectedProject = nil }
        library.deleteProject(project)
    }

    /// Shows every project's located photos on one map.
    func showAllProjectsMapSheet() {
        guard !projects.isEmpty else { return }
        showAllProjectsMap = true
    }

    /// Changes (and persists) the sidebar order.
    func setSort(_ sort: ProjectSort) {
        projectSort = sort
    }

    private func createProject() {
        guard let library else { return }
        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { newProjectName = ""; return }
        if library.isProjectNameTaken(name) {
            // Keep the typed text so the reopened prompt can be tweaked.
            retryRenameTarget = nil
            presentAfterDismiss { duplicateName = name }
            return
        }
        newProjectName = ""
        let project = library.createProject(named: name)
        // Straight on to choosing photos, like iOS (an empty project is never
        // an error, see Library.openProject).
        justCreatedProject = project.persistentModelID
        open(project)
    }

    private func commitRename() {
        guard let library, let project = renameTarget else { return }
        renameTarget = nil
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, library.isProjectNameTaken(name, excluding: project) {
            retryRenameTarget = project
            presentAfterDismiss { duplicateName = name }
            return
        }
        library.renameProject(project, to: name)
    }

    private func reopenAfterDuplicate() {
        duplicateName = nil
        let retry = retryRenameTarget
        retryRenameTarget = nil
        presentAfterDismiss {
            // renameText / newProjectName still hold the typed text.
            if let retry { renameTarget = retry } else { showNewProjectAlert = true }
        }
    }

    /// SwiftUI can drop an alert requested in the same tick the previous one
    /// dismisses; a short delay lets the dismissal finish first.
    private func presentAfterDismiss(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: action)
    }
}

// MARK: - Delete confirmation

/// One pending "Delete Project" confirmation: which project (by id) and
/// the alert's text.
struct MacProjectDeletion: Identifiable, Equatable {
    let id: PersistentIdentifier
    let name: String

    init(project: ProjectRecord) {
        id = project.persistentModelID
        name = project.name
    }

    var title: String { "Delete “\(name)”?" }

    static let message = "The project, its ratings and its posting order are removed. Your photos stay in Photos or in their folder."
}

// MARK: - Focused actions for menu commands

/// The project overview's user actions, for a menu bar `Commands` to bind:
///
///     @FocusedValue(\.macProjectOverviewActions) var overview
///     Button("New Project") { overview?.newProject() }
///     Button("Rename Project…") { overview?.renameSelectedProject?() }
///         .disabled(overview?.renameSelectedProject == nil)
///
/// Optional closures are nil when the action isn't available right now.
struct MacProjectOverviewActions {
    var newProject: () -> Void
    var renameSelectedProject: (() -> Void)?
    /// Asks before deleting the selected project (File ▸ Delete Project…).
    var deleteSelectedProject: (() -> Void)?
    var showAllProjectsMap: (() -> Void)?
    var projectSort: ProjectSort
    var setProjectSort: (ProjectSort) -> Void
}

private struct MacProjectOverviewActionsKey: FocusedValueKey {
    typealias Value = MacProjectOverviewActions
}

extension FocusedValues {
    var macProjectOverviewActions: MacProjectOverviewActions? {
        get { self[MacProjectOverviewActionsKey.self] }
        set { self[MacProjectOverviewActionsKey.self] = newValue }
    }
}
