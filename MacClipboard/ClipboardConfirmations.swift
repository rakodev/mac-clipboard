import SwiftUI
import CoreGraphics
import ApplicationServices

struct ClipboardDeletionConfirmationContent {
    static func deleteTitle(selectedCount: Int) -> String {
        selectedCount == 0 ? "Delete Items" : "Delete Selected Items?"
    }

    static func deleteMessage(selectedCount: Int) -> String {
        if selectedCount == 0 {
            return "Choose to delete the currently previewed item or clear all history."
        }

        return "This will permanently delete \(selectedCount) selected item\(selectedCount == 1 ? "" : "s"). This action cannot be undone."
    }

    static func selectedDeleteButtonTitle(selectedCount: Int) -> String {
        "Delete \(selectedCount) Item\(selectedCount == 1 ? "" : "s")"
    }

    static func deleteAllChoiceTitle(itemCount: Int) -> String {
        "Delete All \(itemCount) Items..."
    }

    static func deleteAllTitle(itemCount: Int) -> String {
        "Delete All \(itemCount) Items?"
    }

    static func deleteAllMessage(itemCount: Int) -> String {
        "Are you sure? This will permanently delete \(itemCount) item\(itemCount == 1 ? "" : "s") from your clipboard history. Favorites are kept, so unstar anything you also want removed. This action cannot be undone."
    }
}

struct ClipboardMergedCopyContent {
    /// The context menu entry, which is the one place the action can describe itself *before* it
    /// runs. So it carries all three things a user needs to predict the result: how many items,
    /// which order, and how many of the ones they picked are being left out.
    ///
    /// With nothing mergeable it stays visible and says how to make a selection instead of
    /// disappearing. A ⌘-click on a second row is not a gesture anyone finds by accident, and a
    /// greyed entry that explains itself is the cheapest place in a menu bar app to teach it.
    static func actionTitle(for plan: ClipboardMergedCopy.Plan?) -> String {
        guard let plan else { return "Copy Merged (⌘-Click Two or More Text Items)" }

        let base = "Copy \(plan.mergedCount) Merged, Top to Bottom"
        guard plan.skippedCount > 0 else { return base }
        return "\(base) (\(plan.skippedCount) Skipped)"
    }
}

struct ClipboardTextSplitContent {
    /// The context menu entry. Like Copy Merged's it states the count before the action runs, and
    /// with nothing to split it says what would make it available rather than disappearing.
    ///
    /// It names the *selected* item because a right click does not move the cursor, so the row under
    /// the pointer and the row this would take are not always the same one.
    static func actionTitle(for plan: ClipboardTextSplit.Plan?) -> String {
        guard let plan else { return "Split into Lines (Select a Multi-Line Text Item)" }
        return "Split Selected Item into \(plan.pieceCount) Items"
    }

    static func confirmationTitle(pieceCount: Int) -> String {
        "Split into \(pieceCount) Items?"
    }

    /// The one action in the popover that multiplies rows, so the confirmation says what that costs
    /// rather than only how many there are. The history limit is named only when the split would
    /// actually reach it: an accurate warning that does not apply is how a confirmation stops being
    /// read at all.
    static func confirmationMessage(pieceCount: Int, historyLimit: Int) -> String {
        var message = "This adds \(pieceCount) items to your history, one per line, and leaves the original item as it is."
        if pieceCount >= historyLimit {
            message += " Your history keeps \(historyLimit) items, so the oldest non-favorites will be pushed out."
        }
        return message
    }

    static func confirmButtonTitle(pieceCount: Int) -> String {
        "Split into \(pieceCount) Items"
    }
}

private struct ClipboardDeletionConfirmationModifier: ViewModifier {
    let selectedItem: ClipboardItem?
    @Binding var selectedItemIds: Set<UUID>
    let itemCount: Int
    @Binding var showDeleteConfirmation: Bool
    @Binding var showDeleteAllConfirmation: Bool
    let onDeleteCurrent: (ClipboardItem) -> Void
    let onDeleteSelected: (Set<UUID>) -> Void
    let onDeleteAll: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                ClipboardDeletionConfirmationContent.deleteTitle(selectedCount: selectedItemIds.count),
                isPresented: $showDeleteConfirmation
            ) {
                if selectedItemIds.isEmpty {
                    Button("Cancel", role: .cancel) { }
                    if let selectedItem {
                        Button("Delete Current Item", role: .destructive) {
                            onDeleteCurrent(selectedItem)
                        }
                    }
                    Button(ClipboardDeletionConfirmationContent.deleteAllChoiceTitle(itemCount: itemCount)) {
                        showDeleteAllConfirmation = true
                    }
                } else {
                    Button("Cancel", role: .cancel) { }
                    Button(ClipboardDeletionConfirmationContent.selectedDeleteButtonTitle(selectedCount: selectedItemIds.count), role: .destructive) {
                        // The anchor is dropped by `onDeleteSelected`: this modifier holds the set
                        // and nothing else about the selection.
                        onDeleteSelected(selectedItemIds)
                        selectedItemIds.removeAll()
                    }
                }
            } message: {
                Text(ClipboardDeletionConfirmationContent.deleteMessage(selectedCount: selectedItemIds.count))
            }
            .alert(
                ClipboardDeletionConfirmationContent.deleteAllTitle(itemCount: itemCount),
                isPresented: $showDeleteAllConfirmation
            ) {
                Button("Cancel", role: .cancel) { }
                Button("Yes, Delete All", role: .destructive) {
                    onDeleteAll()
                }
            } message: {
                Text(ClipboardDeletionConfirmationContent.deleteAllMessage(itemCount: itemCount))
            }
    }
}

extension View {
    func clipboardDeletionConfirmation(
        selectedItem: ClipboardItem?,
        selectedItemIds: Binding<Set<UUID>>,
        itemCount: Int,
        showDeleteConfirmation: Binding<Bool>,
        showDeleteAllConfirmation: Binding<Bool>,
        onDeleteCurrent: @escaping (ClipboardItem) -> Void,
        onDeleteSelected: @escaping (Set<UUID>) -> Void,
        onDeleteAll: @escaping () -> Void
    ) -> some View {
        modifier(
            ClipboardDeletionConfirmationModifier(
                selectedItem: selectedItem,
                selectedItemIds: selectedItemIds,
                itemCount: itemCount,
                showDeleteConfirmation: showDeleteConfirmation,
                showDeleteAllConfirmation: showDeleteAllConfirmation,
                onDeleteCurrent: onDeleteCurrent,
                onDeleteSelected: onDeleteSelected,
                onDeleteAll: onDeleteAll
            )
        )
    }
}
