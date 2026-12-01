import SwiftUI

struct DownloadedSeries: Identifiable {
    struct Chapter: Identifiable {
        let record: DownloadRecord
        let url: URL
        let progress: Progress?

        var id: String { record.id }
        var finished: Bool { progress.map { $0.total > 0 && $0.page >= $0.total - 1 } ?? false }
        var unread: Bool { progress.map { $0.page == 0 && $0.step < 0 && !finished } ?? true }
        var title: String {
            let chapter = try? PlayerChapter(Data(record.chapterJSON.utf8))
            return chapter?.fields.title ?? url.deletingPathExtension().lastPathComponent
        }
    }

    let series: StoreSeries
    let chapters: [Chapter]
    var id: String { series.id }
    var unreadCount: Int { chapters.filter(\.unread).count }

    static func grouped(_ records: [DownloadRecord], comics: [URL],
                        resolve: (String) -> URL?, progress: (URL) -> Progress?) -> [DownloadedSeries] {
        let positions = Dictionary(comics.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let chapters = records.compactMap { record -> Chapter? in
            guard let url = resolve(record.id), positions[url] != nil else { return nil }
            return Chapter(record: record, url: url, progress: progress(url))
        }
        let groups = Dictionary(grouping: chapters) { $0.record.series.id }
        return groups.values.compactMap { chapters -> (Int, DownloadedSeries)? in
            guard let first = chapters.min(by: { positions[$0.url, default: Int.max] < positions[$1.url, default: Int.max] }),
                  let position = positions[first.url] else { return nil }
            let ordered = chapters.sorted {
                ($0.record.chapterNumber ?? .infinity, $0.title, $0.id)
                    < ($1.record.chapterNumber ?? .infinity, $1.title, $1.id)
            }
            return (position, DownloadedSeries(series: first.record.series, chapters: ordered))
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

struct DownloadSeriesCard: View {
    @EnvironmentObject private var addons: AddonStore
    let group: DownloadedSeries

    var body: some View {
        let cover = group.series.cover
        let addon = addons.installed.first { $0.id == cover?.site }
        VStack(alignment: .leading, spacing: 6) {
            BrowseCover(title: group.series.title, url: cover?.url, site: cover?.site,
                        client: addon.map { addons.client(for: $0) })
            Text(group.series.title)
                .font(.archivo(14, weight: 800)).foregroundStyle(Chika.cream)
                .lineLimit(2)
            Text("\(group.chapters.count) \(group.chapters.count == 1 ? "chapter" : "chapters") · \(group.unreadCount) unread")
                .font(.archivo(12)).foregroundStyle(Chika.creamMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct DownloadSeriesShelf: View {
    let group: DownloadedSeries?
    let open: (URL) -> Void
    let delete: (URL) -> Void
    @State private var deletingFinished = false
    @State private var pendingChapter: DownloadedSeries.Chapter?

    var body: some View {
        let finished = group?.chapters.filter(\.finished) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(group?.series.title ?? "Downloads")
                        .font(.anton(24)).foregroundStyle(Chika.cream)
                    Spacer()
                    Button("Delete Finished", role: .destructive) { deletingFinished = true }
                        .disabled(finished.isEmpty)
                        .accessibilityIdentifier("deleteFinished")
                }
                if let group {
                    ForEach(Array(group.chapters.enumerated()), id: \.element.id) { index, chapter in
                        HStack {
                            Button { open(chapter.url) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(chapter.title).foregroundStyle(Chika.cream)
                                    Text(progressLabel(chapter)).foregroundStyle(Chika.creamMuted)
                                        .font(.archivo(12))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("serieschapter-\(index)")
                            Button(role: .destructive) { pendingChapter = chapter } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("Delete \(chapter.title)")
                        }
                    }
                } else {
                    Text("No downloaded chapters").foregroundStyle(Chika.creamMuted)
                }
            }
            .padding(20)
        }
        .background(Chika.ink.ignoresSafeArea())
        .alert("Delete finished chapters?", isPresented: $deletingFinished) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Finished", role: .destructive) { finished.forEach { delete($0.url) } }
        } message: {
            Text("Finished chapters in this series will be removed from this device.")
        }
        .alert("Delete chapter?", isPresented: Binding(
            get: { pendingChapter != nil },
            set: { if !$0 { pendingChapter = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingChapter = nil }
            Button("Delete", role: .destructive) {
                if let pendingChapter, group?.chapters.contains(where: { $0.id == pendingChapter.id }) == true {
                    delete(pendingChapter.url)
                }
                pendingChapter = nil
            }
        }
    }

    private func progressLabel(_ chapter: DownloadedSeries.Chapter) -> String {
        if chapter.finished { return "Finished" }
        if chapter.unread { return "Unread" }
        guard let progress = chapter.progress, progress.total > 0 else { return "In progress" }
        return "Page \(progress.page + 1) of \(progress.total)"
    }
}
