import SwiftUI

struct SiteHeading: View {
    let addon: InstalledAddon

    var body: some View {
        HStack(spacing: 12) {
            AddonIcon(url: addon.entry.iconURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(addon.entry.name).font(.anton(34)).accessibilityAddTraits(.isHeader)
                Text(addon.entry.languages.joined(separator: " · "))
                    .font(.archivo(13)).foregroundStyle(Chika.creamMuted)
            }
            if addon.entry.contentRating == 2 { OchreBadge(text: "18+") }
        }
    }
}

struct SiteResults: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    let addon: InstalledAddon
    var query = ""
    var listing: String? = nil
    var identifierPrefix = "result"
    #if os(macOS)
    let open: (StoreSeries) -> Void
    #endif

    @State private var entries: [PlayerManga] = []
    @State private var cards: [StoreSeries] = []
    @State private var resolvedListing: Data?
    @State private var page: Int32 = 0
    @State private var request = 0
    @State private var hasNext = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        Group {
            #if os(macOS)
            StoreGrid(items: cards, identifierPrefix: identifierPrefix, open: open)
            #else
            StoreGrid(items: cards, identifierPrefix: identifierPrefix, site: addon.id)
            #endif
            if loading { ProgressView() }
            if let error {
                BrowseError(message: error)
                Button("Retry", action: requestPage)
                    .buttonStyle(BrowseButton(color: Chika.ochre))
            } else if hasNext, !loading {
                Button("Load more", action: requestPage)
                    .buttonStyle(BrowseButton(color: Chika.ochre))
            } else if cards.isEmpty, !loading {
                Text("No manga found.").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
            }
        }
        .task(id: request) {
            guard loading else { return }
            await load(page + 1)
        }
    }

    private func requestPage() {
        loading = true
        error = nil
        request += 1
    }

    private func load(_ next: Int32) async {
        let client = addons.client(for: addon)
        do {
            if next == 1 {
                if let listing {
                    resolvedListing = Data(listing.utf8)
                } else if query.isEmpty {
                    resolvedListing = try PlayerManga.objects("listings", in: await client.info()).first
                } else {
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
            try Task.checkCancellation()
            let result = try await client.results(query: query, listing: resolvedListing, page: next)
            try Task.checkCancellation()
            entries.append(contentsOf: result.entries)
            cards = store.cards(entries, from: addon)
            hasNext = result.hasNext
            page = next
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}
