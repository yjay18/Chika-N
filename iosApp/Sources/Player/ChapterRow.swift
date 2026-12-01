import SwiftUI

struct ChapterRow: View {
    let chapter: PlayerChapter
    let manga: PlayerManga
    let addon: InstalledAddon
    let series: StoreSeries
    var isNext = false
    let onRead: (URL) -> Void
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var downloadError: String?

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

                } else if let url = addons.libraryURL(for: id, in: library) {
                    chapterButton("book.fill", label: "Read", id: "read-\(item.key)", color: Chika.ochre) {
                        onRead(url)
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
                        downloadError = nil
                        Task {
                            do {
                                try await addons.download(chapter, manga: manga, addon: addon, series: series, library: library)
                            } catch { self.downloadError = error.localizedDescription }
                        }
                    }
                }
            }
            if let message = downloadError { BrowseError(message: message) }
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

    }
}

