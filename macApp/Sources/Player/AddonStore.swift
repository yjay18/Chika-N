import Foundation
import Combine

@MainActor
final class AddonStore: AddonCatalog {
    @Published private(set) var downloads: [String: String] = [:]
    static func record(for url: URL) -> DownloadRecord? {
        DownloadRecords.shared.all.first { libraryURL(for: $0.id)?.standardizedFileURL == url.standardizedFileURL }
    }

    func record(for url: URL) -> DownloadRecord? { Self.record(for: url) }

    private let defaults = UserDefaults.standard
    /// The library window shows the store instead of the library.
    @Published var browsing = false

    func libraryURL(for id: String) -> URL? { Self.libraryURL(for: id) }

    private static func libraryURL(for id: String) -> URL? {
        guard let entry = UserDefaults.standard.dictionary(forKey: "chika.downloadedChapters")?[id] as? [String: String],
              let path = entry["path"], let fileID = entry["fileID"], let revision = entry["revision"] else { return nil }
        let url = URL(fileURLWithPath: path)
        guard ReadingProgress.revision(url) == revision, ReadingProgress.key(url) == fileID else { return nil }
        return url
    }

    func download(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon, series: StoreSeries,
                  library: LibraryStore, defaultRTL: Bool) async throws {
        let id = chapterID(source: addon.id, manga: manga, chapter: chapter)
        guard downloads[id] == nil, libraryURL(for: id) == nil else { return }
        downloads[id] = "Preparing…"
        defer { downloads[id] = nil }
        let cbz = try await downloadToTemporaryCBZ(chapter, manga: manga, addon: addon) { done, total in
            guard self.downloads[id] != nil else { return }
            self.downloads[id] = "\(done)/\(total)"
        }
        defer { try? FileManager.default.removeItem(at: cbz.deletingLastPathComponent()) }
        var imported = false
        var recordError: Error?
        await library.importComic(from: cbz) { url in
            do {
                try DownloadRecords.shared.save(.init(id: id, siteID: addon.id, manga: manga, chapter: chapter, series: series))
            } catch {
                recordError = error
                library.delete(url)
                return
            }
            let viewer = manga.fields.viewer
            if ["RightToLeft", "Webtoon", "Vertical"].contains(viewer) {
                let rtl = viewer == "RightToLeft" || defaultRTL
                let mode: ReadingMode = viewer == "RightToLeft" ? .panels : .scroll
                ReadingProgress.set(url, page: 0, step: -1, total: 0, rtl: rtl, mode: mode.rawValue)
            }
            var mapping = self.defaults.dictionary(forKey: "chika.downloadedChapters") ?? [:]
            mapping[id] = ["path": url.path, "fileID": ReadingProgress.key(url), "revision": ReadingProgress.revision(url) ?? ""]
            self.defaults.set(mapping, forKey: "chika.downloadedChapters")
            imported = true
        }.value
        if let recordError { throw recordError }
        guard imported else { throw PlayerError(message: "The chapter could not be copied into the library.") }
    }
}
