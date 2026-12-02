import SwiftUI
import AppKit

/// State of the duplicates sheet: the scan, the groups and the user's choice
/// per group. Plain logic lives in `DuplicateReviewPlan`; this only holds it.
@MainActor
@Observable
final class DuplicateReviewModel {
    enum Phase: Equatable {
        case scanning(DuplicateProgress)
        case ready
    }

    private(set) var phase: Phase = .scanning(DuplicateProgress(phase: .reading, done: 0, total: 0))
    private(set) var groups: [DuplicateReviewGroup] = []
    private(set) var infos: [String: DuplicateInfo] = [:]
    /// Only groups holding one of these (the photos just added), nil = all.
    let onlyIDs: Set<String>?

    init(onlyIDs: Set<String>? = nil) { self.onlyIDs = onlyIDs }

    var removalCount: Int { DuplicateReviewPlan.removalCount(groups) }

    func scan(_ library: Library) async {
        let items = library.items
        let providers = library.duplicateProviders
        let result = await DuplicateScanner.scan(items: items, providers: providers) { [weak self] progress in
            Task { @MainActor in
                guard let self, case .scanning = self.phase else { return }
                self.phase = .scanning(progress)
            }
        }
        guard !Task.isCancelled else { return }
        infos = result.infos
        groups = DuplicateReviewPlan.build(groups: result.groups, items: items, infos: result.infos, only: onlyIDs)
        phase = .ready
    }

    /// Click a card: that one stays, the others of the group go.
    func keep(_ id: String, in groupID: Int) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].ids.contains(id) else { return }
        groups[index].keepID = id
    }

    /// Keep every photo of the group, or go back to the suggested one.
    func toggleKeepBoth(in groupID: Int) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].keepID = groups[index].keepID == nil ? groups[index].ids.first : nil
    }

    func resolutions() -> [DuplicateResolution] { DuplicateReviewPlan.resolutions(groups) }
}

