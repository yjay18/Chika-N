import SwiftUI

struct StoreView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    @State private var query = ""
    @State private var submittedSearch: SearchRequest?
    @State private var site: InstalledAddon?
    @State private var managing = false
    @State private var installing = false
    @EnvironmentObject private var settings: ChikaSettings
    @State private var shelfPage: StoreShelf?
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
            if let site {
                SiteView(addon: site) { self.site = nil }
                    .id(site.id)
            } else {
                VStack(spacing: 0) {
                    header
                    Rectangle().fill(Chika.cream.opacity(0.12)).frame(height: 1)
                    storeBadge.padding(.horizontal, 28).padding(.top, 12)
                    if let selection {
                        SeriesView(series: selection) { self.selection = nil }
                            .id(selection.id)
                    } else if addons.installed.isEmpty || installing {
                        starterCard
                    } else if let category {
                        genrePage(category)
                    } else if let shelfPage {
                        genrePage(shelfPage.title, shelf: shelfPage)
                    } else {
                        catalogue
                    }
                }
            }
        }
        .frame(maxWidth: 1180)
        .frame(minWidth: 740, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .background(StoreBackdrop(ground: settings.ground))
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
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to library")
            .accessibilityIdentifier("browseBack")
            .help("Back to library")
            BrowseSearch(prompt: "Search all sites", identifier: "storeSearch", text: $query)
                .frame(maxWidth: 420)
                .onChange(of: query) { _, _ in
                    selection = nil
                    category = nil
                    shelfPage = nil
                }
            Spacer(minLength: 0)
            Button {
                Task { await store.refresh(force: true) }
            } label: {
                Group {
                    if store.loading { ProgressView().controlSize(.small).tint(Chika.cream) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh store")
            .help("Refresh store")
            .disabled(store.loading)
            storeIcon("slider.horizontal.3", label: "Manage add-ons", id: "manageAddons") { managing = true }
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
    }

    private func storeIcon(_ icon: String, label: String, id: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 36, height: 36)

                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id.isEmpty ? label : id)
        .help(label)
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
            HStack {
                if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing starter sites") }
                Button(installing ? "Adding sites…" : "ADD THESE SITES") { installStarter() }
                    .buttonStyle(BrowseButton())
                    .accessibilityIdentifier("addStarter")
                    .help("Install the available starter sites")
                    .disabled(installing)
                Button { managing = true } label: { Text("CHOOSE ADD-ONS").storeChip() }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chooseAddons")
                    .help("Choose individual add-ons to install")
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
                if pendingSearch {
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
                            .accessibilityIdentifier("addMissingStarter")
                            .help("Install the starter sites you don't have yet")
                            .disabled(installing)
                    }
                    .padding(12)
                    .background(Chika.inkSoft)
                    .overlay(alignment: .leading) { Chika.ochre.frame(width: 3) }
                }
                if searchText.isEmpty {
                    ForEach(store.personalShelves) { shelf in
                        StoreShelfSection(shelf: shelf, open: { selection = $0 }, seeAll: {})
                    }
                    if !store.categories.isEmpty { categories }
                    sites
                    ForEach(store.shelves) { shelf in StoreShelfSection(shelf: shelf, open: { selection = $0 }, seeAll: { shelfPage = shelf }) }
                    if store.shelves.isEmpty, !store.loading {
                        Text("No titles are available.").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                } else if !pendingSearch {
                    StoreGrid(items: store.searchResults) { selection = $0 }
                    if store.searchResults.isEmpty, !store.searching {
                        Text("No manga found.").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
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
                                Text(entry.name).font(.archivo(13, weight: 800))
                                Text("\(entry.count)").font(.archivo(11)).foregroundStyle(Chika.creamMuted)
                            }
                            .storeChip()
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

    private var sites: some View {
        VStack(alignment: .leading, spacing: 8) {
            KickerText("Sites")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(addons.installed) { addon in
                        Button { site = addon } label: {
                            HStack(spacing: 6) {
                                AddonIcon(url: addon.entry.iconURL)
                                Text(addon.entry.name).font(.archivo(13, weight: 800))
                            }
                            .storeChip(height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("site-\(addon.id)")
                        .help("Browse \(addon.entry.name)")
                    }
                }
                .padding(5)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("siteChips")
        }
    }

    private func genrePage(_ name: String, shelf: StoreShelf? = nil) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button {
                    category = nil
                    shelfPage = nil
                } label: {
                    Label("Back to store", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                Text(name.uppercased()).font(.anton(34))
                StoreGrid(items: shelf?.items ?? store.genre(name), identifierPrefix: shelf.map { "card-\($0.id)" } ?? "genre", shelfID: shelf?.id) { selection = $0 }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
        .accessibilityIdentifier(shelf == nil ? "categoryScroll" : "shelfPage")
    }

}

struct StoreGrid: View {
    let items: [StoreSeries]
    var identifierPrefix = "result"
    var shelfID: String? = nil
    let open: (StoreSeries) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 150), spacing: 16)],
                  alignment: .leading, spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, series in
                StoreCard(series: series, identifier: "\(identifierPrefix)-\(index)", shelfID: shelfID, index: index, open: open)
            }
        }
    }
}

