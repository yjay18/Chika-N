import SwiftUI

struct SiteView: View {
    @EnvironmentObject private var store: StoreModel
    let addon: InstalledAddon
    let back: () -> Void

    @State private var query = ""
    @State private var shelves: [StoreShelf] = []
    @State private var shelvesReady = false
    @State private var shelfPage: StoreShelf?
    @State private var selection: StoreSeries?

    var body: some View {
        ZStack {
            catalogue
                .opacity(shelfPage == nil && selection == nil ? 1 : 0)
                .allowsHitTesting(shelfPage == nil && selection == nil)
                .accessibilityHidden(shelfPage != nil || selection != nil)
            if let shelfPage {
                page(shelfPage)
                    .id(shelfPage.id)
                    .opacity(selection == nil ? 1 : 0)
                    .allowsHitTesting(selection == nil)
                    .accessibilityHidden(selection != nil)
            }
            if let selection {
                SeriesView(series: selection, site: addon.id) { self.selection = nil }
                    .id(selection.id)
            }
        }
        .task(id: store.siteRevision) { updateShelves() }
    }

    private var catalogue: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                backButton("Back to store", action: back)
                SiteHeading(addon: addon)
                BrowseSearch(prompt: "Search \(addon.entry.name)", identifier: "siteSearch", text: $query)
                    .frame(maxWidth: 420)
                if !search.isEmpty {
                    SiteResults(addon: addon, query: search, open: open).id(search)
                } else if !shelvesReady || (shelves.isEmpty && store.loading) {
                    ProgressView()
                } else if shelves.isEmpty {
                    SiteResults(addon: addon, identifierPrefix: "card-row:0", open: open)
                } else {
                    ForEach(shelves) { shelf in
                        StoreShelfSection(shelf: shelf, open: open) { shelfPage = shelf }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
    }

    private func page(_ shelf: StoreShelf) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                backButton("Back to \(addon.entry.name)") { shelfPage = nil }
                Text(shelf.title.uppercased()).font(.anton(34)).accessibilityAddTraits(.isHeader)
                if let listing = shelf.listing {
                    SiteResults(addon: addon, listing: listing, identifierPrefix: "card-\(shelf.id)", open: open)
                } else {
                    StoreGrid(items: shelf.items, identifierPrefix: "card-\(shelf.id)", open: open)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
    }

    private func backButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(label, systemImage: "chevron.left") }
            .buttonStyle(.plain)
    }

    private func updateShelves() {
        shelves = store.site(addon)
        shelvesReady = true
    }

    private func open(_ series: StoreSeries) {
        selection = series
    }
}
