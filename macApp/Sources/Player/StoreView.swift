import SwiftUI

struct StoreView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    @State private var query = ""
    @State private var submittedSearch: SearchRequest?
    @State private var showingSites = false
    @State private var managing = false
    @State private var installing = false
    @State private var category: String?
    @State private var selection: StoreSeries?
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
        Group {
            if showingSites {
                BrowseView(backToStore: { showingSites = false })
            } else {
                VStack(spacing: 0) {
                    header
                    Rectangle().fill(Chika.cream.opacity(0.12)).frame(height: 1)
                    if let selection {
                        SeriesView(series: selection) { self.selection = nil }
                            .id(selection.id)
                    } else if addons.installed.isEmpty || installing {
                        starterCard
                    } else if let category {
                        genrePage(category)
                    } else {
                        catalogue
                    }
                }
            }
        }
        .frame(minWidth: 740, minHeight: 520)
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
        HStack(spacing: 16) {
            Button { addons.browsing = false } label: {
                HStack(spacing: 16) {
                    ChikaMark(size: 42)
                    ChikaWordmark()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to library")
            .help("Back to the library (⌘N)")
            BrowseSearch(prompt: "Search all sites", text: $query)
                .onChange(of: query) { _, _ in
                    selection = nil
                    category = nil
                }
            Button("Sites") { showingSites = true }
                .buttonStyle(BrowseButton(color: Chika.ochre))
                .help("Browse individual sites")
            Button("Manage add-ons") { managing = true }
                .buttonStyle(BrowseButton())
                .help("Add source lists and install, update or remove add-ons")
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
    }

    private var starterCard: some View {
        VStack(spacing: 16) {
            KickerText("Add-ons", color: Chika.ochre)
            Text("CHOOSE YOUR SITES").font(.anton(36))
            Text(starterNames.joined(separator: " · "))
                .font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                .multilineTextAlignment(.center)
            if let error { BrowseError(message: error) }
            HStack {
                if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing starter sites") }
                Button(installing ? "Adding sites…" : "Add these sites") { installStarter() }
                .buttonStyle(BrowseButton(color: Chika.ochre))
                .help("Install the available starter sites")
                .disabled(installing)
                Button("Choose add-ons") { managing = true }
                    .buttonStyle(BrowseButton())
                    .help("Choose individual add-ons to install")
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
        installing = true
        error = nil
        Task {
            defer { installing = false }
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
                    Button {
                        Task { await store.refresh(force: true) }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(BrowseButton(color: Chika.ochre))
                        .accessibilityLabel("Refresh store")
                        .help("Fetch the latest listings from all installed sites")
                        .disabled(store.loading)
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
                            .help("Install the starter sites you don't have yet")
                            .disabled(installing)
                    }
                    .padding(12)
                    .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
                }
                if searchText.isEmpty {
                    if !store.categories.isEmpty { categories }
                    ForEach(store.shelves) { shelf in
                        VStack(alignment: .leading, spacing: 8) {
                            KickerText(shelf.title)
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 16) {
                                    ForEach(shelf.items) { card($0).frame(width: 150) }
                                }
                                .padding(5)
                            }
                        }
                    }
                    if store.shelves.isEmpty, !store.loading {
                        Text("No titles are available.").font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                    }
                } else if !pendingSearch {
                    grid(store.searchResults)
                    if store.searchResults.isEmpty, !store.searching {
                        Text("No manga found.").font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                    }
                }
            }
            .padding(24)
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 8) {
        KickerText("Categories")
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(store.categories) { entry in
                    Button { category = entry.name } label: {
                        HStack(spacing: 6) {
                            Text(entry.name).font(.archivo(14, weight: 800))
                            Text("\(entry.count)").font(.archivo(12)).foregroundStyle(Chika.creamMuted)
                        }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Chika.maroon, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("category-\(entry.name)")
                    .help("Show every \(entry.name) title")
                    .accessibilityValue(Text("\(entry.count) titles"))
                }
            }
            .padding(5)
        }
        }
    }

    private func genrePage(_ name: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button { category = nil } label: {
                    Label("Back to store", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                Text(name.uppercased()).font(.anton(34))
                grid(store.genre(name), identifierPrefix: "genre")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    private func grid(_ items: [StoreSeries], identifierPrefix: String = "result") -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 165), spacing: 16)],
                  alignment: .leading, spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, series in
                card(series).accessibilityIdentifier("\(identifierPrefix)-\(index)")
            }
        }
    }

    private func card(_ series: StoreSeries) -> some View {
        Button { selection = series } label: {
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
        .help("View chapters and sources for \(series.title)")
    }
}

private struct StoreCover: View {
    @EnvironmentObject private var addons: AddonStore
    let series: StoreSeries

    var body: some View {
        let site = series.cover?.site
        let addon = addons.installed.first { $0.id == site }
        BrowseCover(title: series.title, url: series.cover?.url, site: site,
                    client: addon.map { addons.client(for: $0) })
    }
}

