import SwiftUI
import SwiftData

@main
struct SelectaMacApp: App {
    let container: ModelContainer

    @AppStorage(SettingsKeys.followSystemAppearance) private var followSystemAppearance = false

    init() {
        SettingsRepair.run()
        CopyOutTemp.cleanup()
        do {
            container = try ModelContainer(for: AssetRecord.self, CardSession.self, ProjectRecord.self)
        } catch {
            // If the store is corrupted, start fresh rather than crash-looping.
            // Ratings also live in XMP sidecars on the card, so nothing is truly lost.
            let fresh = ModelConfiguration(isStoredInMemoryOnly: false)
            container = try! ModelContainer(
                for: AssetRecord.self, CardSession.self, ProjectRecord.self,
                configurations: fresh
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .preferredColorScheme(followSystemAppearance ? nil : .dark)
                .frame(minWidth: 900, minHeight: 560)
        }
        .modelContainer(container)
        .windowResizability(.contentSize)
        .commands {
            SelectaCommands()
        }

        // Opened from Help ▸ Keyboard Shortcuts (⇧⌘K) only, not the Window menu.
        Window("Keyboard Shortcuts", id: MacShortcutsSheet.windowID) {
            MacShortcutsSheet()
                .preferredColorScheme(followSystemAppearance ? nil : .dark)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()

        Settings {
            MacSettingsView()
        }
    }
}
