import SwiftUI

struct MangaDetailView: View {
    let manga: PlayerManga
    let addon: InstalledAddon
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: ChikaSettings
    @State private var detail: PlayerManga?
    @State private var chapters: [PlayerChapter] = []
    @State private var error: String?
    @State private var downloadErrors: [String: String] = [:]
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
                        chapterRow(chapter, manga: current, addon: addon)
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

    private func chapterRow(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon) -> some View {
        let item = chapter.fields
        let number = item.chapter_number.map { "Ch " + $0.formatted(.number.grouping(.never)) }
        let date = item.date_uploaded.map { Date(timeIntervalSince1970: Double($0)).formatted(date: .abbreviated, time: .omitted) }
        let title = [number, item.title, date, item.language].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let id = addons.chapterID(source: addon.id, manga: manga, chapter: chapter)
        return VStack(alignment: .leading) {
            HStack {
                Text(title.isEmpty ? "Chapter" : title).font(.archivo(14))
                Spacer()
                if item.locked {
                    Button {} label: { Label("Locked", systemImage: "lock.fill") }
                        .buttonStyle(.plain).foregroundStyle(Chika.creamMuted).disabled(true)
                } else if let url = addons.libraryURL(for: id, in: library) {
                    Button("Read") { openComic = OpenComic(url: url) }
                        .buttonStyle(BrowseButton(color: Chika.ochre)).accessibilityIdentifier("read-\(item.key)")
                } else if let progress = addons.downloads[id] {
                    HStack(spacing: 8) {
                        let counts = progress.split(separator: "/").compactMap { Double($0) }
                        if counts.count == 2, counts[1] > 0 {
                            Circle().trim(from: 0, to: counts[0] / counts[1])
                                .stroke(Chika.cream, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90)).frame(width: 12, height: 12)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(progress).monospacedDigit()
                    }
                    .font(.archivo(13, weight: 800)).padding(8).background(Chika.crimson, in: RoundedCornerShape(cornerRadius: 4))
                    .accessibilityLabel("Downloading \(title), \(progress)")
                } else {
                    Button("Download") {
                        downloadErrors[id] = nil
                        Task {
                            do {
                                try await addons.download(chapter, manga: manga, addon: addon, library: library)
                            } catch { downloadErrors[id] = error.localizedDescription }
                        }
                    }
                    .buttonStyle(BrowseButton()).accessibilityIdentifier("download-\(item.key)")
                }
            }
            if let message = downloadErrors[id] { BrowseError(message: message) }
        }
        .padding(10)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
    }
}

