import SwiftUI
import CoreGraphics
import ApplicationServices

enum FilterTab: String, CaseIterable {
    case all = "All"
    case favorites = "Favorites"
    case images = "Images"
    case hidden = "Hidden"

    var titleKey: LocalizedStringKey {
        switch self {
        case .all:
            return "All"
        case .favorites:
            return "Favorites"
        case .images:
            return "Images"
        case .hidden:
            return "Hidden"
        }
    }

    /// Whether `item` is under this tab, before the search and the source filter.
    func includes(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all:
            return true
        case .favorites:
            return item.isFavorite
        case .images:
            return item.type == .image
        case .hidden:
            return item.isSensitive
        }
    }
}

struct ClipboardFilter {
    /// `sourceAppName` is what the item's source app is *shown* as, which is also the rule for
    /// matching it: typing "Slack" finds what was copied out of Slack, and an app that has since
    /// been uninstalled matches on the identifier the row prints for it because that is then the
    /// only name it has. The bundle identifier of an installed app is deliberately not matched;
    /// "com.google.Chrome" would make a search for "google" return every clip from Chrome.
    ///
    /// Injected so this stays a pure function: the real resolver is a LaunchServices lookup.
    ///
    /// `sourceBundleIdentifier` is the exact filter, and it is a different thing from the search
    /// matching above: the search is a fuzzy find over everything a row shows, this is "only the
    /// clips from that app". It is an identifier rather than a name because two apps can print the
    /// same name and the identifier is what was actually recorded.
    static func filteredItems(
        from items: [ClipboardItem],
        selectedFilter: FilterTab,
        searchText: String,
        sourceBundleIdentifier: String? = nil,
        sourceAppName: (String) -> String? = { ClipboardSourceAppCatalog.app(for: $0).name }
    ) -> [ClipboardItem] {
        var filtered = selectedFilter == .all ? items : items.filter(selectedFilter.includes)

        if let sourceBundleIdentifier {
            filtered = filtered.filter { $0.sourceBundleIdentifier == sourceBundleIdentifier }
        }

        guard !searchText.isEmpty else { return filtered }

        filtered = filtered.filter { item in
            let previewMatch = item.previewText.localizedCaseInsensitiveContains(searchText)
            let fullTextMatch = item.fullText.localizedCaseInsensitiveContains(searchText)
            let noteMatch = item.note?.localizedCaseInsensitiveContains(searchText) ?? false
            let sourceMatch = item.sourceBundleIdentifier
                .flatMap { sourceAppName($0) }?
                .localizedCaseInsensitiveContains(searchText) ?? false
            return previewMatch || fullTextMatch || noteMatch || sourceMatch
        }

        // Sort by score descending, keeping the original (recency) order for equal
        // scores. Swift's sorted(by:) is not guaranteed stable, so we use the original
        // index as an explicit tiebreaker to avoid items reshuffling on every recompute.
        return filtered.enumerated().sorted { lhs, rhs in
            let score1 = (lhs.element.isFavorite ? 2 : 0) + ((lhs.element.note?.isEmpty == false) ? 1 : 0)
            let score2 = (rhs.element.isFavorite ? 2 : 0) + ((rhs.element.note?.isEmpty == false) ? 1 : 0)
            if score1 != score2 { return score1 > score2 }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }
}
