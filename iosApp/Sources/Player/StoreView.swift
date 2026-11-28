import SwiftUI

struct StoreView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submittedSearch: SearchRequest?
    @State private var showingSites = false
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
            .background(settings.ground.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .fullScreenCover(isPresented: $showingSites) {
            BrowseView(backLabel: "Back to store")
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
            HStack(spacing: 12) {
                Button { dismiss() } label: { ChikaWordmark() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to library")
                    .accessibilityIdentifier("browseBack")
                OchreBadge(text: "Store")
            }
            HStack(spacing: 8) {
                Button("Sites") { showingSites = true }
                    .buttonStyle(BrowseButton(color: Chika.ochre))
                    .accessibilityLabel("Browse individual sites")
                    .accessibilityIdentifier("sitesButton")
                Button("Manage") { managing = true }
                    .buttonStyle(BrowseButton())
                    .accessibilityLabel("Manage add-ons")
                    .accessibilityIdentifier("manageAddons")
            }
            BrowseSearch(prompt: "Search all sites", identifier: "storeSearch", text: $query)
            if searchText.isEmpty, !addons.installed.isEmpty, !startingFromEmpty, !store.categories.isEmpty {
                categories
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var starterCard: some View {
        VStack(spacing: 16) {
            KickerText("Add-ons", color: Chika.ochre)
            Text("CHOOSE YOUR SITES").font(.anton(36))
            Text(starterNames.joined(separator: " · "))
                .font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                .multilineTextAlignment(.center)
            if let error { BrowseError(message: error) }
            VStack(spacing: 10) {
                if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing starter sites") }
                Button(installing ? "Adding sites…" : "Add these sites") { installStarter() }
                    .buttonStyle(BrowseButton(color: Chika.ochre))
                    .accessibilityIdentifier("addStarter")
                    .disabled(installing)
                Button("Choose add-ons") { managing = true }
                    .buttonStyle(BrowseButton())
                    .accessibilityIdentifier("chooseAddons")
                    .disabled(installing)
            }
        }
        .padding(26)
        .frame(maxWidth: 520)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
        .comicShadow(offset: 4, corner: 4)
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
                HStack {
                    KickerText(searchText.isEmpty ? "Store" : "Search results", color: Chika.ochre)
                    Spacer()
                    if store.loading || pendingSearch {
                        ProgressView().controlSize(.small).accessibilityLabel(pendingSearch ? "Searching sites" : "Refreshing store")
                    }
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
                    .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
                }
                if searchText.isEmpty {
                    ForEach(store.shelves) { shelf in
                        VStack(alignment: .leading, spacing: 8) {
                            KickerText(shelf.title)
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 16) {
                                    ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, series in
                                        card(series, identifier: "card-\(shelf.id)-\(index)")
                                            .frame(width: 118)
                                    }
                                }
                                .padding(5)
                            }
                            .scrollIndicators(.hidden)
                        }
                    }
                    if store.shelves.isEmpty, !store.loading {
                        Text("No titles are available.").font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                    }
                } else if !pendingSearch {
                    grid(store.searchResults, identifierPrefix: "result")
                    if store.searchResults.isEmpty, !store.searching {
                        Text("No manga found.").font(.archivo(15)).foregroundStyle(Chika.creamMuted)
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
                            Text(category.name).font(.archivo(14, weight: 800))
                            Text("\(category.count)").font(.archivo(12)).foregroundStyle(Chika.creamMuted)
                        }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(Chika.maroon, in: Capsule())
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

    private func genrePage(_ name: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(name.uppercased()).font(.anton(34))
                    .accessibilityAddTraits(.isHeader)
                grid(store.genre(name), identifierPrefix: "genre")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .accessibilityIdentifier("categoryScroll")
        .background(settings.ground.ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
    }

    private func grid(_ items: [StoreSeries], identifierPrefix: String) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 2),
                  alignment: .leading, spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, series in
                card(series, identifier: "\(identifierPrefix)-\(index)")
            }
        }
    }

    private func card(_ series: StoreSeries, identifier: String) -> some View {
        NavigationLink {
            SeriesView(series: series)
                .toolbar(.visible, for: .navigationBar)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                StoreCover(series: series)
                Text(series.title).font(.archivo(15, weight: 800))
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Text(series.subtitle ?? "").font(.archivo(12)).foregroundStyle(Chika.creamMuted).lineLimit(1)
                    Spacer(minLength: 0)
                    if series.sources.count > 1 {
                        Text("\(series.sources.count) sites")
                            .font(.archivo(11, weight: 800))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .foregroundStyle(Chika.ink)
                            .background(Chika.ochre, in: RoundedCornerShape(cornerRadius: 4))
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(series.title)
        .accessibilityIdentifier(identifier)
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
