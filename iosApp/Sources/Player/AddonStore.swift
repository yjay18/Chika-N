import Foundation
import Combine

@MainActor
final class AddonStore: AddonCatalog {
    @Published private(set) var downloads: [String: String] = [:]

    static func record(for url: URL) -> DownloadRecord? {
        guard let revision = revision(of: url) else { return nil }
        let mapping = UserDefaults.standard.dictionary(forKey: mappingKey)
        return DownloadRecords.shared.all.first {
            guard let entry = mapping?[$0.id] as? [String: String] else { return false }
            return entry["filename"] == url.lastPathComponent && entry["revision"] == revision
        }
    }

    private let defaults = UserDefaults.standard
    private static let mappingKey = "chika.downloadedChapters"

    func libraryURL(for id: String, in library: LibraryStore) -> URL? {
        guard let entry = defaults.dictionary(forKey: Self.mappingKey)?[id] as? [String: String],
              let url = library.comics.first(where: { $0.lastPathComponent == entry["filename"] }),
              let revision = Self.revision(of: url), revision == entry["revision"] else { return nil }
        return url
    }

    func download(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon, series: StoreSeries,
                  library: LibraryStore) async throws {
        let id = chapterID(source: addon.id, manga: manga, chapter: chapter)
        guard downloads[id] == nil, libraryURL(for: id, in: library) == nil else { return }
        downloads[id] = "Preparing…"
        defer { downloads[id] = nil }

        let cbz = try await downloadToTemporaryCBZ(chapter, manga: manga, addon: addon) { done, total in
            guard self.downloads[id] != nil else { return }
            self.downloads[id] = "\(done)/\(total)"
        }
        defer { try? FileManager.default.removeItem(at: cbz.deletingLastPathComponent()) }

        let url = try library.importDownloadedComic(from: cbz)
        do {
            try DownloadRecords.shared.save(.init(id: id, siteID: addon.id, manga: manga, chapter: chapter, series: series))
        } catch {
            library.delete(url)
            throw error
        }
        let viewer = manga.fields.viewer
        if viewer == "RightToLeft" || viewer == "Webtoon" || viewer == "Vertical" {
            ReadingProgress.set(url, page: 0, step: -1, total: 0,
                                rtl: viewer == "RightToLeft" || ReadingPrefs.defaultRightToLeft,
                                scroll: viewer != "RightToLeft")
        }
        var mapping = defaults.dictionary(forKey: Self.mappingKey) ?? [:]
        mapping[id] = ["filename": url.lastPathComponent, "revision": Self.revision(of: url) ?? ""]
        defaults.set(mapping, forKey: Self.mappingKey)
    }

    private static func revision(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(inode)/\(created.timeIntervalSince1970)/\(modified.timeIntervalSince1970)"
    }
}
