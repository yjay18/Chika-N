import SwiftUI

struct ChapterRow: View {
    let chapter: PlayerChapter
    let manga: PlayerManga
    let addon: InstalledAddon
    let onRead: (URL) -> Void
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var downloadError: String?

    var body: some View {
        let item = chapter.fields
        let number = item.chapter_number.map { "Ch " + $0.formatted(.number.grouping(.never)) }
        let date = item.date_uploaded.map { Date(timeIntervalSince1970: Double($0)).formatted(date: .abbreviated, time: .omitted) }
        let scanlators = item.scanlators?.joined(separator: ", ")
        let title = [number, item.title, date, item.language, scanlators].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let id = addons.chapterID(source: addon.id, manga: manga, chapter: chapter)
        VStack(alignment: .leading) {
            HStack {
                Text(title.isEmpty ? "Chapter" : title).font(.archivo(14))
                Spacer()
                if item.locked {
                    Button {} label: { Label("Locked", systemImage: "lock.fill") }
                        .buttonStyle(.plain).foregroundStyle(Chika.creamMuted).disabled(true)
                } else if let url = addons.libraryURL(for: id, in: library) {
                    Button("Read") { onRead(url) }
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
                        downloadError = nil
                        Task {
                            do {
                                try await addons.download(chapter, manga: manga, addon: addon, library: library)
                            } catch { downloadError = error.localizedDescription }
                        }
                    }
                    .buttonStyle(BrowseButton()).accessibilityIdentifier("download-\(item.key)")
                }
            }
            if let message = downloadError { BrowseError(message: message) }
        }
        .padding(10)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
    }
}

