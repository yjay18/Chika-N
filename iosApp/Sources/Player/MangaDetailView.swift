import SwiftUI

struct MangaDetailView: View {
    let manga: PlayerManga
    let addon: InstalledAddon
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var settings: ChikaSettings
    @State private var detail: PlayerManga?
    @State private var chapters: [PlayerChapter] = []
    @State private var error: String?
    @State private var openComic: OpenComic?

    var body: some View {
        let current = detail ?? manga
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    BrowseCover(manga: current, client: addons.client(for: addon)).frame(width: 112)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(current.fields.title.uppercased()).font(.anton(29))
                            .accessibilityAddTraits(.isHeader)
                        if let authors = current.fields.authors, !authors.isEmpty {
                            Text(authors.joined(separator: ", ")).font(.archivo(14))
                        }
                        KickerText(current.fields.status, color: Chika.ochre)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let tags = current.fields.tags, !tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                                Text(tag).font(.archivo(11)).padding(7)
                                    .background(Chika.maroon, in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if let description = current.fields.description, !description.isEmpty {
                    DisclosureGroup("Description") {
                        Text(description).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                KickerText("Chapters")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(detail == nil ? "chaptersHeading" : "chaptersLoaded")
                if let error { BrowseError(message: error) }
                else if detail == nil { ProgressView("Loading chapters") }
                else if chapters.isEmpty { Text("No chapters available.") }
                LazyVStack(spacing: 8) {
                    ForEach(chapters, id: \.fields.key) { chapter in
                        ChapterRow(chapter: chapter, manga: current, addon: addon) { url in
                            openComic = OpenComic(url: url)
                        }
                    }
                }
            }
            .padding(18)
        }
        .accessibilityIdentifier("mangaDetailScroll")
        .background(settings.ground.ignoresSafeArea())
        .foregroundStyle(Chika.cream)
        .tint(Chika.ochre)
        .navigationTitle("Manga details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(settings.ground, for: .navigationBar)
        .fullScreenCover(item: $openComic) { item in
            ReaderView(comicURL: item.url)
        }
        .task {
            guard detail == nil else { return }
            error = nil
            do {
                let fetched = try await addons.client(for: addon).manga(manga)
                let entries: [PlayerChapter] = try fetched.children("chapters")
                try Task.checkCancellation()
                chapters = entries
                detail = fetched
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
