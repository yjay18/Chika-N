import SwiftUI

struct BrowseView: View {
    var backLabel = "Back to library"

    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.dismiss) private var dismiss
    @State private var loadedSearch: Search?
    @State private var listing: Data?
    @State private var results: [PlayerManga] = []
    @State private var hasNext = false
    @State private var page: Int32 = 0
    @State private var loading = false
    @State private var error: String?
    @State private var selection: PlayerManga?
    @State private var managing = false
    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    private var selected: InstalledAddon? {
        addons.installed.first { $0.id == addons.browseSourceID } ?? addons.installed.first
    }

    private struct Search: Equatable {
        let id: String?
        let version: UInt32?
        let query: String
    }

    private var search: Search {
        Search(id: selected?.id, version: selected?.entry.version,
               query: addons.browseQuery.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Button { dismiss() } label: { ChikaWordmark() }
                    .buttonStyle(.plain)
                    .accessibilityLabel(backLabel)
                    .accessibilityIdentifier("browseBack")
                OchreBadge(text: "Browse")
                if let selected {
                    sources
                    BrowseSearch(prompt: "Search \(selected.entry.name)", identifier: "browseSearch",
                                 text: $addons.browseQuery)
                    if let error { BrowseError(message: error) }
                    resultGrid(selected)
                } else {
                    VStack(spacing: 14) {
                        Text("NO ADD-ONS YET").font(.anton(32))
                        Text("Pick the sites you want from the community list to start browsing.")
                            .font(.archivo(15)).foregroundStyle(Chika.creamMuted)
                            .multilineTextAlignment(.center)
                        Button("Choose add-ons") { managing = true }
                            .buttonStyle(BrowseButton())
                            .accessibilityIdentifier("addSourceList")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 18).padding(.top, 20)
            .background {
                ZStack(alignment: .topTrailing) {
                    settings.ground
                    Halftone(color: Chika.crimson, alpha: 0.05)
                    StarburstShape().fill(Chika.crimson.opacity(0.14)).frame(width: 180, height: 180)
                }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: Binding(
                get: { selection != nil },
                set: { if !$0 { selection = nil } }
            )) {
                if let selection, let selected {
                    MangaDetailView(manga: selection, addon: selected)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
        }
        .foregroundStyle(Chika.cream)
        .tint(Chika.ochre)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $managing) { ManageAddonsView() }
        .task(id: search) {
            let request = search
            results = []
            listing = nil
            error = nil
            page = 0
            hasNext = false
            loading = selected != nil
            guard let selected else { return }
            do {
                if !request.query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                try await load(selected, request: request, next: 1)
            } catch {
                if !Task.isCancelled, search == request { self.error = error.localizedDescription }
            }
            if !Task.isCancelled, search == request { loading = false }
        }
    }

    private var sources: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(addons.installed) { addon in
                    Button { addons.browseSourceID = addon.id } label: {
                        HStack(spacing: 8) {
                            AddonIcon(url: addon.entry.iconURL)
                            Text(addon.entry.name).font(.archivo(13, weight: 800))
                        }
                        .padding(.horizontal, 8).frame(minHeight: 44)
                        .background(selected?.id == addon.id ? Chika.maroon : Chika.inkSoft,
                                    in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected?.id == addon.id ? .isSelected : [])
                }
                Button("Manage") { managing = true }
                    .buttonStyle(BrowseButton(color: Chika.ochre))
                    .accessibilityLabel("Manage add-ons")
                    .accessibilityIdentifier("manageAddons")
            }
        }
        .scrollIndicators(.hidden)
    }

    private func load(_ addon: InstalledAddon, request: Search, next: Int32) async throws {
        let client = addons.client(for: addon)
        var activeListing = listing
        if next == 1, request.query.isEmpty {
            activeListing = try PlayerManga.objects("listings", in: await client.info()).first
        }
        let output = try await client.results(query: request.query, listing: activeListing, page: next)
        try Task.checkCancellation()
        guard search == request else { return }
        loadedSearch = request
        listing = activeListing
        let previous = next == 1 ? [] : results
        var seen = Set(previous.map { $0.fields.key })
        results = previous + output.entries.filter { seen.insert($0.fields.key).inserted }
        hasNext = output.hasNext
        page = next
    }

    private func resultGrid(_ addon: InstalledAddon) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                ForEach(Array((loadedSearch == search ? results : []).enumerated()), id: \.element.fields.key) { index, manga in
                    Button {
                        selection = manga
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            BrowseCover(manga: manga, client: addons.client(for: addon))
                            Text(manga.fields.title.uppercased())
                                .font(.archivo(12, weight: 800))
                                .lineLimit(2, reservesSpace: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(manga.fields.title)
                    .accessibilityIdentifier("result-\(index)")
                }
            }
            .padding(6)
            if loading {
                ProgressView().padding()
            } else if hasNext {
                Button("Load more") {
                    let request = search
                    let next = page + 1
                    loading = true
                    error = nil
                    Task {
                        do { try await load(addon, request: request, next: next) }
                        catch { if search == request { self.error = error.localizedDescription } }
                        if search == request { loading = false }
                    }
                }
                .buttonStyle(BrowseButton(color: Chika.ochre))
                .padding()
            } else if results.isEmpty, error == nil {
                Text("No manga found.").font(.archivo(15)).foregroundStyle(Chika.creamMuted).padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