struct SeriesView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    let series: StoreSeries
    let back: () -> Void
    @State private var sources: [StoreModel.Source] = []
    @State private var loaded: [String: Detail] = [:]
    @State private var selectedID: String?
    @State private var userPicked = false
    @State private var loading = true
    @State private var error: String?
    @State private var lastRead: Double?

    private struct Detail {
        let manga: PlayerManga
        let chapters: [PlayerChapter]
        let error: String?

        var highestChapter: Double { chapters.compactMap(\.fields.chapter_number).max() ?? -.infinity }
    }

    private var activeSource: StoreModel.Source? { sources.first { $0.addon.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: back) { Label("Back to store", systemImage: "chevron.left") }
                .buttonStyle(.plain)
                .help("Return to the manga store")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary
                    HStack {
                        KickerText("Chapters")
                        Spacer()
                        if loading { ProgressView().controlSize(.small).accessibilityLabel("Loading sources") }
                        if !sources.isEmpty {
                            Menu {
                                ForEach(sources, id: \.addon.id) { source in
                                    Button(sourceLabel(source)) {
                                        selectedID = source.addon.id
                                        userPicked = true
                                        error = nil
                                    }
                                    .help("Show chapters from \(source.addon.entry.name)")
                                }
                            } label: {
                                Label(activeSource.map { sourceLabel($0) } ?? "Source", systemImage: "books.vertical")
                            }
                            .accessibilityLabel("Source")
                            .help("Choose a site for the chapter list")
                            .fixedSize()
                        }
                    }
                    if let error { BrowseError(message: error) }
                    if let activeSource, let detail = loaded[activeSource.addon.id] {
                        chapterList(detail, addon: activeSource.addon)
                    } else if !loading {
                        Text("No sources available.").font(.archivo(14))
                    }
                }
                .padding(5)
            }
        }
        .padding(24)
        .task(id: series.id) {
            lastRead = store.lastRead(series)
            await loadSources()
        }
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 22) {
            StoreCover(series: series).frame(width: 154)
            VStack(alignment: .leading, spacing: 10) {
                Text(series.title.uppercased()).font(.anton(34))
                ForEach(Array(series.names.filter { $0 != series.title }.prefix(2).enumerated()), id: \.offset) { _, name in
                    Text(name).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                }
                KickerText([series.status, series.score.map { "\($0)%" }, series.year.map { String($0) }]
                    .compactMap { $0 }.joined(separator: " · "), color: Chika.ochre)
                if !series.genres.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(Array(series.genres.enumerated()), id: \.offset) { _, genre in
                                Text(genre).font(.archivo(11)).padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Chika.maroon, in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if let description = series.description {
                    Text(description).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func chapterList(_ detail: Detail, addon: InstalledAddon) -> some View {
        if let message = detail.error {
            BrowseError(message: message)
        } else if detail.chapters.isEmpty {
            Text("No chapters available.").font(.archivo(14))
        }
        if let lastRead,
           let next = detail.chapters.compactMap(\.fields.chapter_number).filter({ $0 > lastRead }).min() {
            KickerText("Next up: Ch \(next.formatted(.number.grouping(.never)))", color: Chika.ochre)
        }
        LazyVStack(spacing: 6) {
            ForEach(detail.chapters, id: \.fields.key) { chapter in
                ChapterRow(chapter: chapter, manga: detail.manga, addon: addon, error: $error) {
                    if let number = chapter.fields.chapter_number {
                        store.markRead(series, chapter: number)
                        lastRead = number
                    }
                }
            }
        }
    }

    private func sourceLabel(_ source: StoreModel.Source) -> String {
        guard let detail = loaded[source.addon.id], detail.error == nil else { return source.addon.entry.name }
        return "\(source.addon.entry.name) · \(detail.chapters.count.formatted()) ch"
    }

    /// Shows the sites the store knows first, then adds the ones found by searching the others.
    /// The best source is picked until the reader chooses one.
    private func loadSources() async {
        loading = true
        let known = store.knownSources(for: series)
        sources = known
        await loadDetails(known)
        guard !Task.isCancelled else { return }
        pickBest()
        let found = await store.otherSources(for: series, excluding: known)
        guard !Task.isCancelled else { return }
        sources = known + found
        await loadDetails(found)
        guard !Task.isCancelled else { return }
        pickBest()
        loading = false
    }

    private func loadDetails(_ list: [StoreModel.Source]) async {
        await withTaskGroup(of: (String, Detail).self) { group in
            for source in list {
                let client = addons.client(for: source.addon)
                group.addTask {
                    do {
                        let manga = try await client.manga(source.manga)
                        let chapters: [PlayerChapter] = try manga.children("chapters")
                        return (source.addon.id, Detail(manga: manga, chapters: chapters, error: nil))
                    } catch {
                        return (source.addon.id, Detail(manga: source.manga, chapters: [], error: error.localizedDescription))
                    }
                }
            }
            for await (id, detail) in group {
                guard !Task.isCancelled else { return }
                loaded[id] = detail
            }
        }
    }

    private func pickBest() {
        guard !userPicked else { return }
        selectedID = sources.max { lhs, rhs in
            guard let left = loaded[lhs.addon.id], let right = loaded[rhs.addon.id] else { return loaded[rhs.addon.id] != nil }
            if (left.error == nil) != (right.error == nil) { return left.error != nil }
            if left.highestChapter != right.highestChapter { return left.highestChapter < right.highestChapter }
            return left.chapters.count < right.chapters.count
        }?.addon.id
    }
}
