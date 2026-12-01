import Foundation
import Combine

struct StoreCategory: Decodable, Identifiable {
    let name: String
    let count: Int

    var id: String { name }
}

struct StoreShelf: Decodable, Identifiable {
    let id, title: String
    let items: [StoreSeries]
    let listing: String?
}

struct StoreSeries: Codable, Identifiable {
    struct Cover: Codable, Equatable {
        let url: String
        let site: String?
    }

    let id, title, status: String
    let subtitle: String?
    let names, genres: [String]
    let cover: Cover?
    let description: String?
    let score, popularity, year, anilist_id: Int?
    let adult: Bool
    let sources: [StoreSourceRef]
}

struct StoreSourceRef: Codable {
    let site, site_name, manga_json: String
    let chapter_json, subtitle: String?

    var manga: PlayerManga? { try? PlayerManga(Data(manga_json.utf8)) }
    var chapter: PlayerChapter? { chapter_json.flatMap { try? PlayerChapter(Data($0.utf8)) } }
}

@MainActor
final class StoreModel: ObservableObject {
    typealias Source = (addon: InstalledAddon, manga: PlayerManga)

    private struct Recent: Codable {
        let series: StoreSeries
        let readAt: Date
    }

    private struct Follow: Codable {
        let series: StoreSeries
        let followedAt: Date
        var site: String
        var mangaJSON: String
        var highest: Double?
        var keys: Set<String> = []
        var lastCheck: Date?
        var newCount = 0
        var revision = UUID()
    }

    @Published private var recent: [Recent] = []
    @Published private var following: [Follow] = []
    private var followCheck: Task<Void, Never>?

    var personalShelves: [StoreShelf] {
        [
            StoreShelf(id: "continue", title: "Continue reading", items: recent.map(\.series), listing: nil),
            StoreShelf(id: "following", title: "Following", items: following.map(\.series), listing: nil)
        ].compactMap { shelf in
            let items = shelf.items.filter { allowAdult || !$0.adult }
            guard !items.isEmpty else { return nil }
            return StoreShelf(id: shelf.id, title: shelf.title, items: items, listing: nil)
        }
    }

    @Published private(set) var categories: [StoreCategory] = []
    @Published private(set) var siteRevision = 0
    @Published private(set) var shelves: [StoreShelf] = []
    @Published private(set) var searchResults: [StoreSeries] = []
    @Published private(set) var loading = false
    @Published private(set) var searching = false
    @Published var allowAdult = UserDefaults.standard.bool(forKey: "chika.store.adult") {
        didSet {
            UserDefaults.standard.set(allowAdult, forKey: "chika.store.adult")
            rebuild(search: false)
            rebuild(search: true)
        }
    }

    static let starter = ["en.weebcentral", "multi.mangadex", "en.asurascans", "en.flamecomics",
                          "multi.mangaball", "en.atsumaru", "multi.mangadotnet", "en.mangareadorg",
                          "en.tcbscans", "multi.webtoon"]

    private struct Output: Decodable {
        let shelves: [StoreShelf]
        let lookup: [String]
        let categories: [StoreCategory]?
    }

    private let catalog: AddonCatalog
    private let directory = URL.applicationSupportDirectory.appending(path: "Chika-N/store", directoryHint: .isDirectory)
    private var cachePath: String { directory.appending(path: "anilist.json").path }
    private var snapshots: [String: [String: Any]] = [:]
    private var searchSnapshots: [String: [String: Any]] = [:]
    private var refreshTask: Task<Void, Never>?
    private var enrichTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var installedRevision: [String] = []

