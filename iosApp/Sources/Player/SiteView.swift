import SwiftUI

struct SiteView: View {
    @EnvironmentObject private var store: StoreModel
    @EnvironmentObject private var settings: ChikaSettings
    let addon: InstalledAddon

    @State private var query = ""
    @State private var shelves: [StoreShelf] = []
    @State private var shelvesReady = false

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SiteHeading(addon: addon)
                BrowseSearch(prompt: "Search \(addon.entry.name)", identifier: "siteSearch", text: $query)
                if !search.isEmpty {
                    SiteResults(addon: addon, query: search).id(search)
                } else if !shelvesReady || (shelves.isEmpty && store.loading) {
                    ProgressView()
                } else if shelves.isEmpty {
                    SiteResults(addon: addon, identifierPrefix: "card-row:0")
                } else {
                    ForEach(shelves) { shelf in
                        StoreShelfSection(shelf: shelf, site: addon.id) { shelfPage(shelf) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(StoreBackdrop(ground: settings.ground))
        .toolbar(.visible, for: .navigationBar)
        .task(id: store.siteRevision) { updateShelves() }
    }

    private func updateShelves() {
        shelves = store.site(addon)
        shelvesReady = true
    }

    private func shelfPage(_ shelf: StoreShelf) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(shelf.title.uppercased()).font(.anton(34)).accessibilityAddTraits(.isHeader)
                if let listing = shelf.listing {
                    SiteResults(addon: addon, listing: listing, identifierPrefix: "card-\(shelf.id)")
                } else {
                    StoreGrid(items: shelf.items, identifierPrefix: "card-\(shelf.id)", site: addon.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .background(StoreBackdrop(ground: settings.ground))
        .toolbar(.visible, for: .navigationBar)
    }
}
