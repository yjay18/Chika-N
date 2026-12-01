import Foundation
import Combine

struct DownloadRecord: Codable, Identifiable {
    let id: String
    let siteID: String
    let mangaJSON: String
    let chapterJSON: String
    let chapterNumber: Double?
    let series: StoreSeries

    init(id: String, siteID: String, manga: PlayerManga, chapter: PlayerChapter, series: StoreSeries) {
        self.id = id
        self.siteID = siteID
        mangaJSON = manga.string
        chapterJSON = chapter.string
        chapterNumber = chapter.fields.chapter_number
        self.series = series
    }

    func next(in chapters: [PlayerChapter], current: PlayerChapter) -> PlayerChapter? {
        let available = chapters.filter { !$0.fields.locked && $0.fields.key != current.fields.key }
        if let number = chapterNumber,
           let next = available.filter({ ($0.fields.chapter_number ?? -.infinity) > number })
            .min(by: { ($0.fields.chapter_number ?? 0) < ($1.fields.chapter_number ?? 0) }) {
            return next
        }
        guard let index = chapters.firstIndex(where: { $0.fields.key == current.fields.key }) else { return nil }
        let numbers = chapters.compactMap { $0.fields.chapter_number }
        let ascending = numbers.first.flatMap { first in numbers.last.map { first < $0 } } ?? false
        let following = ascending ? Array(chapters.dropFirst(index + 1)) : Array(chapters.prefix(index).reversed())
        return following.first {
            !$0.fields.locked && (chapterNumber == nil || $0.fields.chapter_number == nil)
        }
    }
}

@MainActor
final class DownloadRecords: ObservableObject {
    static let shared = DownloadRecords()

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Chika-N", isDirectory: true).appendingPathComponent("downloads.json")
    @Published private(set) var all: [DownloadRecord] = []
    var bySeries: [String: [DownloadRecord]] { Dictionary(grouping: all) { $0.series.id } }

    private init() {
        all = (try? JSONDecoder().decode([DownloadRecord].self, from: Data(contentsOf: file))) ?? []
    }

    func save(_ record: DownloadRecord) throws {
        try write(all.filter { $0.id != record.id } + [record])
    }

    func remove(id: String) throws {
        guard all.contains(where: { $0.id == id }) else { return }
        try write(all.filter { $0.id != id })
    }

    private func write(_ records: [DownloadRecord]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: file, options: .atomic)
        all = records
    }
}
