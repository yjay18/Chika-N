import Foundation
import Combine

@MainActor
final class ReleaseCheck: ObservableObject {
    struct Release: Codable {
        let tag_name: String
        let html_url: URL

        var version: String { String(tag_name.dropFirst("chika-n-v".count)) }
    }

    @Published private(set) var available: Release?
    private let defaults = UserDefaults.standard

    func check() async {
        let last = defaults.object(forKey: "chika.release.checked") as? Date
        if last.map({ Date().timeIntervalSince($0) >= 86400 }) ?? true {
            defaults.set(Date(), forKey: "chika.release.checked")
            let url = URL(string: "https://api.github.com/repos/yjay18/Chika-N/releases/latest")!
            if let (data, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200,
               (try? JSONDecoder().decode(Release.self, from: data)) != nil {
                defaults.set(data, forKey: "chika.release.latest")
            }
        }
        guard let data = defaults.data(forKey: "chika.release.latest"),
              let release = try? JSONDecoder().decode(Release.self, from: data),
              release.tag_name.hasPrefix("chika-n-v"), release.html_url.scheme == "https",
              release.html_url.host == "github.com",
              let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let installed = Self.components(current), let remote = Self.components(release.version),
              installed.lexicographicallyPrecedes(remote),
              defaults.string(forKey: "chika.release.dismissed") != release.version else { return }
        available = release
    }

    func dismiss() {
        defaults.set(available?.version, forKey: "chika.release.dismissed")
        available = nil
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
        }
        guard numbers.count == parts.count, !numbers.isEmpty else { return nil }
        var normalized = numbers
        while normalized.last == 0 { normalized.removeLast() }
        return normalized
    }
}
