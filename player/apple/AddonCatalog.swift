import Foundation
import Combine

struct AddonEntry: Codable, Identifiable {
    let id, name: String
    let version: UInt32
    let iconURL: String?
    let downloadURL: String
    let languages: [String]
    let contentRating: Int?
    let baseURL: String?
}

struct InstalledAddon: Codable, Identifiable {
    let entry: AddonEntry
    let listURL: URL
    var id: String { entry.id }
}

struct AddonList: Decodable {
    let name: String
    let sources: [AddonEntry]
}

@MainActor
class AddonCatalog: ObservableObject {
    @Published private(set) var listURLs: [URL]
    @Published private(set) var installed: [InstalledAddon]
    @Published private(set) var busy: Set<String> = []
    private var clients: [String: PlayerClient] = [:]
    private let defaults = UserDefaults.standard
    private let directory = URL.applicationSupportDirectory.appending(path: "Chika-N/addons", directoryHint: .isDirectory)
    private var index: URL { directory.appending(path: "index.json") }

    /// The list Chika-N starts with: it ships outside the App Store. Added on first launch only, so
    /// removing it sticks (the key then holds an empty list).
    static let communityList = URL(string: "https://aidoku-community.github.io/sources/index.min.json")!

    init() {
        if UserDefaults.standard.object(forKey: "chika.addonLists") == nil {
            UserDefaults.standard.set([Self.communityList.absoluteString], forKey: "chika.addonLists")
        }
        listURLs = UserDefaults.standard.stringArray(forKey: "chika.addonLists")?.compactMap { URL(string: $0) } ?? []
        let index = directory.appending(path: "index.json")
        installed = (try? JSONDecoder().decode([InstalledAddon].self, from: Data(contentsOf: index))) ?? []
    }

    private func webURL(_ text: String, relativeTo base: URL? = nil) throws -> URL {
        guard let url = URL(string: text, relativeTo: base)?.absoluteURL,
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw PlayerError(message: "Enter an HTTP or HTTPS URL.")
        }
        return url
    }

    private func fetch(_ url: URL) async throws -> (Data, URL) {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PlayerError(message: "Request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        return (data, response.url ?? url)
    }

    func list(at url: URL) async throws -> AddonList {
        let endpoint = url.lastPathComponent.hasSuffix(".json") ? url : url.appending(path: "index.min.json")
        let (data, base) = try await fetch(endpoint)
        let list = try JSONDecoder().decode(AddonList.self, from: data)
        return AddonList(name: list.name, sources: try list.sources.map { entry in
            AddonEntry(id: entry.id, name: entry.name, version: entry.version,
                       iconURL: entry.iconURL.flatMap { try? webURL($0, relativeTo: base).absoluteString },
                       downloadURL: try webURL(entry.downloadURL, relativeTo: base).absoluteString,
                       languages: entry.languages, contentRating: entry.contentRating, baseURL: entry.baseURL)
        })
    }

    func addList(_ text: String) async throws -> (URL, AddonList) {
        let url = try webURL(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let list = try await list(at: url)
        if !listURLs.contains(url) {
            listURLs.append(url)
            defaults.set(listURLs.map(\.absoluteString), forKey: "chika.addonLists")
        }
        return (url, list)
    }

    private func package(_ id: String) -> URL { directory.appending(path: "\(id).aix") }

    private func settingsFile(_ id: String) -> URL {
        directory.deletingLastPathComponent().appending(path: "settings").appending(path: "\(id).json")
    }

    func settingsModified(_ id: String) -> Double {
        let values = try? settingsFile(id).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    func client(for addon: InstalledAddon) -> PlayerClient {
        if let client = clients[addon.id] { return client }
        let client = PlayerClient(path: package(addon.id), settingsPath: settingsFile(addon.id))
        clients[addon.id] = client
        return client
    }

    func install(_ entry: AddonEntry, from list: URL) async throws {
        guard !entry.id.isEmpty, entry.id.utf8.count <= 200,
              entry.id.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) ||
                  (97...122).contains(byte) || [45, 46, 95].contains(byte)
              }) else { throw PlayerError(message: "Invalid add-on ID.") }
        guard busy.insert(entry.id).inserted else { return }
        defer { busy.remove(entry.id) }
        let (data, _) = try await fetch(webURL(entry.downloadURL))
        let staging = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).aix")
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging)
        struct Identity: Decodable { let id: String; let version: UInt32 }
        let info = try await PlayerClient(path: staging).info()
        let identity = try JSONDecoder().decode(Identity.self, from: info)
        guard identity.id == entry.id, identity.version == entry.version else {
            throw PlayerError(message: "The downloaded add-on does not match its list entry.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = package(entry.id)
        let previous = try? Data(contentsOf: destination)
        let next = (installed.filter { $0.id != entry.id } + [InstalledAddon(entry: entry, listURL: list)])
            .sorted { $0.entry.name.localizedStandardCompare($1.entry.name) == .orderedAscending }
        try data.write(to: destination, options: .atomic)
        do {
            try JSONEncoder().encode(next).write(to: index, options: .atomic)
        } catch {
            if let previous { try previous.write(to: destination, options: .atomic) }
            else { try FileManager.default.removeItem(at: destination) }
            throw error
        }
        clients[entry.id] = nil
        installed = next
    }

    func remove(_ addon: InstalledAddon) throws {
        guard !busy.contains(addon.id) else { return }
        let next = installed.filter { $0.id != addon.id }
        try JSONEncoder().encode(next).write(to: index, options: .atomic)
        let destination = package(addon.id)
        let settings = settingsFile(addon.id)
        let backup = settings.deletingLastPathComponent().appending(path: UUID().uuidString)
        let hasSettings = FileManager.default.fileExists(atPath: settings.path)
        do {
            if hasSettings { try FileManager.default.moveItem(at: settings, to: backup) }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
        } catch {
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.moveItem(at: backup, to: settings)
            }
            try JSONEncoder().encode(installed).write(to: index, options: .atomic)
            throw error
        }
        if hasSettings { try? FileManager.default.removeItem(at: backup) }
        clients[addon.id] = nil
        installed = next
    }

    func chapterID(source: String, manga: PlayerManga, chapter: PlayerChapter) -> String {
        [source, manga.fields.key, chapter.fields.key].map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// The caller owns the temporary directory after a successful download.
    func downloadToTemporaryCBZ(_ chapter: PlayerChapter, manga: PlayerManga, addon: InstalledAddon,
                                progress: @escaping @MainActor (Int, Int) -> Void) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            return try await client(for: addon).download(manga, chapter: chapter, into: directory, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func removeList(_ url: URL) {
        listURLs.removeAll { $0 == url }
        defaults.set(listURLs.map(\.absoluteString), forKey: "chika.addonLists")
    }
}
