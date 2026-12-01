import SwiftUI

@MainActor
final class NextChapter: ObservableObject {
    @Published private(set) var state: State = .hidden

    enum State {
        case hidden, searching, caughtUp, failed
        case chapter(id: String, title: String)
    }

    private var download: (() async throws -> Void)?
    private var lookup: ((String) -> URL?)?
    private var search: (() async -> Void)?
    private var candidate: State?

    func prepare(record: DownloadRecord?, addons: AddonCatalog, store: StoreModel,
                 lookup: @escaping (String) -> URL?,
                 download: @escaping (PlayerChapter, PlayerManga, InstalledAddon, StoreSeries) async throws -> Void) async {
        guard let record else { return }
        if let number = record.chapterNumber { store.markRead(record.series, chapter: number) }
        self.lookup = lookup
        search = { [weak self] in
            guard let self else { return }
            self.state = .searching
            do {
                guard let addon = addons.installed.first(where: { $0.id == record.siteID }) else {
                    self.state = .failed
                    return
                }
                let manga = try PlayerManga(Data(record.mangaJSON.utf8))
                let current = try PlayerChapter(Data(record.chapterJSON.utf8))
                let detail = try await addons.client(for: addon).manga(manga)
                let chapters: [PlayerChapter] = try detail.children("chapters")
                guard !Task.isCancelled else { return }
                guard let chapter = record.next(in: chapters, current: current) else {
                    self.state = .caughtUp
                    return
                }
                let id = addons.chapterID(source: addon.id, manga: manga, chapter: chapter)
                let title = chapter.fields.chapter_number.map { "CH " + $0.formatted(.number.grouping(.never)) }
                    ?? chapter.fields.title ?? "CHAPTER"
                self.candidate = .chapter(id: id, title: title)
                self.download = { try await download(chapter, manga, addon, record.series) }
                await self.prefetch()
            } catch {
                if !Task.isCancelled { self.state = .failed }
            }
        }
        await search?()
    }

    var hasRecord: Bool {
        if case .hidden = state { return false }
        return true
    }

    var readyURL: URL? {
        guard case .chapter(let id, _) = state else { return nil }
        return lookup?(id)
    }

    private func prefetch() async {
        guard let candidate, case .chapter(let id, _) = candidate else { return }
        state = candidate
        if lookup?(id) == nil {
            do { try await download?() }
            catch { if !Task.isCancelled { state = .failed } }
        }
    }

    @ViewBuilder
    func control(downloads: [String: String], open: @escaping (URL) -> Void) -> some View {
        switch state {
        case .hidden:
            EmptyView()
        case .searching:
            ProgressView().tint(Chika.ochre)
        case .caughtUp:
            Text("You're caught up").font(.archivo(13)).foregroundStyle(Chika.creamMuted)
        case .failed:
            Button("Retry") { [self] in
                state = .searching
                Task {
                    if candidate != nil { await prefetch() }
                    else { await search?() }
                }
            }
            .buttonStyle(BrowseButton())
            .accessibilityIdentifier("nextChapter")
        case .chapter(let id, let title):
            let progress = downloads[id]
            Button(progress ?? (readyURL == nil ? "Retry" : "NEXT · \(title)")) { [self] in
                if let url = readyURL { open(url) }
                else { Task { await prefetch() } }
            }
            .buttonStyle(BrowseButton(color: Chika.ochre))
            .disabled(progress != nil)
            .accessibilityIdentifier("nextChapter")
        }
    }
}
