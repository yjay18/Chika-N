import Foundation
import Combine

@MainActor
final class AddonStore: AddonCatalog {
    @Published var browseSourceID: String?
    @Published var browseQuery = ""
    @Published private(set) var downloads: [String: String] = [:]

    private let defaults = UserDefaults.standard
    private let mappingKey = "chika.downloadedChapters"

    func libraryURL(for id: String, in library: LibraryStore) -> URL? {
        guard let entry = defaults.dictionary(forKey: mappingKey)?[id] as? [String: String],
              let url = library.comics.first(where: { $0.lastPathComponent == entry["filename"] }),
              let revision = revision(of: url), revision == entry["revision"] else { return nil }
        return url
    }

    func download(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon,
                  library: LibraryStore) async throws {
        let id = chapterID(source: addon.id, manga: manga, chapter: chapter)
        guard downloads[id] == nil, libraryURL(for: id, in: library) == nil else { return }
        downloads[id] = "Preparing…"
        defer { downloads[id] = nil }

        let cbz = try await downloadToTemporaryCBZ(chapter, manga: manga, addon: addon) { done, total in
            self.downloads[id] = "\(done)/\(total)"
        }
        defer { try? FileManager.default.removeItem(at: cbz.deletingLastPathComponent()) }

        let url = try library.importDownloadedComic(from: cbz)
        if manga.fields.viewer == "RightToLeft" {
            ReadingProgress.set(url, page: 0, step: -1, total: 0, rtl: true)
        }
        var mapping = defaults.dictionary(forKey: mappingKey) ?? [:]
        mapping[id] = ["filename": url.lastPathComponent, "revision": revision(of: url) ?? ""]
        defaults.set(mapping, forKey: mappingKey)
    }

    private func revision(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(inode)/\(created.timeIntervalSince1970)/\(modified.timeIntervalSince1970)"
    }
}