struct StoreShelfSection: View {
    @EnvironmentObject private var store: StoreModel
    let shelf: StoreShelf
    let open: (StoreSeries) -> Void
    let seeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(shelf.title.uppercased()).font(.anton(26))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if shelf.id != "continue", shelf.id != "following" {
                    Button(action: seeAll) {
                        Text("See all ›").font(.archivo(12)).foregroundStyle(Chika.ochre)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("See all \(shelf.title)")
                    .accessibilityIdentifier("seeAll-\(shelf.id)")
                }
            }
            if shelf.id == "featured" {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 16) {
                        ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, series in
                            StoreCard(series: series, identifier: "card-\(shelf.id)-\(index)", shelfID: shelf.id, index: index, featured: true, open: open)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, 5)
                }
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                .scrollIndicators(.hidden)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(shelf.items.enumerated()), id: \.element.id) { index, series in
                            let count = shelf.id == "following" ? store.newChapterCount(series) : 0
                            let number = shelf.id == "continue" ? store.lastRead(series) : nil
                            StoreCard(series: series, identifier: "card-\(shelf.id)-\(index)",
                                      shelfID: shelf.id, index: index,
                                      subtitle: number.map { "Read Ch \($0.formatted(.number.grouping(.never)))" },
                                      badge: count > 0 ? "\(count) NEW" : nil, open: open)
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
    let open: (StoreSeries) -> Void

    var body: some View {
        Button { open(series) } label: {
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
                .frame(width: 150, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(series.title)
        .accessibilityValue([subtitle, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
        .help("View chapters and sources for \(series.title)")
    }

    private func featuredPanel(_ series: StoreSeries) -> some View {
        HStack(spacing: 14) {
            StoreCover(series: series).frame(width: 134)
            VStack(alignment: .leading, spacing: 7) {
                KickerText(series.storeMetadata, color: Chika.ochre)
                Text(series.title.uppercased()).font(.anton(28)).lineLimit(2)
                if let description = series.description, !description.isEmpty {
                    Text(description).font(.archivo(12)).foregroundStyle(Chika.creamMuted).lineLimit(3)
                }
                HStack(spacing: 8) {
                    if !series.genres.isEmpty {
                        StoreGenres(genres: Array(series.genres.prefix(2)))
                    }
                    sitesTag(series)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(width: 520, height: 230)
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
    @EnvironmentObject private var library: LibraryStore
    let series: StoreSeries
    var site: String? = nil
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.openWindow) private var openWindow
    let back: () -> Void

    init(series: StoreSeries, site: String? = nil, back: @escaping () -> Void) {
        self.series = series
        self.site = site
        self.back = back
        _selectedID = State(initialValue: site)
        _userPicked = State(initialValue: site != nil)
    }

    private var backLabel: String {
        let name = addons.installed.first { $0.id == site }?.entry.name
        return "Back to \(name ?? "store")"
    }
    @State private var sources: [StoreModel.Source] = []
    @State private var loaded: [String: Detail] = [:]
    @State private var selectedID: String?
    @State private var userPicked = false
    @State private var loading = true
    @State private var error: String?
    @State private var lastRead: Double?
    @State private var expandedDescription = false
    @State private var openingChapterID: String?

    private struct Detail {
        let manga: PlayerManga
        let chapters: [PlayerChapter]
        let error: String?

        var highestChapter: Double { chapters.compactMap(\.fields.chapter_number).max() ?? -.infinity }
    }

    private var activeSource: StoreModel.Source? { sources.first { $0.addon.id == selectedID } }

    private var activeDetail: Detail? { selectedID.flatMap { loaded[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: back) { Label(backLabel, systemImage: "chevron.left") }
                .buttonStyle(.plain)
                .help(backLabel)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary
                    HStack {
                        Text("CHAPTERS").font(.anton(20))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier(activeDetail == nil ? "chaptersHeading" : "chaptersLoaded")
                        if let count = activeDetail?.chapters.count {
                            Text(count.formatted()).font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                        }
                        Spacer()
                        if loading {
                            ProgressView().controlSize(.small).tint(Chika.cream).accessibilityLabel("Loading sources")
                        }
                    }
                    if let error { BrowseError(message: error) }
                    if let activeSource, let detail = loaded[activeSource.addon.id] {
                        chapterList(detail, addon: activeSource.addon)
                    } else if !loading {
                        Text("No sources available.").font(.archivo(14))
                    }
                }
                .padding(.bottom, 5)
            }
            .accessibilityIdentifier("seriesScroll")
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .task(id: series.id) {
            lastRead = store.lastRead(series)
            await loadSources()
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                StoreCover(series: series).frame(width: 180)
                VStack(alignment: .leading, spacing: 8) {
                    Text(series.title.uppercased()).font(.anton(40))
                        .accessibilityAddTraits(.isHeader)
                    if let name = series.names.first(where: { $0 != series.title }) {
                        Text(name).font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                    if !series.storeMetadata.isEmpty {
                        KickerText(series.storeMetadata, color: Chika.ochre)
                    }
                    if !series.genres.isEmpty { StoreGenres(genres: Array(series.genres.prefix(4))) }
                    // On a wide window the actions and the summary sit beside the cover, not under it.
                    description.padding(.top, 4)
                    HStack(alignment: .center, spacing: 18) {
                        primaryRead
                        sourcePicker
                        followButton
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        }
    }

    private var nextChapter: PlayerChapter? {
        activeDetail?.chapters
            .filter { chapter in
                guard !chapter.fields.locked, let number = chapter.fields.chapter_number else { return false }
                return lastRead.map { number > $0 } ?? true
            }
            .min { ($0.fields.chapter_number ?? 0) < ($1.fields.chapter_number ?? 0) }
    }

    private var primaryRead: some View {
        let chapter = nextChapter
        let chapterID: String? = chapter.flatMap { chapter in
            guard let activeSource, let activeDetail else { return nil }
            return addons.chapterID(source: activeSource.addon.id, manga: activeDetail.manga, chapter: chapter)
        }
        let progress = (openingChapterID ?? chapterID).flatMap { addons.downloads[$0] }
        let number = chapter?.fields.chapter_number?.formatted(.number.grouping(.never))
        let action = lastRead == nil ? "START READING" : "CONTINUE"
        let label = progress.map { "DOWNLOADING \($0)" }
            ?? number.map { "\(action) · CH \($0)" }
            ?? action
        return Button {
            guard let chapter, let activeSource, let activeDetail else { return }
            let addon = activeSource.addon
            let id = addons.chapterID(source: addon.id, manga: activeDetail.manga, chapter: chapter)
            openingChapterID = id
            error = nil
            Task {
                defer { openingChapterID = nil }
                do {
                    if addons.libraryURL(for: id) == nil {
                        try await addons.download(chapter, manga: activeDetail.manga, addon: addon, series: series, library: library,
                                                  defaultRTL: settings.defaultRightToLeft)
                    }
                    if let url = addons.libraryURL(for: id) {
                        read(chapter, url: url)
                    }
                } catch { self.error = error.localizedDescription }
            }
        } label: {
            Text(label).font(.anton(18))
                .frame(minWidth: 320, maxWidth: 320, minHeight: 44)
                .foregroundStyle(Chika.cream)
                .background(Chika.crimson, in: RoundedCornerShape(cornerRadius: 4))
                .comicShadow(offset: 5, corner: 4)
        }
        .buttonStyle(.plain)
        .disabled(chapter == nil || openingChapterID != nil || progress != nil)
        .opacity(chapter == nil ? 0.5 : 1)
        .accessibilityIdentifier("primaryRead")
    }

    private var followButton: some View {
        let following = store.followedSite(series) != nil
        return Button {
            store.toggleFollow(series, source: activeSource, chapters: activeChapters)
        } label: {
            Label(following ? "FOLLOWING" : "FOLLOW", systemImage: following ? "bookmark.fill" : "bookmark")
                .font(.archivo(13, weight: 800))
                .padding(.horizontal, 12).frame(height: 34)
                .background(Chika.cream.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(activeSource == nil && !following)
        .accessibilityIdentifier("followButton")
    }

    private var activeChapters: [PlayerChapter]? {
        guard let activeDetail, activeDetail.error == nil else { return nil }
        return activeDetail.chapters
    }

    private func updateFollowSource() {
        guard let activeSource else { return }
        store.updateFollowSource(series, source: activeSource, chapters: activeChapters)
    }

    @ViewBuilder
    private var sourcePicker: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                KickerText("Source")
                if sources.count == 1, let source = sources.first {
                    Text(sourceLabel(source)).font(.archivo(13, weight: 800))
                } else {
                    Menu {
                        ForEach(sources, id: \.addon.id) { source in
                            Button(sourceLabel(source)) {
                                selectedID = source.addon.id
                                userPicked = true
                                updateFollowSource()
                                error = nil
                            }
                            .accessibilityIdentifier("source-\(source.addon.id)")
                        }
                    } label: {
                        Text((activeSource.map { sourceLabel($0) } ?? "Source") + " ▾")
                            .font(.archivo(13, weight: 800))
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(Chika.cream.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose a site for the chapter list")
                    .accessibilityLabel("Source")
                    .accessibilityValue(activeSource.map { sourceLabel($0) } ?? "")
                    .accessibilityIdentifier("sourceMenu")
                }
            }
        }
    }

    @ViewBuilder
    private var description: some View {
        if let description = series.description, !description.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(description).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                    .lineLimit(expandedDescription ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                Button(expandedDescription ? "Less" : "More") { expandedDescription.toggle() }
                    .buttonStyle(.plain).font(.archivo(13, weight: 800)).foregroundStyle(Chika.ochre)
            }
        }
    }

    private func read(_ chapter: PlayerChapter, url: URL) {
        openWindow(id: "reader", value: url)
        markRead(chapter)
    }

    private func markRead(_ chapter: PlayerChapter) {
        if let number = chapter.fields.chapter_number {
            store.markRead(series, chapter: number)
            lastRead = number
        }
    }

    @ViewBuilder
    private func chapterList(_ detail: Detail, addon: InstalledAddon) -> some View {
        if let message = detail.error {
            BrowseError(message: message)
        } else if detail.chapters.isEmpty {
            Text("No chapters available.").font(.archivo(14))
        }
        let nextKey = lastRead == nil ? nil : nextChapter?.fields.key
        LazyVStack(spacing: 0) {
            ForEach(detail.chapters, id: \.fields.key) { chapter in
                ChapterRow(chapter: chapter, manga: detail.manga, addon: addon, series: series, error: $error,
                           isNext: chapter.fields.key == nextKey) {
                    markRead(chapter)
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
        if !userPicked, let preferred = store.followedSite(series),
           known.contains(where: { $0.addon.id == preferred }) {
            selectedID = preferred
            userPicked = true
        }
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
                if id == selectedID, detail.error == nil { updateFollowSource() }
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
        if activeChapters != nil { updateFollowSource() }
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
