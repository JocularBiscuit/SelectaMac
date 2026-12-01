import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Adding single files from Finder to a project: the open panel behind
/// "Files or Folder…", plus drop and ⌘V on the project window. All three end
/// in `Library.addFiles`.
enum MacAddFiles {
    /// Types the open panel offers: photos, RAW and video. Folders stay
    /// selectable.
    static let contentTypes: [UTType] = [.image, .rawImage, .movie, .video]

    /// Shows the open panel (files and folders, several at once) and returns
    /// the choice, or nil when cancelled.
    @MainActor
    static func chooseFilesOrFolders() async -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = "Add Photos"
        panel.prompt = "Add"
        panel.message = "Choose photos, videos or folders. Nothing is copied."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = contentTypes
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await withCheckedContinuation { cont in
                panel.beginSheetModal(for: window) { cont.resume(returning: $0) }
            }
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.urls : nil
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// File URLs held by pasted / dropped item providers.
    static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { cont in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in cont.resume(returning: url) }
            }
            if let url, url.isFileURL { urls.append(url) }
        }
        return urls
    }
}

private struct MacAddFilesModifier: ViewModifier {
    let library: Library
    let project: ProjectRecord
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                Task { await library.addFiles(files, to: project) }
                return true
            } isTargeted: { isTargeted = $0 }
            .onPasteCommand(of: [.fileURL]) { providers in
                Task {
                    let urls = await MacAddFiles.fileURLs(from: providers)
                    guard !urls.isEmpty else { return }
                    await library.addFiles(urls, to: project)
                }
            }
            // Drop highlight: a dashed outline plus a label, so it doesn't
            // rely on colour alone. Never takes clicks.
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            Label("Drop to add to “\(project.name)”", systemImage: "plus.rectangle.on.folder")
                                .font(.headline)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// Accept photo files and folders from Finder (drop and ⌘V) into `project`.
    func addsFiles(to project: ProjectRecord, in library: Library) -> some View {
        modifier(MacAddFilesModifier(library: library, project: project))
    }
}
