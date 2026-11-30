import SwiftUI
import AppKit

/// The full "Details" panel shown beside the photo in the loupe: every
/// metadata field Selecta can read, not just the compact overlay's subset.
/// Mac port of iOS' InfoSheet. For a Photos-library asset it downloads the
/// original bytes to read real EXIF (the overlay avoids that; opening this
/// panel is an explicit request, so it's worth the wait) and falls back to
/// PhotoKit's own location when the EXIF has none.
struct MacInfoPanel: View {
    let item: CardItem
    var onClose: () -> Void

    @State private var meta: ImageMeta?
    @State private var isLoading = true
    @State private var loadFailed = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.hairline.frame(height: 1)
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reading metadata…")
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        shotSection
                        locationSection
                        cameraSection
                        storageSection
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .leading) { Theme.hairline.frame(width: 1) }
        .task(id: item.id) { await load() }
    }

    private var header: some View {
        HStack {
            Text("Details")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Details")
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    // MARK: Sections

    private var shotSection: some View {
        section("Shot") {
            // Photos-library assets carry an opaque UUID-prefix base name —
            // meaningless to users, so it is not shown.
            if item.assetLocalID == nil {
                row("Filename", item.baseName)
            }
            row("Type", item.badge)
            if let size = meta?.pixelSize {
                row("Dimensions", String(Int(size.width)) + " × " + String(Int(size.height)) + " px")
            }
            if let secs = meta?.durationSeconds, secs > 0 {
                row("Duration", String(format: "%d:%02d", Int(secs) / 60, Int(secs) % 60))
            }
            if let date = meta?.captureDate {
                row("Captured", LoupeDate.dateTimeSeconds(date))
            }
            row("File date", LoupeDate.dateTimeSeconds(item.fileDate))
            if let cs = meta?.colorSpace {
                row("Color space", cs)
            }
            if let o = meta?.orientation, o != 1 {
                row("Orientation", "\(o)")
            }
        }
    }

    @ViewBuilder
    private var locationSection: some View {
        if let point = meta?.coordinate {
            section("Location") {
                // Map, pin, coordinates and "Open in Maps" in one.
                MacLocationMiniMap(point: point)
            }
        }
    }

    @ViewBuilder
    private var cameraSection: some View {
        if hasCameraInfo {
            section("Camera") {
                if let camera = cameraText { row("Camera", camera) }
                if let lens = meta?.lensModel { row("Lens", lens) }
                if let f = meta?.fNumber { row("Aperture", LoupeFormat.aperture(f)) }
                if let t = meta?.exposureSeconds { row("Shutter", LoupeFormat.shutter(t)) }
                if let iso = meta?.iso { row("ISO", "\(iso)") }
                if let mm = meta?.focalLength35mm { row("Focal length", "\(mm) mm") }
                if let bias = meta?.exposureBias, bias != 0 {
                    row("Exposure bias", String(format: "%+.1f EV", bias))
                }
            }
        } else if loadFailed {
            section("Camera") {
                Text("Couldn't read full camera metadata. The original may be unavailable right now.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var storageSection: some View {
        section(item.assetLocalID == nil ? "Files" : "Storage") {
            if item.assetLocalID != nil {
                row("Source", "Photos library")
            } else {
                if let raw = item.rawURL { fileRow(url: raw, size: item.rawSize) }
                if let jpeg = item.jpegURL { fileRow(url: jpeg, size: item.jpegSize) }
                if let video = item.videoURL { fileRow(url: video, size: 0) }
            }
        }
    }

    // MARK: Building blocks

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textTertiary)
                .textCase(.uppercase)
            content()
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 92, alignment: .leading)
            Text(value)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func fileRow(url: URL, size: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(url.lastPathComponent)
                    .font(.callout.weight(.medium).monospaced())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Text(url.deletingLastPathComponent().path)
                .font(.caption2.monospaced())
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    private var hasCameraInfo: Bool {
        guard let meta else { return false }
        return meta.cameraModel != nil || meta.lensModel != nil || meta.fNumber != nil
            || meta.exposureSeconds != nil || meta.iso != nil || meta.focalLength35mm != nil
    }

    private var cameraText: String? {
        guard let model = meta?.cameraModel else { return nil }
        if let make = meta?.cameraMake, !model.localizedCaseInsensitiveContains(make) {
            return "\(make) \(model)"
        }
        return model
    }

    static func openInMaps(_ point: GeoPoint) {
        let ll = String(format: "%.6f,%.6f", point.latitude, point.longitude)
        if let url = URL(string: "https://maps.apple.com/?ll=\(ll)&q=\(ll)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Loading

    private func load() async {
        isLoading = true
        loadFailed = false
        meta = nil
        let item = item
        if let assetID = item.assetLocalID {
            var combined = ImageMeta()
            if let info = await PhotoLibrarySource.shared.basicInfo(assetID: assetID) {
                combined.pixelSize = info.pixelSize
                combined.captureDate = info.creationDate
                combined.durationSeconds = info.durationSeconds
            }
            combined.cameraModel = item.camera
            if item.kind != .video, let data = await PhotoLibrarySource.shared.imageData(assetID: assetID) {
                var full = ThumbnailStore.assetMeta(from: data)
                if full.pixelSize == nil { full.pixelSize = combined.pixelSize }
                if full.captureDate == nil { full.captureDate = combined.captureDate }
                if full.cameraModel == nil { full.cameraModel = combined.cameraModel }
                combined = full
            } else if item.kind != .video {
                loadFailed = true
            }
            // PhotoKit's own location works even when the original (and so
            // its EXIF) can't be read, and covers videos too.
            if combined.coordinate == nil {
                combined.coordinate = await Task.detached(priority: .userInitiated) {
                    PhotoLibrarySource.shared.coordinates(for: [assetID])[assetID]
                }.value
            }
            guard !Task.isCancelled else { return }
            meta = combined
        } else if let url = item.videoURL ?? item.previewURL {
            let read = await ThumbnailStore.metadata(for: url)
            guard !Task.isCancelled else { return }
            meta = read
        }
        isLoading = false
    }
}

/// Numeric dates for the photo view ("10.09.26"), never a spelled-out month.
/// Same formats as iOS' LoupeDate.
enum LoupeDate {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let dayFormatter = formatter("dd.MM.yy")
    private static let dateTimeFormatter = formatter("dd.MM.yy HH:mm")
    private static let dateTimeSecondsFormatter = formatter("dd.MM.yy HH:mm:ss")

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    static func dateTime(_ date: Date) -> String { dateTimeFormatter.string(from: date) }
    static func dateTimeSeconds(_ date: Date) -> String { dateTimeSecondsFormatter.string(from: date) }
}

/// Camera-setting formatting shared by the loupe overlay and Details panel.
enum LoupeFormat {
    static func aperture(_ f: Double) -> String {
        f == f.rounded() ? "ƒ/\(Int(f))" : String(format: "ƒ/%.1f", f)
    }

    static func shutter(_ t: Double) -> String {
        if t < 1 { return "1/\(Int((1 / t).rounded())) s" }
        if t == t.rounded() { return "\(Int(t)) s" }
        return String(format: "%.1f s", t)
    }

    /// "4032×3024" — String(Int(...)) on purpose: no locale grouping.
    static func resolution(_ size: CGSize) -> String {
        String(Int(size.width)) + "×" + String(Int(size.height))
    }
}
