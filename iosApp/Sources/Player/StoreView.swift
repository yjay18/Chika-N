import SwiftUI

struct StoreView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submittedSearch: SearchRequest?
    @State private var managing = false
    @State private var installing = false
    @State private var startingFromEmpty = false
    @State private var error: String?

    private let starterNames = ["Weeb Central", "MangaDex", "Asura Scans", "Flame Comics",
                                "MangaBall", "Atsumaru", "MangaDotNet", "MangaRead", "TCB Scans", "WEBTOON"]

    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var installedRevision: [String] { addons.installed.map { "\($0.id):\($0.entry.version)" } }

    private var searchRequest: SearchRequest { SearchRequest(query: searchText, revision: installedRevision) }
    private var pendingSearch: Bool {
        !searchText.isEmpty && (submittedSearch != searchRequest || store.searching)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                if addons.installed.isEmpty || startingFromEmpty {
                    ScrollView { starterCard.padding(18) }
                } else {
                    catalogue
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(StoreBackdrop(ground: settings.ground))
            .toolbar(.hidden, for: .navigationBar)
        }
        .foregroundStyle(Chika.cream)
        .preferredColorScheme(.dark)
        .tint(Chika.ochre)
        .sheet(isPresented: $managing) { ManageAddonsView() }
        .task(id: installedRevision) {
            if !installing { await store.refresh() }
        }
        .task(id: searchRequest) {
            let request = searchRequest
            let text = request.query
            if !text.isEmpty {
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            submittedSearch = request
            await store.search(text)
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let revision: [String]
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { ChikaWordmark() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to library")
                    .accessibilityIdentifier("browseBack")
                Spacer(minLength: 0)
                storeIcon("slider.horizontal.3", label: "Manage add-ons", id: "manageAddons") { managing = true }
                storeIcon("xmark", label: "Close store") { dismiss() }
            }
            storeBadge
            BrowseSearch(prompt: "Search all sites", identifier: "storeSearch", text: $query)
        }
        .padding(.horizontal, 18)
        .padding(.top, 40)
        .padding(.bottom, 12)
    }

    private func storeIcon(_ icon: String, label: String, id: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 36, height: 36)
                .background(Chika.cream.opacity(0.10), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id.isEmpty ? label : id)

    }

    private var storeBadge: some View {
        HStack {
            OchreBadge(text: "Store")
            Spacer()
            Button { managing = true } label: {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("SOURCES").font(.archivo(7)).foregroundStyle(Chika.creamMuted)
                    storeTag("\(addons.installed.count) SITES")
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var starterCard: some View {
        VStack(spacing: 16) {
            ZStack {
                StarburstShape().fill(Chika.crimson).frame(width: 64, height: 64)
                Image(systemName: "books.vertical").font(.system(size: 22, weight: .bold))
            }
            .accessibilityHidden(true)
            Text("BUILD YOUR STORE").font(.anton(26))
            Text(starterNames.joined(separator: " · "))
                .font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                .multilineTextAlignment(.center)
            if let error { BrowseError(message: error) }
            VStack(spacing: 10) {
                if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing starter sites") }
                Button(installing ? "Adding sites…" : "ADD THESE SITES") { installStarter() }
                    .buttonStyle(BrowseButton())
                    .accessibilityIdentifier("addStarter")
                    .disabled(installing)
                Button { managing = true } label: { Text("CHOOSE ADD-ONS").storeChip() }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chooseAddons")
                    .disabled(installing)
            }
        }
        .padding(26)
        .frame(maxWidth: 520)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
        .halftone(color: Chika.ochre, alpha: 0.10)
        .clipShape(RoundedCornerShape(cornerRadius: 4))
        .overlay(RoundedCornerShape(cornerRadius: 4)
            .stroke(Chika.creamMuted, style: StrokeStyle(lineWidth: 3, dash: [14, 10])))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func installStarter() {
        startingFromEmpty = addons.installed.isEmpty
        installing = true
        error = nil
        Task {
            defer {
                installing = false
                startingFromEmpty = false
            }
            do { try await store.installStarter() }
            catch { self.error = error.localizedDescription }
        }
    }

    private var catalogue: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if pendingSearch || (store.loading && store.shelves.isEmpty && searchText.isEmpty) {
                    ProgressView().controlSize(.small).tint(Chika.cream)
                        .accessibilityLabel(pendingSearch ? "Searching sites" : "Refreshing store")
                        .frame(maxWidth: .infinity)
                }
                if let error { BrowseError(message: error) }
                // Someone with only a site or two installed still gets the one-click starter set.
                let missing = StoreModel.starter.filter { id in !addons.installed.contains { $0.id == id } }
                if searchText.isEmpty, addons.installed.count < 5, !missing.isEmpty {
                    HStack(spacing: 12) {
                        Text("Add \(missing.count) starter sites for a fuller store.").font(.archivo(14))
                        Spacer()
                        Button(installing ? "Adding sites…" : "Add them") { installStarter() }
                            .buttonStyle(BrowseButton(color: Chika.ochre))
                            .accessibilityLabel("Add missing starter sites")
                            .accessibilityIdentifier("addMissingStarter")
                            .disabled(installing)
                    }
                    .padding(12)
                    .background(Chika.inkSoft)
                    .overlay(alignment: .leading) { Chika.ochre.frame(width: 3) }
                }
                if searchText.isEmpty {
                    ForEach(store.personalShelves) { shelf in
                        StoreShelfSection(shelf: shelf) { EmptyView() }
                    }
                    if !store.categories.isEmpty { categories }
                    sites
                    ForEach(store.shelves) { shelf in StoreShelfSection(shelf: shelf) { genrePage(shelf.title, shelf: shelf) } }
                    if store.shelves.isEmpty, !store.loading {
                        Text("No titles are available.").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                } else if !pendingSearch {
                    StoreGrid(items: store.searchResults)
                    if store.searchResults.isEmpty, !store.searching {
                        Text("No manga found.").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                }
            }
            .padding(18)
        }
        .refreshable { await store.refresh(force: true) }
        .scrollDismissesKeyboard(.immediately)
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 8) {
            KickerText("Categories")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(store.categories) { category in
                        NavigationLink {
                            genrePage(category.name)
                        } label: {
                            HStack(spacing: 6) {
                                Text(category.name).font(.archivo(13, weight: 800))
                                Text("\(category.count)").font(.archivo(11)).foregroundStyle(Chika.creamMuted)
                            }
                            .storeChip()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("category-\(category.name)")
                        .accessibilityValue(Text("\(category.count) titles"))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var sites: some View {
        VStack(alignment: .leading, spacing: 8) {
            KickerText("Sites")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(addons.installed) { addon in
                        NavigationLink { SiteView(addon: addon) } label: {
                            HStack(spacing: 6) {
                                AddonIcon(url: addon.entry.iconURL)
                                Text(addon.entry.name).font(.archivo(13, weight: 800))
                            }
                            .storeChip(height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("site-\(addon.id)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("siteChips")
        }
    }

    private func genrePage(_ name: String, shelf: StoreShelf? = nil) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(name.uppercased()).font(.anton(34))
                    .accessibilityAddTraits(.isHeader)
                StoreGrid(items: shelf?.items ?? store.genre(name), identifierPrefix: shelf.map { "card-\($0.id)" } ?? "genre", shelfID: shelf?.id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .accessibilityIdentifier(shelf == nil ? "categoryScroll" : "shelfPage")
        .background(StoreBackdrop(ground: settings.ground))
        .toolbar(.visible, for: .navigationBar)
    }

}

struct StoreGrid: View {
    let items: [StoreSeries]
    var identifierPrefix = "result"
    var shelfID: String? = nil
    var site: String? = nil

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 2),
                  alignment: .leading, spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, series in
                StoreCard(series: series, identifier: "\(identifierPrefix)-\(index)", shelfID: shelfID, index: index, site: site)
            }
        }
    }
}

struct StoreShelfSection<Destination: View>: View {
    @EnvironmentObject private var store: StoreModel
    let shelf: StoreShelf
    var site: String? = nil
    @ViewBuilder let seeAll: () -> Destination

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(shelf.title.uppercased()).font(.anton(22))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if shelf.id != "continue", shelf.id != "following" {
                    NavigationLink { seeAll() } label: {
                        Text("See all ›").font(.archivo(12)).foregroundStyle(Chika.ochre)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("See all \(shelf.title)")
                    .accessibilityIdentifier("seeAll-\(shelf.id)")
                }
            }
            if shelf.id == "featured" {
                TabView {
                    ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, series in
                        StoreCard(series: series, identifier: "card-\(shelf.id)-\(index)", shelfID: shelf.id, index: index, featured: true, site: site)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 205)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, series in
                            let count = shelf.id == "following" ? store.newChapterCount(series) : 0
                            let number = shelf.id == "continue" ? store.lastRead(series) : nil
                            StoreCard(series: series, identifier: "card-\(shelf.id)-\(index)",
                                      shelfID: shelf.id, index: index,
                                      subtitle: number.map { "Read Ch \($0.formatted(.number.grouping(.never)))" },
                                      badge: count > 0 ? "\(count) NEW" : nil, site: site)
                                .contextMenu {
                                    if shelf.id == "continue" {
                                        Button("Remove from Continue reading") { store.removeRecent(series) }
                                    }
                                }
                        }
                    }
                    .padding(.bottom, 5)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct StoreCard: View {
    let series: StoreSeries
    let identifier: String
    var shelfID: String? = nil
    var index = 0
    var featured = false
    var subtitle: String? = nil
    var badge: String? = nil
    var site: String? = nil

    var body: some View {
        NavigationLink { SeriesView(series: series, site: site).toolbar(.visible, for: .navigationBar) } label: {
            if featured {
                featuredPanel(series)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    StoreCover(series: series)
                        .overlay(alignment: .topTrailing) { sitesTag(series).padding(6) }
                        .overlay(alignment: .bottomLeading) {
                            if let badge {
                                storeTag(badge, inverse: true).padding(6)
                            } else if shelfID == "popular" {
                                Text("\(index + 1)").font(.anton(44))
                                    .foregroundStyle(Chika.ochre)
                                    .shadow(color: .black, radius: 0, x: 3, y: 3)
                                    .padding(.leading, 3).offset(y: 6)
                            } else if shelfID == "latest", let subtitle = series.subtitle {
                                storeTag(subtitle.uppercased(), inverse: true).padding(6)
                            }
                        }
                    Text(series.title.uppercased()).font(.archivo(12, weight: 800))
                        .lineLimit(2)
                        .padding(.top, 9)
                    Text(subtitle ?? series.subtitle ?? series.genres.first ?? "")
                        .font(.archivo(9.5)).foregroundStyle(Chika.creamMuted)
                        .lineLimit(1).padding(.top, 2)
                }
                .frame(width: 112, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(series.title)
        .accessibilityValue([subtitle, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)

    }

    private func featuredPanel(_ series: StoreSeries) -> some View {
        HStack(spacing: 14) {
            StoreCover(series: series).frame(width: 112)
            VStack(alignment: .leading, spacing: 7) {
                KickerText(series.storeMetadata, color: Chika.ochre)
                Text(series.title.uppercased()).font(.anton(24)).lineLimit(2)
                if let description = series.description, !description.isEmpty {
                    Text(description).font(.archivo(11)).foregroundStyle(Chika.creamMuted).lineLimit(2)
                }
                if !series.genres.isEmpty {
                    StoreGenres(genres: Array(series.genres.prefix(2)))
                }
                sitesTag(series)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(height: 200)
        .background(Chika.inkSoft)
        .halftone(color: Chika.ochre, alpha: 0.08)
        .clipShape(RoundedCornerShape(cornerRadius: 4))
        .overlay(RoundedCornerShape(cornerRadius: 4).stroke(Chika.ink, lineWidth: 3))
        .comicShadow(offset: 5, corner: 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func sitesTag(_ series: StoreSeries) -> some View {
        if series.sources.count > 1 { storeTag("\(series.sources.count) sites") }
    }

}

struct StoreCover: View {
    @EnvironmentObject private var addons: AddonStore
    let series: StoreSeries

    var body: some View {
        let site = series.cover?.site
        let addon = addons.installed.first { $0.id == site }
        BrowseCover(title: series.title, url: series.cover?.url, site: site,
                    client: addon.map { addons.client(for: $0) })
    }
}

struct StoreBackdrop: View {
    let ground: Color

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ground
            Halftone(color: Chika.crimson, alpha: 0.05)
            StarburstShape().fill(Chika.crimson.opacity(0.14))
                .frame(width: 180, height: 180)
                .padding(.top, 10)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    fileprivate func storeChip(height: CGFloat = 34) -> some View {
        padding(.horizontal, 12)
            .frame(height: height)
            .background(Chika.cream.opacity(0.10), in: Capsule())
    }
}

struct StoreGenres: View {
    let genres: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips
            ScrollView(.horizontal) { chips }.scrollIndicators(.hidden)
        }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(Array(genres.enumerated()), id: \.offset) { _, genre in
                Text(genre).font(.archivo(13, weight: 800)).fixedSize().storeChip()
            }
        }
    }
}

private func storeTag(_ title: String, inverse: Bool = false) -> some View {
    Text(title)
        .font(.archivo(9, weight: 800))
        .foregroundStyle(inverse ? Chika.cream : Chika.ink)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(inverse ? Chika.ink : Chika.ochre, in: RoundedCornerShape(cornerRadius: 3))
}

extension StoreSeries {
    var storeMetadata: String {
        [status == "Unknown" ? nil : status, score.map { "\($0)%" }, year.map { String($0) }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ").uppercased()
    }
}
