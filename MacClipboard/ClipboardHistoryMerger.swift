import Foundation
import AppKit
import CryptoKit

struct ClipboardHistoryInsertionResult {
    let history: [ClipboardItem]
    let removedItemIDs: Set<UUID>
    let shouldPersistInsertedItem: Bool
}

struct ClipboardHistoryMerger {
    static func inserting(_ item: ClipboardItem, into history: [ClipboardItem]) -> ClipboardHistoryInsertionResult {
        var itemToInsert = item
        let isLargeContent = item.type == .image ||
            (item.type == .text && ((item.content as? String)?.count ?? 0) >= 10_000)
        let itemsToCheck = isLargeContent ? Array(history.prefix(10)) : history

        var updatedHistory = history
        var removedItemIDs: Set<UUID> = []

        if let matchIndex = itemsToCheck.firstIndex(where: { $0.contentEquals(item) }),
           let actualIndex = history.firstIndex(where: { $0.id == itemsToCheck[matchIndex].id }) {
            // Already at the top, so there is nothing to move and nothing to write: re-copying the
            // clip that is already the most recent one must not add a second row.
            //
            // Formatting is the exception, and it is the only part of a text clip that can differ
            // while `contentEquals` still calls the two the same clip. Copying a sentence out of
            // Word and then the same sentence out of Terminal would otherwise leave the item
            // pasting as rich text, which is not what the user last copied. Falling through
            // replaces the row instead, which is what a match anywhere else in the history does.
            // Both flavours are compared: the same words copied from Chrome and then from Word are
            // the same clip with different formatting, and either one changing has to get through.
            //
            // The source app is compared for exactly the same reason. Copying the same sentence out
            // of Slack after copying it out of Mail is the user's most recent copy having come from
            // Slack, and a row that kept saying Mail would be recording something that did not
            // happen. `copyToClipboard` adopts the pasteboard's change count, so MacClipboard's own
            // writes never come back through here and cannot make an item claim it came from us.
            if actualIndex == 0
                && history[0].rtfData == item.rtfData
                && history[0].htmlData == item.htmlData
                && history[0].sourceBundleIdentifier == item.sourceBundleIdentifier {
                return ClipboardHistoryInsertionResult(history: history, removedItemIDs: [], shouldPersistInsertedItem: false)
            }

            let existingItem = history[actualIndex]
            itemToInsert.isFavorite = existingItem.isFavorite
            itemToInsert.isSensitive = existingItem.isSensitive
            itemToInsert.isAutoSensitive = existingItem.isAutoSensitive || itemToInsert.isAutoSensitive
            itemToInsert.isPasswordLike = existingItem.isPasswordLike || itemToInsert.isPasswordLike
            itemToInsert.isManuallyUnsensitive = existingItem.isManuallyUnsensitive
            itemToInsert.note = existingItem.note
            itemToInsert.associatedText = itemToInsert.associatedText ?? existingItem.associatedText
            // `rtfData`, `htmlData` and `sourceBundleIdentifier` are deliberately *not* inherited,
            // unlike everything above them. The others are decisions the user made about this clip
            // and a re-copy must not undo them; formatting and the source app are properties of the
            // copy itself. Falling back to the old item's flavours would paste styling the user's
            // most recent copy did not have, and would keep the row's formatting marker up after
            // they deliberately re-copied the same text plain; falling back to its source would say
            // the clip came from an app the user has not copied out of since.

            removedItemIDs.insert(existingItem.id)
            updatedHistory.remove(at: actualIndex)
        }

        updatedHistory.insert(itemToInsert, at: 0)
        return ClipboardHistoryInsertionResult(history: updatedHistory, removedItemIDs: removedItemIDs, shouldPersistInsertedItem: true)
    }
}
