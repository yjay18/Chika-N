import SwiftUI

struct ChapterRow: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.openWindow) private var openWindow
    let chapter: PlayerChapter
    let manga: PlayerManga
    let addon: InstalledAddon
    let series: StoreSeries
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
                                try await addons.download(chapter, manga: manga, addon: addon, series: series, library: library,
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
