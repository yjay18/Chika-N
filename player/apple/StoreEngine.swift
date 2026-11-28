import Foundation
import ChikaPlayerFFI

enum StoreEngine {
    private static let lookupQueue = DispatchQueue(label: "chika.store.anilist", qos: .utility)

    private static func json(_ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> UnsafeMutablePointer<CChar>?) throws -> Data {
        var error: UnsafeMutablePointer<CChar>?
        defer { chika_string_free(error) }
        guard let result = call(&error) else {
            throw PlayerError(message: error.map { String(cString: $0) } ?? "The store request failed.")
        }
        defer { chika_string_free(result) }
        return Data(String(cString: result).utf8)
    }

    static func build(_ input: Data) throws -> Data {
        try json { chika_store_build(String(decoding: input, as: UTF8.self), $0) }
    }

    static func lookup(cachePath: String, titles: [String]) async throws -> Data {
        let input = String(decoding: try JSONEncoder().encode(titles), as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            lookupQueue.async {
                continuation.resume(with: Result {
                    try json { chika_anilist_lookup(cachePath, input, $0) }
                })
            }
        }
    }

    static func match(names: [String], pageJSON: Data) throws -> [Data] {
        struct Matches: Decodable { let matches: [String] }
        let namesJSON = String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
        let output = try json {
            chika_store_match(namesJSON, String(decoding: pageJSON, as: UTF8.self), $0)
        }
        return try JSONDecoder().decode(Matches.self, from: output).matches.map { Data($0.utf8) }
    }
}
