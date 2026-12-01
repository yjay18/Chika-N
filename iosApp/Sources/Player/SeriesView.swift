import SwiftUI

struct SeriesView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var store: StoreModel
    @EnvironmentObject private var library: LibraryStore
    let series: StoreSeries
    var site: String? = nil

    init(series: StoreSeries, site: String? = nil) {
        self.series = series
        self.site = site
        _selectedID = State(initialValue: site)
        _userPicked = State(initialValue: site != nil)
    }
    @EnvironmentObject private var settings: ChikaSettings
    @State private var openComic: OpenComic?
    @State private var sources: [StoreModel.Source] = []
    @State private var loaded: [String: Detail] = [:]
    @State private var selectedID: String?
    @State private var userPicked = false
    @State private var loading = true
    @State private var lastRead: Double?
    @State private var expandedDescription = false
    @State private var openingChapterID: String?
    @State private var error: String?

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
                primaryRead
                HStack(spacing: 12) {
                    sourcePicker
                    followButton
                }
                description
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
        .background(StoreBackdrop(ground: settings.ground))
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
                StoreCover(series: series).frame(width: 128)
                VStack(alignment: .leading, spacing: 8) {
                    Text(series.title.uppercased()).font(.anton(28))
                        .accessibilityAddTraits(.isHeader)
                    if let name = series.names.first(where: { $0 != series.title }) {
                        Text(name).font(.archivo(13)).foregroundStyle(Chika.creamMuted)
                    }
                    if !series.storeMetadata.isEmpty {
                        KickerText(series.storeMetadata, color: Chika.ochre)
                    }

                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !series.genres.isEmpty { StoreGenres(genres: Array(series.genres.prefix(4))) }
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
                    if addons.libraryURL(for: id, in: library) == nil {
                        try await addons.download(chapter, manga: activeDetail.manga, addon: addon, series: series, library: library)
                    }
                    if let url = addons.libraryURL(for: id, in: library) {
                        read(chapter, url: url)
                    }
                } catch { self.error = error.localizedDescription }
            }
        } label: {
            Text(label).font(.anton(18))
                .frame(maxWidth: .infinity, minHeight: 44)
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
        openComic = OpenComic(url: url)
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
                ChapterRow(chapter: chapter, manga: detail.manga, addon: addon, series: series,
                           isNext: chapter.fields.key == nextKey) { url in
                    read(chapter, url: url)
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