    init(catalog: AddonCatalog) {
        self.catalog = catalog
        recent = load("recent") ?? []
        following = load("following") ?? []
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appending(path: "\(name).json")) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, as name: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: directory.appending(path: "\(name).json"), options: .atomic)
        } catch {
            NSLog("Could not save store %@: %@", name, error.localizedDescription)
        }
    }

    func removeRecent(_ series: StoreSeries) {
        recent.removeAll { $0.series.id == series.id }
        save(recent, as: "recent")
    }

    func followedSite(_ series: StoreSeries) -> String? {
        following.first { $0.series.id == series.id }?.site
    }

    func newChapterCount(_ series: StoreSeries) -> Int {
        following.first { $0.series.id == series.id }?.newCount ?? 0
    }

    func toggleFollow(_ series: StoreSeries, source: Source?, chapters: [PlayerChapter]?) {
        if let index = following.firstIndex(where: { $0.series.id == series.id }) {
            following.remove(at: index)
            save(following, as: "following")
        } else if let source {
            following.insert(Follow(series: series, followedAt: Date(), site: source.addon.id,
                                    mangaJSON: source.manga.string), at: 0)
            updateFollowSource(series, source: source, chapters: chapters)
        }
    }

    func updateFollowSource(_ series: StoreSeries, source: Source, chapters: [PlayerChapter]?) {
        guard let index = following.firstIndex(where: { $0.series.id == series.id }) else { return }
        var entry = following[index]
        if entry.site != source.addon.id || entry.mangaJSON != source.manga.string {
            entry.site = source.addon.id
            entry.mangaJSON = source.manga.string
            entry.highest = nil
            entry.keys = []
            entry.lastCheck = nil
            entry.newCount = 0
        }
        if let chapters {
            let unlocked = chapters.filter { !$0.fields.locked }
            if let highest = unlocked.compactMap(\.fields.chapter_number).max() {
                entry.highest = max(entry.highest ?? highest, highest)
            }
            entry.keys.formUnion(unlocked.map(\.fields.key))
            entry.newCount = 0
            entry.lastCheck = Date()
        }
        entry.revision = UUID()
        following[index] = entry
        save(following, as: "following")
    }

    private func checkFollowing(force: Bool) {
        if followCheck != nil, !force { return }
        let previous = followCheck
        previous?.cancel()
        followCheck = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            defer { if !Task.isCancelled { followCheck = nil } }
            let cutoff = Date().addingTimeInterval(-3600)
            let pending = following.filter { force || ($0.lastCheck ?? .distantPast) <= cutoff }
            for start in stride(from: 0, to: pending.count, by: 2) {
                guard !Task.isCancelled else { return }
                await withTaskGroup(of: (UUID, [PlayerChapter]?).self) { group in
                    for entry in pending[start..<min(start + 2, pending.count)] {
                        guard let addon = catalog.installed.first(where: { $0.id == entry.site }),
                              let manga = try? PlayerManga(Data(entry.mangaJSON.utf8)) else { continue }
                        let client = catalog.client(for: addon)
                        group.addTask {
                            let chapters: [PlayerChapter]? = try? await client.manga(manga).children("chapters")
                            return (entry.revision, chapters)
                        }
                    }
                    for await (revision, chapters) in group {
                        guard !Task.isCancelled else { return }
                        guard let index = following.firstIndex(where: { $0.revision == revision }) else { continue }
                        var entry = following[index]
                        entry.lastCheck = Date()
                        if let chapters {
                            let newKeys = chapters.filter { chapter in
                                guard !chapter.fields.locked else { return false }
                                if let number = chapter.fields.chapter_number, let highest = entry.highest {
                                    return number > highest
                                }
                                return !entry.keys.contains(chapter.fields.key)
                            }.map(\.fields.key)
                            entry.newCount = Set(newKeys).count
                        }
                        following[index] = entry
                        save(following, as: "following")
                    }
                }
            }
        }
    }

    func refreshAfterSettingsChange(_ id: String) async {
        guard catalog.settingsModified(id) > (snapshots[id]?["at"] as? Double ?? 0) else { return }
        await refresh()
    }

    func refresh(force: Bool = false) async {
        checkFollowing(force: force)
        let installed = catalog.installed
        let revision = installed.map { "\($0.id):\($0.entry.version):\(catalog.settingsModified($0.id))" }
        if !force, revision == installedRevision, let refreshTask {
            await refreshTask.value
            return
        }
        installedRevision = revision
        let previous = refreshTask
        previous?.cancel()
        let task = Task {
            loading = true
            defer { if !Task.isCancelled { loading = false; refreshTask = nil } }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            snapshots = [:]
            for addon in installed {
                if let data = try? Data(contentsOf: snapshotURL(addon.id)),
                   let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    snapshots[addon.id] = saved
                }
            }
            siteRevision += 1
            let (updates, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            rebuild(search: false)
            signal.yield()
            // AniList info keeps filling in after the sites are fetched; refresh() only waits for the sites.
            enrichTask?.cancel()
            enrichTask = Task { await self.enrich(search: false, updates: updates) }
            // A cancelled native request can finish in flight.
            await previous?.value
            guard !Task.isCancelled else { signal.finish(); return }
            await fetchSnapshots(installed, force: force, signal: signal)
            signal.finish()
        }
        refreshTask = task
        await task.value
    }

    func search(_ text: String) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = searchTask
        previous?.cancel()
        searchSnapshots = [:]
        searchResults = []
        searching = !query.isEmpty
        guard !query.isEmpty else { return }
        let installed = catalog.installed
        let task = Task {
            defer { if !Task.isCancelled { searching = false; searchTask = nil } }
            await previous?.value
            for batch in stride(from: 0, to: installed.count, by: 4) {
                guard !Task.isCancelled else { return }
                await withTaskGroup(of: (String, [Data]).self) { group in
                    for addon in installed[batch..<min(batch + 4, installed.count)] {
                        let client = catalog.client(for: addon)
                        group.addTask {
                            let entries = try? await client.results(query: query, listing: nil, page: 1).entries
                            return (addon.id, entries?.map(\.json) ?? [])
                        }
                    }
                    for await (id, entries) in group {
                        guard !Task.isCancelled else { return }
                        searchSnapshots[id] = ["lists": [["title": "Results", "entries": Self.objects(entries)]]]
                    }
                }
            }
            guard !Task.isCancelled else { return }
            rebuild(search: true)
            searching = false
            await enrich(search: true)
        }
        searchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The sites the store already saw this series on.
    func knownSources(for series: StoreSeries) -> [Source] {
        let installed = catalog.installed
        var sources = series.sources.compactMap { ref -> Source? in
            guard let addon = installed.first(where: { $0.id == ref.site }), let manga = ref.manga else { return nil }
            return (addon, manga)
        }
        if let entry = following.first(where: { $0.series.id == series.id }),
           let addon = installed.first(where: { $0.id == entry.site }),
           let manga = try? PlayerManga(Data(entry.mangaJSON.utf8)) {
            sources.removeAll { $0.addon.id == addon.id }
            sources.insert((addon, manga), at: 0)
        }
        return sources
    }

    /// Searches the other installed sites for the series' names (the first, then the second).
    func otherSources(for series: StoreSeries, excluding known: [Source]) async -> [Source] {
        let names = series.names.isEmpty ? [series.title] : series.names
        let others = catalog.installed.filter { addon in !known.contains { $0.addon.id == addon.id } }
        let found = await withTaskGroup(of: Source?.self, returning: [Source].self) { group in
            for addon in others {
                let client = catalog.client(for: addon)
                group.addTask {
                    for name in names.prefix(2) {
                        guard !Task.isCancelled else { return nil }
                        if let page = try? await client.results(query: name, listing: nil, page: 1),
                           let json = try? JSONSerialization.data(withJSONObject: [
                                "entries": Self.objects(page.entries.map(\.json)), "has_next_page": page.hasNext
                           ]),
                           let first = try? StoreEngine.match(names: names, pageJSON: json).first,
                           let manga = try? PlayerManga(first) {
                            return (addon, manga)
                        }
                    }
                    return nil
                }
            }
            var sources: [Source] = []
            for await source in group {
                if let source { sources.append(source) }
            }
            return sources
        }
        return found.sorted { $0.addon.entry.name.localizedStandardCompare($1.addon.entry.name) == .orderedAscending }
    }

    func lastRead(_ series: StoreSeries) -> Double? {
        UserDefaults.standard.dictionary(forKey: "chika.store.lastRead")?[series.id] as? Double
    }

    func markRead(_ series: StoreSeries, chapter: Double) {
        let defaults = UserDefaults.standard
        var chapters = defaults.dictionary(forKey: "chika.store.lastRead") ?? [:]
        chapters[series.id] = chapter
        defaults.set(chapters, forKey: "chika.store.lastRead")
        recent.removeAll { $0.series.id == series.id }
        recent.insert(Recent(series: series, readAt: Date()), at: 0)
        recent = Array(recent.prefix(50))
        save(recent, as: "recent")
    }

    func installStarter() async throws {
        let list = try await catalog.list(at: AddonCatalog.communityList)
        var firstError: Error?
        for id in Self.starter where !catalog.installed.contains(where: { $0.id == id }) {
            guard let entry = list.sources.first(where: { $0.id == id }) else { continue }
            do { try await catalog.install(entry, from: AddonCatalog.communityList) }
            catch { if firstError == nil { firstError = error } }
        }
        Task { await refresh() }
        if let firstError { throw firstError }
    }

    private func snapshotURL(_ id: String) -> URL { directory.appending(path: "\(id).json") }

    private func fetchSnapshots(_ installed: [InstalledAddon], force: Bool,
                                signal: AsyncStream<Void>.Continuation) async {
        let cutoff = Date().timeIntervalSince1970 - 6 * 60 * 60
        let stale = installed.filter {
            force || (snapshots[$0.id]?["at"] as? Double ?? 0) < max(cutoff, catalog.settingsModified($0.id))
        }
        for batch in stride(from: 0, to: stale.count, by: 3) {
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (String, Data?).self) { group in
                for addon in stale[batch..<min(batch + 3, stale.count)] {
                    let client = catalog.client(for: addon)
                    group.addTask { (addon.id, try? await Self.snapshot(client)) }
                }
                for await (id, data) in group {
                    guard !Task.isCancelled else { return }
                    guard let data, let snapshot = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    try? data.write(to: snapshotURL(id), options: .atomic)
                    snapshots[id] = snapshot
                    siteRevision += 1
                    rebuild(search: false)
                    signal.yield()
                }
            }
        }
        if !Task.isCancelled { loading = false }
    }

    nonisolated private static func snapshot(_ client: PlayerClient) async throws -> Data {
        let started = Date().timeIntervalSince1970
        struct Info: Decodable { let exports: [String]? }
        let info = try await client.info()
        var snapshot: [String: Any] = ["home": NSNull(), "lists": []]
        if try JSONDecoder().decode(Info.self, from: info).exports?.contains("get_home") == true,
           let data = try? await client.home(),
           let home = try? JSONSerialization.jsonObject(with: data) as? [String: Any], hasHomeEntries(home) {
            snapshot["home"] = home
        } else {
            guard let listing = try PlayerManga.objects("listings", in: info).first else {
                throw PlayerError(message: "This add-on has no store listing.")
            }
            let listingObject = try JSONSerialization.jsonObject(with: listing)
            let title = (listingObject as? [String: Any])?["name"] as? String
            let page = try await client.results(query: "", listing: listing, page: 1)
            snapshot["lists"] = [["title": title ?? "Popular", "entries": objects(page.entries.map(\.json)),
                                   "listing": listingObject]]
        }
        snapshot["at"] = started
        return try JSONSerialization.data(withJSONObject: snapshot)
    }

    nonisolated private static func hasHomeEntries(_ home: [String: Any]) -> Bool {
        let components = home["components"] as? [[String: Any]] ?? []
        return components.contains { component in
            guard let value = component["value"] as? [String: Any],
                  let (kind, payload) = value.first, kind != "Links", kind != "Filters",
                  let row = payload as? [String: Any],
                  let entries = row[kind == "ImageScroller" ? "links" : "entries"] as? [[String: Any]] else {
                return false
            }
            switch kind {
            case "BigScroller": return !entries.isEmpty
            case "MangaChapterList": return entries.contains { $0["manga"] is [String: Any] }
            default: return entries.contains { ($0["value"] as? [String: Any])?["Manga"] is [String: Any] }
            }
        }
    }

    nonisolated private static func objects(_ entries: [Data]) -> [Any] {
        entries.compactMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    func genre(_ name: String) -> [StoreSeries] {
        build(search: false, genre: name)?.shelves.flatMap(\.items) ?? []
    }

    func site(_ addon: InstalledAddon) -> [StoreShelf] {
        guard let row = snapshots[addon.id] else { return [] }
        return build(mode: "site", sites: [siteInput(addon, row)])?.shelves ?? []
    }

    func cards(_ entries: [PlayerManga], from addon: InstalledAddon) -> [StoreSeries] {
        let row = ["lists": [["title": "Results", "entries": Self.objects(entries.map(\.json))]]]
        return build(mode: "site", sites: [siteInput(addon, row)])?.shelves.first?.items ?? []
    }

    private func siteInput(_ addon: InstalledAddon, _ row: [String: Any]) -> [String: Any] {
        ["id": addon.id, "name": addon.entry.name, "adult": addon.entry.contentRating == 2,
         "home": row["home"] ?? NSNull(), "lists": row["lists"] ?? []]
    }

    private func build(search: Bool, genre: String? = nil) -> Output? {
        let rows = search ? searchSnapshots : snapshots
        let sites = catalog.installed.compactMap { addon in
            rows[addon.id].map { siteInput(addon, $0) }
        }
        return build(mode: search ? "search" : "home", sites: sites, genre: genre)
    }

    private func build(mode: String, sites: [[String: Any]], genre: String? = nil) -> Output? {
        var input: [String: Any] = ["mode": mode, "allow_adult": allowAdult,
                                    "anilist_cache": cachePath, "sites": sites]
        if let genre { input["genre"] = genre }
        guard let data = try? JSONSerialization.data(withJSONObject: input) else { return nil }
        return try? JSONDecoder().decode(Output.self, from: StoreEngine.build(data))
    }

    @discardableResult
    private func rebuild(search: Bool) -> [String] {
        guard let output = build(search: search) else { return [] }
        if search { searchResults = output.shelves.flatMap(\.items) }
        else {
            shelves = output.shelves
            categories = output.categories ?? []
        }
        return output.lookup
    }

    private func enrich(search: Bool, updates: AsyncStream<Void>? = nil) async {
        var events = updates?.makeAsyncIterator()
        let clock = ContinuousClock()
        var nextLookup = clock.now
        var rounds = 0
        while rounds < 20, !Task.isCancelled {
            let titles = rebuild(search: search)
            if titles.isEmpty {
                guard await events?.next() != nil else { return }
                continue
            }
            do {
                try await clock.sleep(until: nextLookup)
                try Task.checkCancellation()
            } catch { return }
            let currentTitles = rebuild(search: search)
            guard !currentTitles.isEmpty else { continue }
            _ = try? await StoreEngine.lookup(cachePath: cachePath, titles: Array(currentTitles.prefix(40)))
            guard !Task.isCancelled else { return }
            rebuild(search: search)
            nextLookup = clock.now.advanced(by: .seconds(30))
            rounds += 1
        }
    }
}
