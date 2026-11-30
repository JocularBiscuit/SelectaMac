import XCTest
import SwiftUI
import AppKit
@testable import SelectaMac

/// The shortcut table that builds the menu bar and the cheat sheet.
final class ShortcutCatalogTests: XCTestCase {

    private var menuEntries: [ShortcutEntry] {
        ShortcutCatalog.Group.allCases.flatMap(ShortcutCatalog.entries).filter { $0.key != nil }
    }

    func testMenuShortcutsAreUnique() {
        var seen: [String: String] = [:]
        for entry in menuEntries {
            if let other = seen[entry.keys], other != entry.title {
                XCTFail("\(entry.keys) used by both \(other) and \(entry.title)")
            }
            seen[entry.keys] = entry.title
        }
    }

    func testNoSystemReservedShortcuts() {
        let reserved: Set<String> = ["⌘H", "⌘Q", "⌘W", "⌘M", "⌘,", "⌘C", "⌘V", "⌘X", "⌘⇥"]
        for entry in menuEntries {
            XCTAssertFalse(reserved.contains(entry.keys), "\(entry.title) uses reserved \(entry.keys)")
        }
    }

    func testDisplayStrings() {
        XCTAssertEqual(ShortcutCatalog.newProject.keys, "⌘N")
        XCTAssertEqual(ShortcutCatalog.shortcuts.keys, "⇧⌘K")
        XCTAssertEqual(ShortcutCatalog.allProjectsMap.keys, "⌥⇧⌘M")
        XCTAssertEqual(ShortcutCatalog.removeFromProject.keys, "⌘⌫")
        XCTAssertEqual(ShortcutCatalog.pick.menuTitle, "Pick (P)")
        XCTAssertEqual(ShortcutCatalog.numbering.menuTitle, "Numbering Mode")
        XCTAssertEqual(ShortcutCatalog.ratingTitle(3), "3 Stars (3)")
        XCTAssertEqual(ShortcutCatalog.labelTitle(.red), "Red (6)")
        XCTAssertEqual(ShortcutCatalog.labelTitle(.purple), "Purple")
        XCTAssertEqual(ShortcutCatalog.largerThumbnails.keys, "⌘+")
        XCTAssertEqual(ShortcutCatalog.smallerThumbnails.keys, "⌘-")
    }

    /// Punctuation moves between layouts ("/" is ⇧7 on German), so a menu
    /// shortcut on it may be impossible to type. Letters, digits and named
    /// keys (⌫, arrows …) are where users expect them on US and German.
    /// Deliberate exception: ⌘+ / ⌘- thumbnail zoom, which every Mac app
    /// uses and which `MacThumbnailZoomKeyMonitor` matches by character on
    /// any layout (tested in `testThumbnailZoomKeysOnUSAndGerman`).
    func testMenuShortcutsAreLayoutSafe() {
        let exceptions = Set(ShortcutCatalog.layoutExceptions.map(\.id))
        XCTAssertEqual(exceptions.count, 2, "only ⌘+ / ⌘- may use punctuation")
        let named: [KeyEquivalent] = [.delete, .deleteForward, .return, .escape, .space,
                                      .leftArrow, .rightArrow, .upArrow, .downArrow, .tab]
        for entry in menuEntries {
            guard let key = entry.key else { continue }
            if named.contains(key) || exceptions.contains(entry.id) { continue }
            let isAlphanumeric = key.character.isASCII && (key.character.isLetter || key.character.isNumber)
            XCTAssertTrue(isAlphanumeric, "\(entry.title) uses layout-dependent key \(entry.keys)")
        }
    }

    /// ⌘+ must zoom in on German (own "+" key, keyCode 30) and US (⌘= or
    /// ⇧⌘= on keyCode 24), ⌘- out on both (German "-" is keyCode 44).
    func testThumbnailZoomKeysOnUSAndGerman() {
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "+", keyCode: 30, modifiers: .command), 1)   // DE ⌘+
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "=", keyCode: 24, modifiers: .command), 1)   // US ⌘=
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "+", keyCode: 24, modifiers: [.command, .shift]), 1) // US ⇧⌘=
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "+", keyCode: 69, modifiers: .command), 1)   // keypad +
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "-", keyCode: 27, modifiers: .command), -1)  // US ⌘-
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "-", keyCode: 44, modifiers: .command), -1)  // DE ⌘-
        XCTAssertEqual(MacThumbnailZoom.steps(characters: "-", keyCode: 78, modifiers: .command), -1)  // keypad -
        // Not zoom: no ⌘, or ⌥/⌃ added, or another key.
        XCTAssertNil(MacThumbnailZoom.steps(characters: "+", keyCode: 30, modifiers: []))
        XCTAssertNil(MacThumbnailZoom.steps(characters: "+", keyCode: 30, modifiers: [.command, .option]))
        XCTAssertNil(MacThumbnailZoom.steps(characters: "-", keyCode: 27, modifiers: [.command, .control]))
        XCTAssertNil(MacThumbnailZoom.steps(characters: "n", keyCode: 45, modifiers: .command))
    }

    func testThumbnailZoomStepsAndClamps() {
        let step = Double(MacGridMetrics.sizeStep)
        XCTAssertEqual(MacThumbnailZoom.size(after: 160, steps: 1), 160 + step)
        XCTAssertEqual(MacThumbnailZoom.size(after: 160, steps: -1), 160 - step)
        XCTAssertEqual(MacThumbnailZoom.size(after: Double(MacGridMetrics.sizeRange.upperBound), steps: 1),
                       Double(MacGridMetrics.sizeRange.upperBound))
        XCTAssertEqual(MacThumbnailZoom.size(after: Double(MacGridMetrics.sizeRange.lowerBound), steps: -1),
                       Double(MacGridMetrics.sizeRange.lowerBound))
    }

    func testEveryGroupHasEntries() {
        for group in ShortcutCatalog.Group.allCases {
            XCTAssertFalse(ShortcutCatalog.entries(group).isEmpty, group.rawValue)
        }
    }
}
