import SwiftUI
import AppKit

// MARK: - State machine (pure, no NSEvent, unit-tested)

/// "Hold ⌥ to show shortcut hints": the logic without timers or events.
///
/// - ⌥ pressed alone arms a delay; when it elapses the hints show.
/// - Releasing ⌥ hides them at once.
/// - Any other modifier, key or click while ⌥ is down cancels until ⌥ is
///   released, so ⌥-combos (⌥⌘N) and ⌥-drag never flash hints, not even
///   when the other modifier is let go before ⌥.
struct ShortcutHintMachine: Equatable {
    enum Phase: Equatable {
        /// ⌥ is up.
        case idle
        /// ⌥ is down alone; hints show when delay `token` elapses.
        case armed(token: Int)
        case showing
        /// ⌥ is down but used for something else: no hints until released.
        case cancelled
    }

    /// The modifiers that matter. Caps Lock and Fn don't cancel.
    static let relevantModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command]

    private(set) var phase: Phase = .idle
    private var nextToken = 0

    var isShowing: Bool { phase == .showing }

    /// The held modifiers changed. Returns a delay token to schedule, if any.
    @discardableResult
    mutating func modifiersChanged(_ flags: NSEvent.ModifierFlags) -> Int? {
        let held = flags.intersection(Self.relevantModifiers)
        if !held.contains(.option) {
            phase = .idle
            return nil
        }
        if held != .option {
            phase = .cancelled
            return nil
        }
        // ⌥ alone: arm only from idle (a cancelled press stays cancelled).
        guard phase == .idle else { return nil }
        nextToken += 1
        phase = .armed(token: nextToken)
        return nextToken
    }

    /// A key or mouse button went down.
    mutating func otherInput() {
        if phase != .idle { phase = .cancelled }
    }

    /// The delay scheduled for `token` elapsed.
    mutating func delayElapsed(token: Int) {
        if phase == .armed(token: token) { phase = .showing }
    }

    /// The app or window stopped being active.
    mutating func deactivated() {
        phase = .idle
    }
}

// MARK: - Live state (NSEvent monitor + timer)

/// Whether shortcut hints are on screen right now. One instance for the
/// whole app (`shared`), so every window and sheet shows them together.
@MainActor
@Observable
final class ShortcutHintState {
    static let shared = ShortcutHintState()
    /// How long ⌥ must be held alone before the hints appear.
    nonisolated static let delay: TimeInterval = 0.4

    typealias Scheduler = (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Void

    private(set) var isShowing = false

    @ObservationIgnored private var machine = ShortcutHintMachine()
    @ObservationIgnored private let delay: TimeInterval
    @ObservationIgnored private let schedule: Scheduler
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?

    init(delay: TimeInterval = ShortcutHintState.delay, scheduler: Scheduler? = nil) {
        self.delay = delay
        self.schedule = scheduler ?? { delay, action in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { action() } }
        }
    }

    // MARK: Inputs (also called by tests)

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        if let token = machine.modifiersChanged(flags) {
            schedule(delay) { [weak self] in
                guard let self else { return }
                self.machine.delayElapsed(token: token)
                self.sync()
            }
        }
        sync()
    }

    func otherInput() {
        machine.otherInput()
        sync()
    }

    func deactivated() {
        machine.deactivated()
        sync()
    }

    private func sync() {
        let showing = machine.isShowing
        if isShowing != showing { isShowing = showing }
    }

    // MARK: Event monitor

    /// Starts watching ⌥ (idempotent). Local monitors only see events while
    /// the app is active; resigning active hides the hints.
    func start() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .flagsChanged, .keyDown,
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .flagsChanged {
                    if NSApp.isActive {
                        self.modifiersChanged(event.modifierFlags)
                    } else {
                        self.deactivated()
                    }
                } else {
                    self.otherInput()
                }
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deactivated() }
        }
    }
}

// MARK: - Keycap view and modifier

/// The small keycap drawn over a control while ⌥ is held.
struct ShortcutKeycap: View {
    let keys: String
    /// Optional caption for hints that float free of a control ("Zoom").
    var title: String?

    var body: some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.keycapText)
            if let title {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.keycapCaption)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(Theme.keycapFill, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.keycapStroke, lineWidth: 1))
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Overlays a keycap at `alignment` while hints are showing. Overlay only:
/// the control never resizes or moves, and clicks pass through.
private struct ShortcutHintModifier: ViewModifier {
    let keys: String
    var title: String?
    let alignment: Alignment
    /// How far the keycap hangs past the control's edge.
    let outset: CGFloat

    func body(content: Content) -> some View {
        content.overlay(alignment: alignment) {
            if ShortcutHintState.shared.isShowing, !keys.isEmpty {
                ShortcutKeycap(keys: keys, title: title)
                    .offset(offset)
            }
        }
        .transaction { $0.animation = nil }
    }

    private var offset: CGSize {
        var x: CGFloat = 0
        var y: CGFloat = 0
        switch alignment.horizontal {
        case .leading: x = -outset
        case .trailing: x = outset
        default: break
        }
        switch alignment.vertical {
        case .top: y = -outset
        case .bottom: y = outset
        default: break
        }
        return CGSize(width: x, height: y)
    }
}

extension View {
    /// Shows the entry's keys on this control while ⌥ is held. The text
    /// always comes from `ShortcutCatalog`, never typed at the call site.
    func shortcutHint(
        _ entry: ShortcutEntry?,
        alignment: Alignment = .topTrailing,
        outset: CGFloat = 5,
        showsTitle: Bool = false
    ) -> some View {
        modifier(ShortcutHintModifier(
            keys: entry?.keys ?? "",
            title: showsTitle ? entry?.title : nil,
            alignment: alignment,
            outset: outset
        ))
    }
}

/// A free-standing hint with its caption ("Z  Zoom Fit / 100%"), for keys
/// that have no button of their own. Draws nothing unless ⌥ is held.
struct ShortcutHintLabel: View {
    let entry: ShortcutEntry

    var body: some View {
        if ShortcutHintState.shared.isShowing {
            ShortcutKeycap(keys: entry.keys, title: entry.title)
        }
    }
}
