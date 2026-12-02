import SwiftUI

/// UserDefaults keys of the live preview panel.
enum MacLivePreviewKeys {
    static let isOn = "macLivePreviewOn"
    static let width = "macLivePreviewWidth"
    static let mode = "macLivePreviewMode"
    static let defaultWidth: Double = 300
}

/// Side panel next to the photos that shows the posting order as it will
/// look (Grid by default, or Story / Post) and follows every number change.
/// Clicking a photo in the project moves the panel to it.
struct MacLivePreviewPanel: View {
    let title: String
    let library: Library
    @AppStorage(MacLivePreviewKeys.mode) private var modeRaw = MacPostPreviewView.Mode.grid.rawValue
    @State private var currentID: String?

    private var mode: Binding<MacPostPreviewView.Mode> {
        Binding(
            get: { MacPostPreviewView.Mode(rawValue: modeRaw) ?? .grid },
            set: { modeRaw = $0.rawValue }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Preview", selection: mode) {
                ForEach(MacPostPreviewView.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
            MacPreviewContent(title: title, library: library, mode: mode.wrappedValue,
                              currentID: $currentID, compact: true)
        }
        .preferredColorScheme(.dark)
        // Follow the photo clicked in the project (if it is numbered).
        .onChange(of: library.orderedSelection) { _, selection in
            if let id = MacPreviewLogic.startID(orderedSelection: selection,
                                                numberedIDs: library.numberedItems.map(\.id)) {
                currentID = id
            }
        }
    }
}

/// The photos with the live preview panel on their right, split by a
/// draggable edge. The panel hides (the toggle stays) when the window is
/// too narrow to give the photos their room.
struct MacLivePreviewSplit<Content: View>: View {
    let title: String
    let library: Library
    let isOn: Bool
    @ViewBuilder let content: () -> Content

    @AppStorage(MacLivePreviewKeys.width) private var storedWidth = MacLivePreviewKeys.defaultWidth
    @State private var dragStartWidth: Double?

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let width = MacPreviewLogic.clampedPanelWidth(CGFloat(storedWidth), totalWidth: total)
            let showPanel = isOn && MacPreviewLogic.panelFits(totalWidth: total, panelWidth: width)
            HStack(spacing: 0) {
                content()
                if showPanel {
                    handle(totalWidth: total)
                    MacLivePreviewPanel(title: title, library: library)
                        .frame(width: width)
                }
            }
        }
    }

    /// Thin divider with a wider grab area; dragging left widens the panel.
    private func handle(totalWidth: CGFloat) -> some View {
        Theme.hairline
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStartWidth ?? storedWidth
                                dragStartWidth = start
                                let proposed = CGFloat(start) - value.translation.width
                                storedWidth = Double(MacPreviewLogic.clampedPanelWidth(proposed, totalWidth: totalWidth))
                            }
                            .onEnded { _ in dragStartWidth = nil }
                    )
            }
    }
}
