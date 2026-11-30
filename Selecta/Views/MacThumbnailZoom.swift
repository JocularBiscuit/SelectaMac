import SwiftUI
import AppKit

/// Thumbnail zoom from the keyboard (View ▸ Larger / Smaller Thumbnails).
/// Writes the same setting as Settings → Viewing and the trackpad pinch.
enum MacThumbnailZoom {
    /// Keypad + and - sit in the same place on every layout.
    private static let keypadPlus: UInt16 = 69
    private static let keypadMinus: UInt16 = 78

    /// +1 (larger) / -1 (smaller) for a zoom key, nil for anything else.
    /// Matched by the typed character, not the key position, so ⌘+ works
    /// on German (+ is its own key) and ⌘= / ⇧⌘= on US. ⇧ is allowed
    /// (US needs it for "+"), ⌥ and ⌃ are not.
    static func steps(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Int? {
        let mods = modifiers.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command), mods.isDisjoint(with: [.option, .control]) else { return nil }
        if keyCode == keypadPlus { return 1 }
        if keyCode == keypadMinus { return -1 }
        switch characters {
        case "+", "=": return 1
        case "-": return -1
        default: return nil
        }
    }

    /// Size after `steps` zoom steps, clamped and snapped like the slider.
    static func size(after current: Double, steps: Int) -> Double {
        Double(MacGridMetrics.clampedSize(CGFloat(current) + CGFloat(steps) * MacGridMetrics.sizeStep))
    }

    /// Applies `steps` to the stored thumbnail size (the grid's
    /// `@AppStorage` follows).
    static func zoom(_ steps: Int, defaults: UserDefaults = .standard) {
        let current = defaults.object(forKey: SettingsKeys.thumbSize) as? Double ?? Double(MacGridMetrics.defaultSize)
        let next = size(after: current, steps: steps)
        guard next != current else { return }
        defaults.set(next, forKey: SettingsKeys.thumbSize)
    }
}

/// Catches ⌘+ / ⌘= / ⌘- for the grid before the menu bar does. A menu key
/// equivalent "+" alone misses ⌘= on US, and SwiftUI's `onKeyPress` does
/// not reliably see ⌘ combinations, so a local key monitor matches by
/// character (see `MacThumbnailZoom.steps`). Active only while its window
/// is key, nothing covers the grid, and no text field or sheet has focus.
struct MacThumbnailZoomKeyMonitor: NSViewRepresentable {
    var isEnabled: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.view = view
        context.coordinator.isEnabled = isEnabled
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var isEnabled = true
        private var monitor: Any?

        func start() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handle(event) ? nil : event }
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard isEnabled, let window = view?.window, event.window === window, window.isKeyWindow,
                  !CommandGate.isEditingText, !CommandGate.isSheetInFront,
                  let steps = MacThumbnailZoom.steps(characters: event.charactersIgnoringModifiers,
                                                     keyCode: event.keyCode,
                                                     modifiers: event.modifierFlags) else { return false }
            MacThumbnailZoom.zoom(steps)
            return true
        }
    }
}
