import SwiftUI

struct SeriesView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    let series: StoreSeries
    @EnvironmentObject private var settings: ChikaSettings
    @State private var openComic: OpenComic?
    @State private var sources: [StoreModel.Source] = []
    @State private var loaded: [String: Detail] = [:]
    @State private var selectedID: String?
    @State private var userPicked = false
    @State private var loading = true
    @State private var lastRead: Double?

    private struct Detail {
        let manga: PlayerManga
        let chapters: [PlayerChapter]
        let error: String?

        var highestChapter: Double { chapters.compactMap(\.fields.chapter_number).max() ?? -.infinity }
    }

    private var activeSource: StoreModel.Source? { sources.first { $0.addon.id == selectedID } }

    private var activeDetail: Detail? { selectedID.flatMap { loaded[$0] } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary
                HStack {
                    KickerText("Chapters")
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(activeDetail == nil ? "chaptersHeading" : "chaptersLoaded")
                    Spacer()
                    if loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading sources")
                    }
                    if !sources.isEmpty {
                        Menu {
                            ForEach(sources, id: \.addon.id) { source in
                                Button(sourceLabel(source)) {
                                    selectedID = source.addon.id
                                    userPicked = true
                                }
                                .accessibilityIdentifier("source-\(source.addon.id)")
                            }
                        } label: {
                            Label(activeSource.map { sourceLabel($0) } ?? "Source", systemImage: "books.vertical")
                                .font(.archivo(13, weight: 800))
                                .lineLimit(1)
                                .frame(minHeight: 44)
                        }
                        .accessibilityLabel("Source")
                        .accessibilityIdentifier("sourceMenu")
                    }
                }
                if let activeSource, let activeDetail {
                    chapterList(activeDetail, addon: activeSource.addon)
                        .id(activeSource.addon.id)
                } else if !loading {
                    Text("No sources available.").font(.archivo(14))
                }
            }
            .padding(18)
        }
        .accessibilityIdentifier("seriesScroll")
        .background(settings.ground.ignoresSafeArea())
        .foregroundStyle(Chika.cream)
        .tint(Chika.ochre)
        .navigationTitle("Series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(settings.ground, for: .navigationBar)
        .fullScreenCover(item: $openComic) { item in
            ReaderView(comicURL: item.url)
        }
        .task(id: series.id) {
            lastRead = store.lastRead(series)
            await loadSources()
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                StoreCover(series: series).frame(width: 112)
                VStack(alignment: .leading, spacing: 8) {
                    Text(series.title.uppercased()).font(.anton(29))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(series.names.filter { $0 != series.title }.prefix(2).enumerated()), id: \.offset) { _, name in
                        Text(name).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                    }
                    KickerText([series.status, series.score.map { "\($0)%" }, series.year.map { String($0) }]
                        .compactMap { $0 }.joined(separator: " · "), color: Chika.ochre)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !series.genres.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(series.genres.enumerated()), id: \.offset) { _, genre in
                            Text(genre).font(.archivo(11)).padding(7)
                                .background(Chika.maroon, in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let description = series.description, !description.isEmpty {
                DisclosureGroup("Description") {
                    Text(description).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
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
                ChapterRow(chapter: chapter, manga: detail.manga, addon: addon) { url in
                    openComic = OpenComic(url: url)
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
