import SwiftUI

struct ManageAddonsView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var settings: ChikaSettings
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var filter = ""
    @State private var lists: [URL: AddonList] = [:]
    @State private var errors: [URL: String] = [:]
    @State private var error: String?
    @State private var adding = false
    @State private var loading = true
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("MANAGE ADD-ONS").font(.anton(23))
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(BrowseButton(color: Chika.ochre))
                    .accessibilityIdentifier("manageDone")
            }
            HStack {
                TextField("Source list URL", text: $address)
                    .textFieldStyle(.plain).font(.archivo(14))
                    .padding(10).background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
                    .accessibilityLabel("Source list URL")
                    .accessibilityIdentifier("sourceListField")
                    .focused($addressFocused)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { add() }
                Button("Add", action: add)
                    .buttonStyle(BrowseButton()).disabled(adding || address.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("sourceListAdd")
                if adding { ProgressView().controlSize(.small) }
            }
            if let error { BrowseError(message: error) }
            BrowseSearch(prompt: "Filter add-ons", text: $filter)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if loading { ProgressView().controlSize(.small) }
                    ForEach(addons.listURLs, id: \.self) { url in
                        HStack {
                            KickerText(lists[url]?.name ?? url.absoluteString, color: Chika.ochre)
                            Spacer()
                            Button {
                                addons.removeList(url)
                                lists[url] = nil
                                errors[url] = nil
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(lists[url]?.name ?? url.absoluteString)")
                        }
                        .padding(.top, 8)
                        if let error = errors[url] { BrowseError(message: error) }
                        ForEach((lists[url]?.sources ?? []).filter(matches)) { entry in
                            row(entry, list: url, available: true)
                        }
                        ForEach(addons.installed.filter { addon in
                            addon.listURL == url && matches(addon.entry) &&
                            !(lists[url]?.sources.contains { $0.id == addon.id } ?? false)
                        }) { addon in
                            row(addon.entry, list: url, available: false)
                        }
                    }
                    let unlisted = addons.installed.filter { !addons.listURLs.contains($0.listURL) && matches($0.entry) }
                    if !unlisted.isEmpty {
                        KickerText("Installed without a source list", color: Chika.ochre)
                        ForEach(unlisted) { addon in
                            row(addon.entry, list: addon.listURL, available: false)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(18)
        .background(settings.ground.ignoresSafeArea())
        .foregroundStyle(Chika.cream)
        .task {
            for url in addons.listURLs where lists[url] == nil {
                do { lists[url] = try await addons.list(at: url) }
                catch { errors[url] = error.localizedDescription }
            }
            loading = false
        }
    }

    private func matches(_ entry: AddonEntry) -> Bool {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || ([entry.name, entry.id] + entry.languages).contains {
            $0.localizedCaseInsensitiveContains(query)
        }
    }

    private func add() {
        guard !adding, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        error = nil
        addressFocused = false
        adding = true
        Task {
            defer { adding = false }
            do {
                let (url, list) = try await addons.addList(address)
                lists[url] = list
                errors[url] = nil
                address = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ entry: AddonEntry, list: URL, available: Bool) -> some View {
        let installed = addons.installed.first { $0.id == entry.id }
        let update = available && installed.map { $0.listURL == list && $0.entry.version < entry.version } == true
        let label = update ? "Update" : installed == nil ? "Install" : "Remove"
        return HStack(spacing: 10) {
            AddonIcon(url: entry.iconURL)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(.archivo(14, weight: 800))
                Text(entry.languages.joined(separator: " · ")).font(.archivo(11)).foregroundStyle(Chika.creamMuted)
            }
            Spacer()
            if entry.contentRating == 2 { KickerText("18+", color: Chika.ochre) }
            Text(update ? "v\(installed?.entry.version ?? 0) → v\(entry.version)" : "v\(entry.version)")
                .font(.archivo(12)).foregroundStyle(Chika.creamMuted)
            if addons.busy.contains(entry.id) { ProgressView().controlSize(.small) }
            if let installed {
                AddonSettingsButton(addon: installed, client: addons.client(for: installed))
                    .id("\(installed.id):\(installed.entry.version)")
                    .disabled(addons.busy.contains(entry.id))
            }
            Button(label) {
                error = nil
                Task {
                    do {
                        if let installed, !update { try addons.remove(installed) }
                        else { try await addons.install(entry, from: list) }
                    } catch { self.error = error.localizedDescription }
                }
            }
            .buttonStyle(BrowseButton(color: label == "Remove" ? Chika.ochre : Chika.crimson))
            .disabled(addons.busy.contains(entry.id))
            .accessibilityLabel("\(label) \(entry.name)")
            .accessibilityIdentifier("install-\(entry.id)")
        }
        .padding(8)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
    }
}
