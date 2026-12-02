import Foundation

/// Pure rules of the posting-order preview, kept apart from the views so
/// they can be tested: where the preview starts and how a photo moves.
enum MacPreviewLogic {
    /// The photo the preview starts at: the most recently clicked selected
    /// photo that is numbered. Nil (→ start at 1) when none is.
    static func startID(orderedSelection: [String], numberedIDs: [String]) -> String? {
        let numbered = Set(numberedIDs)
        return orderedSelection.last { numbered.contains($0) }
    }

    /// The photo the preview starts at: the current photo (keyboard cursor)
    /// when it is numbered, else nil (→ start at 1).
    static func startID(cursor: String?, numberedIDs: [String]) -> String? {
        guard let cursor, numberedIDs.contains(cursor) else { return nil }
        return cursor
    }

    /// Index in `ids` to show first; 0 when `id` is nil or not numbered.
    static func startIndex(ids: [String], currentID: String?) -> Int {
        guard let currentID, let index = ids.firstIndex(of: currentID) else { return 0 }
        return index
    }

    /// `ids` after moving `id` by `delta` places (-1 earlier, +1 later), or
    /// nil when it can't move (unknown id, already at that end).
    static func moved(_ ids: [String], id: String, by delta: Int) -> [String]? {
        guard let from = ids.firstIndex(of: id) else { return nil }
        let to = from + delta
        guard ids.indices.contains(to) else { return nil }
        return moved(ids, id: id, to: to)
    }

    /// `ids` after moving `id` so it ends up at index `to` (the place of the
    /// tile it was dropped on), or nil when nothing changes.
    static func moved(_ ids: [String], id: String, to: Int) -> [String]? {
        guard let from = ids.firstIndex(of: id) else { return nil }
        let target = max(0, min(ids.count - 1, to))
        guard target != from else { return nil }
        var result = ids
        result.remove(at: from)
        result.insert(id, at: target)
        return result
    }

    /// Neighbours worth decoding ahead of time: previous, next, and the one
    /// after, within range.
    static func prefetchIndices(current: Int, count: Int) -> [Int] {
        [current - 1, current + 1, current + 2].filter { $0 >= 0 && $0 < count && $0 != current }
    }

    /// Whether the side panel has room: it needs `minContent` for the photos
    /// next to it.
    static func panelFits(totalWidth: CGFloat, panelWidth: CGFloat, minContent: CGFloat = 520) -> Bool {
        totalWidth - panelWidth >= minContent
    }

    /// Panel width kept inside its range and what the window can spare.
    static func clampedPanelWidth(_ width: CGFloat, totalWidth: CGFloat, minContent: CGFloat = 520) -> CGFloat {
        let upper = max(220, min(520, totalWidth - minContent))
        return max(220, min(upper, width))
    }
}
