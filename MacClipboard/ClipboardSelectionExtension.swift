import SwiftUI
import CoreGraphics
import ApplicationServices

/// Growing a multi-selection from the keyboard, with ⌘ or ⇧ held on an arrow key.
///
/// The set the popover keeps is free-form: ⌘-click toggles any row, in any order, and nothing
/// records which rows went in together. An arrow key cannot work off that alone, because reversing
/// direction has to give back exactly the rows the presses before it took, and a set with no anchor
/// cannot say which those were. So a run of extends is a range between an anchor and the cursor,
/// recomputed on every press, unioned with whatever was already selected when the run began.
///
/// Both modifiers extend: ⌘ because ⌘-click is this app's own multi-select gesture and the hand is
/// already there, ⇧ because it is what every other list on the Mac uses.
struct ClipboardSelectionExtension {
    /// Where the current run started. Held by id rather than by index: a capture arriving while the
    /// popover is open pushes a row in at the top and shifts every index below it, and the anchor
    /// has to keep meaning the row the user started from.
    struct Anchor: Equatable {
        let itemId: UUID
        /// What was selected when the run began, so ⌘-clicks made beforehand are not swept away by
        /// a range that happens to pass over them and then retreat.
        let base: Set<UUID>
    }

    struct Result: Equatable {
        let index: Int
        let selectedIds: Set<UUID>
        let anchor: Anchor
    }

    /// `delta` is -1 for up and +1 for down.
    ///
    /// Returns nil at either end of the list, so the key changes nothing rather than redrawing the
    /// same selection: pressing ⇧↑ on the first row should not quietly select it.
    static func extending(
        from currentIndex: Int,
        by delta: Int,
        in items: [ClipboardItem],
        selectedIds: Set<UUID>,
        anchor: Anchor?
    ) -> Result? {
        guard !items.isEmpty else { return nil }

        let cursor = min(max(currentIndex, 0), items.count - 1)
        let next = cursor + delta
        guard items.indices.contains(next) else { return nil }

        // An anchor whose row has been filtered away or deleted starts the run again from the
        // cursor, which is the one place on screen the user can see it starting from.
        let resolved: (index: Int, base: Set<UUID>) = anchor
            .flatMap { candidate in
                items.firstIndex(where: { $0.id == candidate.itemId })
                    .map { (index: $0, base: candidate.base) }
            }
            ?? (index: cursor, base: selectedIds)

        let range = min(resolved.index, next)...max(resolved.index, next)

        return Result(
            index: next,
            selectedIds: resolved.base.union(items[range].map(\.id)),
            anchor: Anchor(itemId: items[resolved.index].id, base: resolved.base)
        )
    }
}
