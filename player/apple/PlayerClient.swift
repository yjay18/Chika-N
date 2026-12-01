import Foundation
import ChikaPlayerFFI

struct PlayerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct PlayerRecord<Fields: Decodable> {
    let json: Data
    let fields: Fields

    init(_ json: Data) throws {
        self.json = json
        fields = try JSONDecoder().decode(Fields.self, from: json)
    }

    var string: String { String(decoding: json, as: UTF8.self) }

    func children<T: Decodable>(_ key: String) throws -> [PlayerRecord<T>] {
        try Self.objects(key, in: json).map(PlayerRecord<T>.init)
    }

    static func objects(_ key: String, in data: Data) throws -> [Data] {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let value = object?[key], !(value is NSNull) else { return [] }
        guard let entries = value as? [[String: Any]] else {
            throw PlayerError(message: "Invalid add-on response for \(key).")
        }
        return try entries.map { try JSONSerialization.data(withJSONObject: $0) }
    }
}

struct MangaFields: Decodable {
    let key, title, status, content_rating, viewer: String
    let cover, description: String?
    let authors, artists, tags: [String]?
}

struct ChapterFields: Decodable {
    let key: String
    let title, language: String?
    let chapter_number, volume_number: Double?
    let date_uploaded: Int64?
    let scanlators: [String]?
    let locked: Bool
}

typealias PlayerManga = PlayerRecord<MangaFields>
typealias PlayerChapter = PlayerRecord<ChapterFields>

struct PlayerPage {
    let entries: [PlayerManga]
    let hasNext: Bool

    private struct Metadata: Decodable { let has_next_page: Bool }

    init(_ data: Data) throws {
        hasNext = try JSONDecoder().decode(Metadata.self, from: data).has_next_page
        entries = try PlayerManga.objects("entries", in: data).map(PlayerManga.init)
    }
}

