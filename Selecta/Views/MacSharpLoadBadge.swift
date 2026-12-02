import SwiftUI

/// Load state of the sharp image for the photo on screen.
enum SharpLoadState: Equatable {
    case idle
    /// Loading; `progress` is 0...1 while an iCloud download reports it, nil while decoding.
    case loading(progress: Double?)
    /// The original could not be fetched (offline); a preview is shown.
    case unavailable
}

/// Small unobtrusive indicator, pinned bottom-right of the photo. It is an
/// overlay with a fixed frame, so appearing or disappearing never shifts layout.
struct MacSharpLoadBadge: View {
    let state: SharpLoadState

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            Group {
                switch state {
                case .idle:
                    EmptyView()
                case .loading(let progress):
                    HStack(spacing: 6) {
                        ZStack {
                            Circle().stroke(.white.opacity(0.25), lineWidth: 2)
                            if let progress {
                                Circle().trim(from: 0, to: max(0.02, progress))
                                    .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            } else {
                                ProgressView().controlSize(.mini).tint(.white)
                            }
                        }
                        .frame(width: 16, height: 16)
                        if let progress {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                case .unavailable:
                    Label("Original not available offline. Showing preview.", systemImage: "icloud.slash")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.black.opacity(state == .idle ? 0 : 0.55), in: Capsule())
            .opacity(state == .idle ? 0 : 1)
            .padding(12)
        }
        .allowsHitTesting(false)
    }
}