/// "Find Duplicates…": groups of the same photo side by side, like merge
/// conflicts. One photo per group is kept; Remove takes the others out of the
/// project (never off disk or out of Photos).
struct MacDuplicatesSheet: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var model: DuplicateReviewModel
    @State private var isConfirming = false

    init(library: Library, onlyIDs: Set<String>? = nil) {
        self.library = library
        _model = State(initialValue: DuplicateReviewModel(onlyIDs: onlyIDs))
    }

    private var summary: String {
        let n = model.removalCount
        return n == 0 ? "Nothing to remove" : "Remove \(n) photo\(n == 1 ? "" : "s") from project"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 780, idealWidth: 860, minHeight: 560, idealHeight: 640)
        .task { await model.scan(library) }
        .confirmationDialog(
            "Remove \(model.removalCount) photo\(model.removalCount == 1 ? "" : "s") from this project?",
            isPresented: $isConfirming
        ) {
            Button("Remove", role: .destructive) { applyRemoval() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("They stay in your Photos library or on the card. Only this project forgets them. Numbers, ratings, flags and labels move to the photo you keep.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find Duplicates").font(.title3.weight(.semibold))
                Text(model.onlyIDs == nil ? "Click a photo to keep it. The others in its group leave the project."
                                          : "Showing the photos you just added. Click a photo to keep it.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .scanning(let progress):
            VStack(spacing: 10) {
                if progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                        .frame(maxWidth: 320)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progressText(progress))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            if model.groups.isEmpty {
                ContentUnavailableView {
                    Label("No Duplicates", systemImage: "checkmark.circle")
                } description: {
                    Text("No photo in this project appears twice.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(model.groups) { group in
                            MacDuplicateGroupView(group: group, library: library, infos: model.infos,
                                                  onKeep: { model.keep($0, in: group.id) },
                                                  onToggleBoth: { model.toggleKeepBoth(in: group.id) })
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func progressText(_ p: DuplicateProgress) -> String {
        switch p.phase {
        case .reading: return p.total == 0 ? "Reading photos…" : "Reading photos… \(p.done) of \(p.total)"
        case .comparing: return "Comparing similar shots… \(p.done) of \(p.total)"
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(summary)
                .monospacedDigit()
                .foregroundStyle(model.removalCount == 0 ? Theme.textSecondary : Theme.textPrimary)
            Spacer()
            Button("Remove") { isConfirming = true }
                .keyboardShortcut(.defaultAction)
                .disabled(model.removalCount == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func applyRemoval() {
        let removed = library.resolveDuplicates(model.resolutions())
        if removed > 0 {
            library.infoNote = "Removed \(removed) photo\(removed == 1 ? "" : "s") from the project. They stay in Photos and on disk."
            library.duplicateReviewIDs = nil
        }
        dismiss()
    }
}

// MARK: - One group

private struct MacDuplicateGroupView: View {
    let group: DuplicateReviewGroup
    let library: Library
    let infos: [String: DuplicateInfo]
    let onKeep: (String) -> Void
    let onToggleBoth: () -> Void

    private var title: String {
        group.kind == .exact ? "Same photo twice" : "Same shot, different files"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: group.kind == .exact ? "equal.square" : "square.on.square")
                    .font(.subheadline.weight(.semibold))
                Text("\(group.ids.count) photos")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Button(action: onToggleBoth) {
                    Label("Keep Both", systemImage: group.keepID == nil ? "checkmark.square" : "square")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Keep every photo of this group")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(group.ids, id: \.self) { id in
                        if let item = library.item(id: id) {
                            MacDuplicateCard(item: item, info: infos[id], number: item.postOrder,
                                             state: state(of: id)) { onKeep(id) }
                        }
                    }
                }
                .padding(2)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func state(of id: String) -> MacDuplicateCard.State {
        guard let keep = group.keepID else { return .keptBoth }
        return keep == id ? .kept : .removed
    }
}

// MARK: - One photo

private struct MacDuplicateCard: View {
    enum State { case kept, removed, keptBoth }

    let item: CardItem
    let info: DuplicateInfo?
    let number: Int?
    let state: State
    let onTap: () -> Void

    @SwiftUI.State private var image: PlatformImage?
    @SwiftUI.State private var assetName: String?
    @SwiftUI.State private var assetSize: Int64?

    private static let width: CGFloat = 188

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                Rectangle()
                    .fill(Theme.cell)
                    .frame(width: Self.width - 16, height: 124)
                    .overlay {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .opacity(state == .removed ? 0.5 : 1)
                    .overlay(alignment: .topLeading) { badge.padding(6) }

                Text(filename)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail(item.badge + (info?.hasSize == true ? " · \(info!.width) × \(info!.height)" : ""))
                detail(sizeText)
                detail(marksText)
                detail(source)
            }
            .padding(8)
            .frame(width: Self.width, alignment: .leading)
            .background(Theme.cell.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(state == .removed ? Color.secondary.opacity(0.4) : Theme.accent,
                                  style: StrokeStyle(lineWidth: state == .removed ? 1 : 3,
                                                     dash: state == .keptBoth ? [6, 4] : []))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(filename), \(state == .removed ? "will be removed" : "kept")")
        .task(id: item.id) {
            image = await ThumbnailStore.shared.thumbnail(for: item, maxPixel: 400)
            if let assetID = item.assetLocalID {
                assetName = await PhotoLibrarySource.shared.originalFilename(assetID: assetID)
                assetSize = await PhotoLibrarySource.shared.originalFileSize(assetID: assetID)
            }
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// Shape and words, not colour alone: Keep / Remove.
    private var badge: some View {
        let (icon, text): (String, String) = {
            switch state {
            case .kept: return ("checkmark.circle.fill", "Keep")
            case .keptBoth: return ("checkmark.circle", "Keep")
            case .removed: return ("minus.circle.fill", "Remove")
            }
        }()
        return Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
    }

    private var filename: String {
        if item.assetLocalID != nil { return assetName ?? item.baseName }
        return item.previewURL?.lastPathComponent ?? item.baseName
    }

    private var sizeText: String {
        let bytes = item.assetLocalID != nil ? assetSize : (item.totalSize > 0 ? item.totalSize : nil)
        return bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Size unknown"
    }

    private var marksText: String {
        var parts: [String] = []
        if let number { parts.append("#\(number)") }
        if item.rating > 0 { parts.append(String(repeating: "★", count: item.rating)) }
        switch item.flag {
        case .pick: parts.append("Pick")
        case .reject: parts.append("Reject")
        case .none: break
        }
        if let label = item.label { parts.append(label.rawValue) }
        return parts.isEmpty ? "No number, rating or label" : parts.joined(separator: " · ")
    }

    private var source: String {
        if item.assetLocalID != nil { return "Photos" }
        let folder = item.directoryURL?.lastPathComponent ?? ""
        return folder.isEmpty ? "Folder" : "Folder · \(folder)"
    }
}
