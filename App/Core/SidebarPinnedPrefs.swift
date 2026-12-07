import Foundation

/// What the top of the sidebar holds: the optional search field, and which of
/// Uncoil's pages are pinned there as tiles, in what order.
///
/// Stored, because both are choices. The search field is off until asked for
/// — ⌘K already opens the palette from anywhere — and the tiles are the
/// user's to arrange: a page added in a later version arrives unpinned rather
/// than reshuffling a grid someone has already set up.
struct SidebarPinnedPrefs: Codable, Equatable {
    /// A page that can be pinned. A new page is a new case.
    enum Page: String, Codable, CaseIterable, Identifiable {
        case economics
        case extensions

        var id: String { rawValue }

        var title: String {
            switch self {
            case .economics: String(localized: "Economics")
            case .extensions: String(localized: "Extensions")
            }
        }

        /// Tabler glyph.
        var iconName: String {
            switch self {
            case .economics: "chart-pie"
            case .extensions: "puzzle"
            }
        }
    }

    var showsSearch: Bool = false
    /// Ordered, left to right then top to bottom. May be empty: the grid is
    /// then simply not drawn.
    var pages: [Page] = Self.defaultPages

    static let defaultPages: [Page] = [.economics, .extensions]
    static let `default` = SidebarPinnedPrefs()

    init(showsSearch: Bool = false, pages: [Page] = Self.defaultPages) {
        self.showsSearch = showsSearch
        self.pages = pages
    }

    /// Lenient: a page this build does not know — one added by a newer
    /// version — is skipped rather than failing the whole settings field.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showsSearch = try container.decodeIfPresent(Bool.self, forKey: .showsSearch) ?? false
        if let raw = try container.decodeIfPresent([String].self, forKey: .pages) {
            var seen = Set<Page>()
            pages = raw.compactMap(Page.init(rawValue:)).filter { seen.insert($0).inserted }
        } else {
            pages = Self.defaultPages
        }
    }

    private enum CodingKeys: String, CodingKey {
        case showsSearch
        case pages
    }

    /// Pages not pinned, in declaration order — what "Add" offers.
    var unpinned: [Page] { Page.allCases.filter { !pages.contains($0) } }

    func removing(_ page: Page) -> SidebarPinnedPrefs {
        var copy = self
        copy.pages.removeAll { $0 == page }
        return copy
    }

    func adding(_ page: Page) -> SidebarPinnedPrefs {
        guard !pages.contains(page) else { return self }
        var copy = self
        copy.pages.append(page)
        return copy
    }

    /// Moves `page` to `index` — where the dragged tile was dropped.
    func moving(_ page: Page, to index: Int) -> SidebarPinnedPrefs {
        guard let from = pages.firstIndex(of: page) else { return self }
        var copy = self
        copy.pages.remove(at: from)
        copy.pages.insert(page, at: min(max(0, index), copy.pages.count))
        return copy
    }
}
