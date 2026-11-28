import SwiftUI

struct BrowseView: View {

    var backToStore: (() -> Void)? = nil
    @EnvironmentObject private var addons: AddonStore
    @State private var listing: Data?
    @State private var results: [PlayerManga] = []
    @State private var hasNext = false
    @State private var page: Int32 = 0
    @State private var loading = false
    @State private var error: String?
    @State private var selection: PlayerManga?
    @State private var chapters: [PlayerChapter] = []
    @State private var detailLoading = false
    @State private var managing = false
    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 20)]

    private var selected: InstalledAddon? {
        addons.installed.first { $0.id == addons.browseSourceID } ?? addons.installed.first
    }

    private struct Search: Equatable {
        let id: String?
        let version: UInt32?
        let query: String
    }

    private var search: Search {
        Search(id: selected?.id, version: selected?.entry.version,
               query: addons.browseQuery.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                // The logo is the way back to the library, in this same window (Browse keeps its search).
                Button { addons.browsing = false } label: {
                    HStack(spacing: 18) {
                        ChikaMark(size: 42)
                        ChikaWordmark()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to library")
                .help("Back to the library (⌘N)")
                Spacer()
                if let backToStore {
                    Button("Back to store", action: backToStore)
                        .buttonStyle(BrowseButton(color: Chika.ochre))
                        .help("Return to the manga store")
                }
                OchreBadge(text: "Browse")
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
            Rectangle().fill(Chika.cream.opacity(0.12)).frame(height: 1)   // the library's header rule
            if let selected {
                HStack(spacing: 0) {
                    sidebar
                    Rectangle().fill(Chika.cream.opacity(0.12)).frame(width: 1)
                    VStack(alignment: .leading, spacing: 14) {
                        if let error { BrowseError(message: error) }
                        if let selection {
                            detail(selection, addon: selected)
                        } else {
                            BrowseSearch(prompt: "Search \(selected.entry.name)", text: $addons.browseQuery)
                            resultGrid(selected)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 14) {
                    ChikaMark(size: 64)
                    Text("NO ADD-ONS YET").font(.anton(36))
                    Text("Pick the sites you want from the community list to start browsing.")
                        .font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                    Button("Choose add-ons") { managing = true }.buttonStyle(BrowseButton())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 740, minHeight: 520)
        .foregroundStyle(Chika.cream)   // on the library window's own ground and halftone
        .preferredColorScheme(.dark)
        .tint(Chika.ochre)
        .sheet(isPresented: $managing) { ManageAddonsView() }
        .task(id: search) {
            let request = search
            selection = nil
            chapters = []
            results = []
            listing = nil
            error = nil
            page = 0
            hasNext = false
            guard let selected else { return }
            loading = true
            do {
                if !request.query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                try await load(selected, request: request, next: 1)
            } catch {
                if !Task.isCancelled, search == request { self.error = error.localizedDescription }
            }
            if !Task.isCancelled, search == request { loading = false }
        }
        .task(id: selection?.fields.key) {
            guard let selection, let selected else { return }
            detailLoading = true
            defer { if !Task.isCancelled { detailLoading = false } }
            do {
                let detail = try await addons.client(for: selected).manga(selection)
                let chapters: [PlayerChapter] = try detail.children("chapters")
                try Task.checkCancellation()
                self.chapters = chapters
                self.selection = detail
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            KickerText("Sources")
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(addons.installed) { addon in
                        Button {
                            if selected?.id != addon.id { addons.browseSourceID = addon.id }
                        } label: {
                            HStack(spacing: 10) {
                                AddonIcon(url: addon.entry.iconURL)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(addon.entry.name).font(.archivo(14, weight: 800))
                                    Text(addon.entry.languages.joined(separator: " · "))
                                        .font(.archivo(11)).foregroundStyle(Chika.creamMuted)
                                }
                                Spacer(minLength: 0)
                                if addon.entry.contentRating == 2 { KickerText("18+", color: Chika.ochre) }
                            }
                            .padding(8)
                            .background(selected?.id == addon.id ? Chika.maroon : Chika.inkSoft,
                                        in: RoundedCornerShape(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Browse \(addon.entry.name)")
                        .accessibilityAddTraits(selected?.id == addon.id ? .isSelected : [])
                    }
                }
            }
            Button { managing = true } label: {
                Label("Manage add-ons", systemImage: "gearshape")
            }
            .buttonStyle(BrowseButton(color: Chika.ochre))
            .help("Add source lists and install, update or remove add-ons")
        }
        .padding(16)
        .frame(width: 230)
    }

    private func load(_ addon: InstalledAddon, request: Search, next: Int32) async throws {
        let client = addons.client(for: addon)
        var activeListing = listing
        if next == 1, request.query.isEmpty {
            activeListing = try PlayerManga.objects("listings", in: await client.info()).first
        }
        let output = try await client.results(query: request.query, listing: activeListing, page: next)
        try Task.checkCancellation()
        guard search == request else { return }
        listing = activeListing
        let previous = next == 1 ? [] : results
        var seen = Set(previous.map { $0.fields.key })
        results = previous + output.entries.filter { seen.insert($0.fields.key).inserted }
        hasNext = output.hasNext
        page = next
    }

    private func resultGrid(_ addon: InstalledAddon) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                ForEach(results, id: \.fields.key) { manga in
                    Button {
                        error = nil
                        chapters = []
                        selection = manga
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            BrowseCover(manga: manga, client: addons.client(for: addon))
                            Text(manga.fields.title.uppercased())
                                .font(.archivo(15, weight: 800))
                                .lineLimit(2, reservesSpace: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(manga.fields.title)
                    .help("View chapters for \(manga.fields.title)")
                }
            }
            .padding(6)
            if loading {
                ProgressView().padding()
            } else if hasNext {
                Button("Load more") {
                    let request = search
                    loading = true
                    error = nil
                    Task {
                        do { try await load(addon, request: request, next: page + 1) }
                        catch { if search == request { self.error = error.localizedDescription } }
                        if search == request { loading = false }
                    }
                }
                .buttonStyle(BrowseButton(color: Chika.ochre))
                .padding()
            } else if results.isEmpty, error == nil {
                Text("No manga found.").font(.archivo(15)).foregroundStyle(Chika.creamMuted).padding()
            }
        }
    }

    private func detail(_ manga: PlayerManga, addon: InstalledAddon) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                selection = nil
                error = nil
            } label: { Label("Back to results", systemImage: "chevron.left") }
                .buttonStyle(.plain)
                .help("Return to manga results")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 22) {
                        BrowseCover(manga: manga, client: addons.client(for: addon)).frame(width: 154)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(manga.fields.title.uppercased()).font(.anton(34))
                            if let authors = manga.fields.authors, !authors.isEmpty {
                                Text(authors.joined(separator: ", ")).font(.archivo(15))
                            }
                            KickerText(manga.fields.status, color: Chika.ochre)
                            if let tags = manga.fields.tags, !tags.isEmpty {
                                ScrollView(.horizontal) {
                                    HStack {
                                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                                            Text(tag).font(.archivo(11)).padding(.horizontal, 7).padding(.vertical, 4)
                                                .background(Chika.maroon, in: Capsule())
                                        }
                                    }
                                }
                                .scrollIndicators(.hidden)
                            }
                            if let description = manga.fields.description {
                                Text(description).font(.archivo(14)).foregroundStyle(Chika.creamMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    KickerText("Chapters")
                    if detailLoading { ProgressView() }
                    if !detailLoading, chapters.isEmpty, error == nil { Text("No chapters available.") }
                    LazyVStack(spacing: 6) {
                        ForEach(chapters, id: \.fields.key) { chapter in
                            ChapterRow(chapter: chapter, manga: manga, addon: addon, error: $error)
                        }
                    }
                }
                .padding(6)
            }
        }
    }

}

struct ChapterRow: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.openWindow) private var openWindow
    let chapter: PlayerChapter
    let manga: PlayerManga
    let addon: InstalledAddon
    @Binding var error: String?
    var isNext = false
    var onRead: () -> Void = {}

    var body: some View {
        let item = chapter.fields
        let number = item.chapter_number.map { "CH " + $0.formatted(.number.grouping(.never)) }
        let date = item.date_uploaded.map {
            Date(timeIntervalSince1970: Double($0)).formatted(date: .abbreviated, time: .omitted)
        }
        let groups = item.scanlators?.joined(separator: ", ")
        let title = number ?? item.title ?? "Chapter"
        let metadata = [date, groups, item.language, number == nil ? nil : item.title]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let id = addons.chapterID(source: addon.id, manga: manga, chapter: chapter)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.uppercased()).font(.anton(17))
                    if !metadata.isEmpty {
                        Text(metadata).font(.archivo(11)).foregroundStyle(Chika.creamMuted)
                    }
                }
                Spacer()
                if item.locked {
                    Image(systemName: "lock.fill")
                        .frame(width: 32, height: 32)
                        .foregroundStyle(Chika.creamMuted)
                        .accessibilityLabel("Locked")
                        .help("This chapter is locked by the source")
                } else if let url = addons.libraryURL(for: id) {
                    chapterButton("book.fill", label: "Read", id: "read-\(item.key)", color: Chika.ochre) {
                        onRead()
                        openWindow(id: "reader", value: url)
                    }
                } else if let progress = addons.downloads[id] {
                    let counts = progress.split(separator: "/").compactMap { Double($0) }
                    ZStack {
                        Circle().stroke(Chika.cream.opacity(0.15), lineWidth: 2)
                        if counts.count == 2, counts[1] > 0 {
                            Circle().trim(from: 0, to: counts[0] / counts[1])
                                .stroke(Chika.ochre, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        } else {
                            ProgressView().controlSize(.mini).tint(Chika.cream)
                        }
                    }
                    .padding(3).frame(width: 32, height: 32)
                    .accessibilityLabel("Downloading \(title), \(progress)")
                } else {
                    chapterButton("arrow.down", label: "Download", id: "download-\(item.key)", color: Chika.crimson) {
                        error = nil
                        Task {
                            do {
                                try await addons.download(chapter, manga: manga, addon: addon, library: library,
                                                          defaultRTL: settings.defaultRightToLeft)
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .overlay(alignment: .bottom) { Chika.cream.opacity(0.08).frame(height: 1) }
        .overlay(alignment: .leading) {
            if isNext { Chika.ochre.frame(width: 3).accessibilityHidden(true) }
        }
        .accessibilityValue(isNext ? "Next up" : "")
    }

    private func chapterButton(_ icon: String, label: String, id: String, color: Color,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color == Chika.ochre ? Chika.ink : Chika.cream)
                .frame(width: 32, height: 32)
                .background(color, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .help(label)
    }
}

struct BrowseCover: View {
    let title: String
    let url: String?
    var site: String? = nil
    let client: PlayerClient?
    private static let directImages = NSCache<NSString, NSImage>()

    init(manga: PlayerManga, client: PlayerClient) {
        self.init(title: manga.fields.title, url: manga.fields.cover, client: client)
    }

    init(title: String, url: String?, site: String? = nil, client: PlayerClient?) {
        self.title = title
        self.url = url
        self.site = site
        self.client = client
    }

    private struct ImageRequest: Equatable {
        let url, site: String?
        let client: ObjectIdentifier?
    }
    @State private var image: NSImage?
    @State private var finishedLoading = false

    var body: some View {
        let shape = RoundedCornerShape(cornerRadius: 4)
        Color.clear.aspectRatio(0.7, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } else if !finishedLoading, let url, !url.isEmpty {
                        Chika.inkSoft.overlay { Halftone(color: Chika.crimson, alpha: 0.18) }
                    } else {
                        GeneratedCover(title: title)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(Chika.ink, lineWidth: 3))
            .comicShadow(offset: 5, color: .black.opacity(0.70), corner: 4)
            .accessibilityHidden(true)
            .task(id: ImageRequest(url: url, site: site, client: client.map(ObjectIdentifier.init))) {
                image = nil
                finishedLoading = false
                defer {
                    if !Task.isCancelled { finishedLoading = true }
                }
                guard let url, !url.isEmpty else { return }
                if let client {
                    guard let data = try? await client.image(url), !Task.isCancelled else { return }
                    image = NSImage(data: data)
                } else if site == nil {
                    if let cached = Self.directImages.object(forKey: url as NSString) {
                        image = cached
                        return
                    }
                    guard let address = URL(string: url), address.scheme == "https" || address.scheme == "http",
                          let (data, response) = try? await URLSession.shared.data(from: address),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let loaded = NSImage(data: data), !Task.isCancelled else { return }
                    Self.directImages.countLimit = 96
                    Self.directImages.totalCostLimit = 16 * 1024 * 1024
                    Self.directImages.setObject(loaded, forKey: url as NSString, cost: data.count)
                    image = loaded
                }
            }
    }
}

struct BrowseSearch: View {
    let prompt: String
    var identifier = ""
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Chika.creamMuted)
            TextField(prompt, text: $text).textFieldStyle(.plain).accessibilityLabel(prompt)
                .accessibilityIdentifier(identifier.isEmpty ? prompt : identifier)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
            }
        }
        .font(.archivo(14))
        .padding(10)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
    }
}

struct BrowseButton: ButtonStyle {
    var color: Color = Chika.crimson
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.archivo(13, weight: 800))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(color == Chika.ochre ? Chika.ink : Chika.cream)
            .background(color, in: RoundedCornerShape(cornerRadius: 4))
            .comicShadow(offset: 2, corner: 4)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}

struct BrowseError: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.archivo(13)).foregroundStyle(Chika.cream)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Chika.inkSoft)
            .overlay(RoundedCornerShape(cornerRadius: 4).stroke(Chika.crimson, lineWidth: 1.5))
    }
}

struct AddonIcon: View {
    let url: String?
    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0) }) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else { Image(systemName: "books.vertical.fill").foregroundStyle(Chika.ochre) }
        }
        .frame(width: 34, height: 34)
        .background(Chika.ink)
        .clipShape(RoundedCornerShape(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
