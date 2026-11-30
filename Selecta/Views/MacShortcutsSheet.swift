import SwiftUI

/// Keyboard Shortcuts window (Help ▸ Keyboard Shortcuts, ⇧⌘K). Lists
/// `ShortcutCatalog`, the same table the menu bar is built from, so the
/// two can't drift apart.
struct MacShortcutsSheet: View {
    static let windowID = "keyboard-shortcuts"

    /// Also shown in Settings ▸ Keyboard Shortcuts.
    static let holdOptionHint = "Hold ⌥ to see shortcuts on screen"

    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.flexible(), spacing: 28, alignment: .top),
        GridItem(.flexible(), spacing: 28, alignment: .top),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(Self.holdOptionHint)
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                    ForEach(ShortcutCatalog.Group.allCases) { group in
                        section(group)
                    }
                }
            }
            .padding(20)
        }
        .frame(minWidth: 620, idealWidth: 660, minHeight: 420, idealHeight: 640)
        .background(Theme.bg)
        .background(EscapeToDismiss { dismiss() })
    }

    private func section(_ group: ShortcutCatalog.Group) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(group.rawValue)
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 8)
            ForEach(ShortcutCatalog.entries(group)) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(entry.title)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(entry.keys)
                        .font(.callout.monospaced())
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: Theme.chipRadius))
                }
                .font(.callout)
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
            }
        }
    }
}
