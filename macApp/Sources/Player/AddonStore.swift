import Foundation
import Combine

@MainActor
final class AddonStore: AddonCatalog {
    @Published private(set) var downloads: [String: String] = [:]
    private let defaults = UserDefaults.standard
    /// The library window shows Browse instead of the library. Where Browse was (source, search) is
    /// kept here, so going back to the library and returning lands on the same results.
    @Published var browsing = false
    @Published var browseSourceID: String?
    @Published var browseQuery = ""

    func libraryURL(for id: String) -> URL? {
        guard let entry = defaults.dictionary(forKey: "chika.downloadedChapters")?[id] as? [String: String],
              let path = entry["path"], let fileID = entry["fileID"], let revision = entry["revision"] else { return nil }
        let url = URL(fileURLWithPath: path)
        guard ReadingProgress.revision(url) == revision, ReadingProgress.key(url) == fileID else { return nil }
        return url
    }

    func download(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon,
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
        await library.importComic(from: cbz) { url in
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
        guard imported else { throw PlayerError(message: "The chapter could not be copied into the library.") }
    }
}
