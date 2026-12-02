import CoreGraphics
#if canImport(AppKit)
import AppKit
#endif

/// Pure sizing rules for sharp (view-sized) image decodes, kept free of
/// UI and PhotoKit so they can be unit-tested.
///
/// All results are in device PIXELS: a view of N points on a 2x display needs
/// 2N pixels, otherwise the image is upscaled and looks soft or pixelated.
enum ImageSizing {
    /// Decode sizes are rounded up to this step so small window or pane
    /// resizes reuse the cached image instead of re-decoding.
    static let bucketStep = 512
    static let minimumPixels = 1024

    /// Long side, in device pixels, an aspect-fit image needs to fill `view`
    /// (points) without upscaling. With unknown image dimensions the view's
    /// long side is used, which is exact for a matching aspect ratio and
    /// slightly generous otherwise.
    static func fitLongSidePixels(view: CGSize, scale: CGFloat, imagePixels: CGSize?) -> CGFloat {
        guard view.width > 0, view.height > 0, scale > 0 else { return 0 }
        guard let image = imagePixels, image.width > 0, image.height > 0 else {
            return max(view.width, view.height) * scale
        }
        let fit = min(view.width / image.width, view.height / image.height)
        return fit * max(image.width, image.height) * scale
    }

    /// Rounds up to the bucket grid (never below `minimumPixels`).
    static func bucketed(_ pixels: CGFloat) -> Int {
        let wanted = max(Int(pixels.rounded(.up)), minimumPixels)
        return ((wanted + bucketStep - 1) / bucketStep) * bucketStep
    }

    /// The long-side pixel size to decode, or nil for the full original.
    /// - `zoomed`: the user zoomed past fit (or to 100%), so every image
    ///   pixel matters and the original is requested.
    /// - A target at or above the original's size also means "full original"
    ///   (never upscale).
    static func decodeTarget(view: CGSize, scale: CGFloat, imagePixels: CGSize?, zoomed: Bool) -> Int? {
        if zoomed { return nil }
        let needed = fitLongSidePixels(view: view, scale: scale, imagePixels: imagePixels)
        guard needed > 0 else { return minimumPixels }
        let target = bucketed(needed)
        if let image = imagePixels, image.width > 0, image.height > 0,
           CGFloat(target) >= max(image.width, image.height) {
            return nil
        }
        return target
    }

    /// True when an already-decoded image (long side `have`) is sharp enough
    /// for `target` (nil = full original, which only `fullPixels` satisfies).
    static func satisfies(have: Int, target: Int?, fullPixels: Int?) -> Bool {
        guard let target else {
            guard let fullPixels else { return false }
            return have >= fullPixels
        }
        return have >= target || (fullPixels.map { have >= $0 } ?? false)
    }

    /// Backing scale of the window/screen the app is on.
    @MainActor
    static var currentScale: CGFloat {
        #if canImport(AppKit)
        return NSApp?.keyWindow?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        #else
        return 2
        #endif
    }

    /// View size to assume before layout has reported one.
    @MainActor
    static var fallbackViewSize: CGSize {
        #if canImport(AppKit)
        return NSScreen.main?.visibleFrame.size ?? CGSize(width: 1600, height: 1000)
        #else
        return CGSize(width: 1600, height: 1000)
        #endif
    }
}