final class PlayerClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "chika.addon", qos: .userInitiated)
    private let path: URL
    private let settingsPath: URL?
    private var handle: OpaquePointer?
    let covers = NSCache<NSString, NSData>()

    init(path: URL, settingsPath: URL? = nil) {
        self.path = path
        self.settingsPath = settingsPath
    }
    deinit { chika_source_free(handle) }

    private func perform<T>(_ work: @escaping (OpaquePointer) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if self.handle == nil {
                        let saved = try self.savedSettings()
                        let values = try Self.json(saved)
                        self.handle = try Self.checked { chika_source_open_with_settings(self.path.path, values, $0) }
                    }
                    guard let handle = self.handle else { throw PlayerError(message: "Add-on could not open.") }
                    return try work(handle)
                })
            }
        }
    }

    private static func checked<T>(_ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> T?) throws -> T {
        var error: UnsafeMutablePointer<CChar>?
        defer { chika_string_free(error) }
        guard let result = call(&error) else {
            throw PlayerError(message: error.map { String(cString: $0) } ?? "The add-on request failed.")
        }
        return result
    }

    private static func string(_ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> UnsafeMutablePointer<CChar>?) throws -> String {
        let result = try checked(call)
        defer { chika_string_free(result) }
        return String(cString: result)
    }

    private static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), as: UTF8.self)
    }

    private func savedSettings() throws -> [String: Any] {
        guard let settingsPath, FileManager.default.fileExists(atPath: settingsPath.path) else { return [:] }
        let data = try Data(contentsOf: settingsPath)
        guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlayerError(message: "Invalid saved add-on settings.")
        }
        return values
    }

    // Called on the same queue as native requests and settings mutations.
    private func persist(_ values: [String: Any]) throws {
        guard let settingsPath else { throw PlayerError(message: "Add-on settings storage is unavailable.") }
        do {
            try FileManager.default.createDirectory(at: settingsPath.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(Self.json(values).utf8).write(to: settingsPath, options: .atomic)
            covers.removeAllObjects()
        } catch {
            chika_source_free(handle)
            handle = nil
            throw error
        }
    }

    func settings() async throws -> [[String: Any]] {
        try await perform { handle in
            let json = try Self.string { chika_source_settings(handle, $0) }
            return try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] ?? []
        }
    }

    func setSetting(_ key: String, value: Any) async throws {
        try await perform { handle in
            var values = try self.savedSettings()
            let json = try Self.json(value)
            _ = try Self.string { chika_source_set_setting(handle, key, json, $0) }
            values[key] = value
            try self.persist(values)
        }
    }

    func notifySetting(_ notification: String) async throws {
        try await perform { handle in
            let values = try self.savedSettings()
            _ = try Self.string { chika_source_notify(handle, notification, $0) }
            try self.persist(values)
        }
    }

    func webLogin(_ key: String, cookies: [String: String]) async throws -> Bool {
        try await perform { handle in
            var values = try self.savedSettings()
            let json = try Self.json(cookies)
            let accepted = try Self.string { chika_source_web_login(handle, key, json, $0) } == "true"
            if accepted {
                values[key] = cookies
                try self.persist(values)
            }
            return accepted
        }
    }

    func basicLogin(_ key: String, username: String, password: String) async throws -> Bool {
        try await perform { handle in
            var values = try self.savedSettings()
            let json = try Self.string { chika_source_basic_login(handle, key, username, password, $0) }
            guard json != "null" else { return false }
            values[key] = try JSONSerialization.jsonObject(with: Data(json.utf8))
            try self.persist(values)
            return true
        }
    }

    func info() async throws -> Data {
        try await perform { handle in Data(try Self.string { chika_source_info(handle, $0) }.utf8) }
    }

    func home() async throws -> Data {
        try await perform { handle in Data(try Self.string { chika_source_home(handle, $0) }.utf8) }
    }

    func results(query: String, listing: Data?, page: Int32) async throws -> PlayerPage {
        try Task.checkCancellation()
        return try await perform { handle in
            let json = try Self.string { error in
                if let listing, query.isEmpty {
                    return chika_source_listing(handle, String(decoding: listing, as: UTF8.self), page, error)
                }
                return chika_source_search(handle, query, page, error)
            }
            return try PlayerPage(Data(json.utf8))
        }
    }

    func manga(_ manga: PlayerManga) async throws -> PlayerManga {
        try await perform { handle in
            try PlayerManga(Data(Self.string { chika_source_manga(handle, manga.string, $0) }.utf8))
        }
    }

    func image(_ url: String) async throws -> Data {
        try Task.checkCancellation()
        if let cached = covers.object(forKey: url as NSString) { return cached as Data }
        return try await perform { handle in
            if let cached = self.covers.object(forKey: url as NSString) { return cached as Data }
            var length = 0
            let bytes = try Self.checked { chika_source_image(handle, url, &length, $0) }
            defer { chika_bytes_free(bytes, length) }
            let data = Data(bytes: bytes, count: length)
            self.covers.totalCostLimit = 48 * 1024 * 1024
            self.covers.setObject(data as NSData, forKey: url as NSString, cost: length)
            return data
        }
    }

    private final class ProgressBox {
        let update: @MainActor (Int, Int) -> Void
        init(_ update: @escaping @MainActor (Int, Int) -> Void) { self.update = update }
    }

    func download(_ manga: PlayerManga, chapter: PlayerChapter, into directory: URL,
                  progress: @escaping @MainActor (Int, Int) -> Void) async throws -> URL {
        try await perform { handle in
            let box = Unmanaged.passRetained(ProgressBox(progress))
            defer { box.release() }
            let path = try Self.string {
                chika_source_download(handle, manga.string, chapter.string, directory.path, { context, done, total in
                    guard let context else { return }
                    let update = Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue().update
                    Task { @MainActor in update(Int(done), Int(total)) }
                }, box.toOpaque(), $0)
            }
            return URL(fileURLWithPath: path)
        }
    }
}
