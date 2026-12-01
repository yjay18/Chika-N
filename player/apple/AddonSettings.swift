import SwiftUI
import WebKit

struct AddonSettingsButton: View {
    let addon: InstalledAddon
    let client: PlayerClient
    @EnvironmentObject private var store: StoreModel
    @State private var available = false
    @State private var showing = false

    var body: some View {
        // An empty view never appears, so its task wouldn't run: keep a zero-size view while checking.
        HStack(spacing: 0) {
            Color.clear.frame(width: 0, height: 0)
            if available {
                Button { showing = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Settings for \(addon.entry.name)")
                    .accessibilityIdentifier("settings-\(addon.id)")
            }
        }
        .task { available = (try? await client.settings().isEmpty) == false }
        .sheet(isPresented: $showing, onDismiss: {
            Task { await store.refreshAfterSettingsChange(addon.id) }
        }) {
            AddonSettingsView(addon: addon, client: client)
        }
    }
}

private struct AddonSetting {
    let raw: [String: Any]
    var type: String { raw["type"] as? String ?? "" }
    var key: String { raw["key"] as? String ?? "" }
    var title: String { raw["title"] as? String ?? key }
    var children: [Self] { (raw["items"] as? [[String: Any]] ?? []).map { Self(raw: $0) } }
    var value: Any? { raw["value"] }
    var url: URL? {
        guard let text = raw["url"] as? String, let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
}

private struct AddonSettingsView: View {
    let addon: InstalledAddon
    let client: PlayerClient
    @Environment(\.dismiss) private var dismiss
    @State private var items: [AddonSetting] = []
    @State private var error: String?
    @State private var saving = false
    @State private var login: LoginRequest?

    var body: some View {
        NavigationStack {
            AddonSettingsForm(items: items, root: items, save: save, notify: notify, signIn: {
                login = LoginRequest(item: $0)
            })
            .disabled(saving)
            .navigationTitle(addon.entry.name)
            .toolbar { Button("Done") { dismiss() }.disabled(saving) }
        }
        .tint(Chika.crimson)
        .interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(width: 520, height: 600)
        #endif
        .task { do { try await reload() } catch { self.error = error.localizedDescription } }
        .alert("Add-on settings", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $login, onDismiss: { Task { try? await reload() } }) { request in
            AddonLoginView(item: request.item, addonID: addon.id, client: client)
        }
    }

    private struct LoginRequest: Identifiable {
        let item: AddonSetting
        var id: String { item.key }
    }

    private func reload() async throws {
        items = try await client.settings().map { AddonSetting(raw: $0) }
    }

    private func save(_ key: String, _ value: Any) {
        change { try await client.setSetting(key, value: value) }
    }

    private func notify(_ notification: String) {
        change { try await client.notifySetting(notification) }
    }

    private func change(_ update: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await update()
                try await reload()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AddonSettingsForm: View {
    let items: [AddonSetting]
    let root: [AddonSetting]
    let save: (String, Any) -> Void
    let notify: (String) -> Void
    let signIn: (AddonSetting) -> Void

    var body: some View { Form { rows(items) } }

    private func find(_ key: String, in items: [AddonSetting]) -> AddonSetting? {
        for item in items {
            if !key.isEmpty && item.key == key { return item }
            if let child = find(key, in: item.children) { return child }
        }
        return nil
    }

    private func visible(_ item: AddonSetting) -> Bool {
        if let key = item.raw["requires"] as? String,
           find(key, in: root)?.value as? Bool != true { return false }
        if let key = (item.raw["requiresFalse"] ?? item.raw["requires_false"]) as? String,
           find(key, in: root)?.value as? Bool == true { return false }
        return true
    }

    // Erase recursive group content so nested groups can share the same row renderer.
    private func rows(_ items: [AddonSetting]) -> AnyView {
        AnyView(ForEach(items.indices, id: \.self) { index in
            let item = items[index]
            if visible(item) {
                if item.type == "group" {
                    Section {
                        rows(item.children)
                    } header: {
                        if let header = (item.raw["header"] ?? item.raw["title"]) as? String { Text(header) }
                    } footer: {
                        if let footer = item.raw["footer"] as? String { Text(footer) }
                    }
                } else {
                    row(item)
                }
            }
        })
    }

    @ViewBuilder private func row(_ item: AddonSetting) -> some View {
        let key = item.key
        let values = item.raw["values"] as? [String] ?? []
        let titles = item.raw["titles"] as? [String] ?? values
        switch item.type {
        case "toggle", "switch":
            Toggle(item.title, isOn: Binding(get: { item.value as? Bool ?? false }, set: { save(key, $0) }))
        case "select", "picker":
            Picker(item.title, selection: Binding(get: { item.value as? String ?? values.first ?? "" }, set: { save(key, $0) })) {
                ForEach(values.indices, id: \.self) { index in
                    Text(titles.indices.contains(index) ? titles[index] : values[index]).tag(values[index])
                }
            }
        case "segment":
            if values.isEmpty {
                let options = item.raw["options"] as? [String] ?? titles
                Picker(item.title, selection: Binding(get: { item.value as? Int ?? 0 }, set: { save(key, $0) })) {
                    ForEach(options.indices, id: \.self) { index in Text(options[index]).tag(index) }
                }
            } else {
                Picker(item.title, selection: Binding(get: { item.value as? String ?? values[0] }, set: { save(key, $0) })) {
                    ForEach(values.indices, id: \.self) { index in
                        Text(titles.indices.contains(index) ? titles[index] : values[index]).tag(values[index])
                    }
                }
            }
        case "multi-select", "multiSelect":
            let selected = item.value as? [String] ?? []
            Section(item.title) {
                ForEach(values.indices, id: \.self) { index in
                    let value = values[index]
                    Toggle(titles.indices.contains(index) ? titles[index] : value,
                           isOn: Binding(get: { selected.contains(value) }, set: { enabled in
                        save(key, enabled ? selected + [value] : selected.filter { $0 != value })
                    }))
                }
            }
        case "stepper":
            let low = number(item, "minimumValue", "minimum_value", "min") ?? 1
            let high = max(low, number(item, "maximumValue", "maximum_value", "max") ?? 10)
            let increment = number(item, "stepValue", "step_value", "step") ?? 1
            let current = min(high, max(low, item.value as? Double ?? low))
            Stepper("\(item.title)  \(current.formatted())", value: Binding(get: { current }, set: {
                if let integer = Int32(exactly: $0) { save(key, integer) } else { save(key, $0) }
            }), in: low...high, step: increment > 0 ? increment : 1)
        case "text":
            SettingTextField(item: item, save: { save(key, $0) }).id(key)
        case "button":
            if let message = item.raw["notification"] as? String {
                Button(item.title) { notify(message) }
            } else { unsupported(item) }
        case "link":
            if let url = item.url { Link(item.title, destination: url) } else { unsupported(item) }
        case "page":
            NavigationLink(item.title) {
                AddonSettingsForm(items: find(key, in: root)?.children ?? item.children,
                                  root: root, save: save, notify: notify, signIn: signIn)
                    .navigationTitle(item.title)
            }
        case "login":
            let method = item.raw["method"] as? String
            if method == "basic" || (method == "web" && item.url != nil) {
                if item.value as? Bool == true {
                    LabeledContent(item.title, value: "Signed in")
                    Button("Sign out", role: .destructive) { save(key, NSNull()) }
                } else {
                    Button(item.title.isEmpty ? "Sign in" : item.title) { signIn(item) }
                        .accessibilityIdentifier("login-\(key)")
                }
            } else { unsupported(item) }
        default:
            unsupported(item)
        }
    }

    private func unsupported(_ item: AddonSetting) -> some View {
        VStack(alignment: .leading) {
            if !item.title.isEmpty { Text(item.title) }
            Text("Not supported in Chika-N yet").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func number(_ item: AddonSetting, _ keys: String...) -> Double? {
        keys.compactMap { item.raw[$0] as? Double }.first
    }
}

private struct SettingTextField: View {
    let item: AddonSetting
    let save: (String) -> Void
    @State private var draft: String
    init(item: AddonSetting, save: @escaping (String) -> Void) {
        self.item = item
        self.save = save
        _draft = State(initialValue: item.value as? String ?? "")
    }

    var body: some View {
        Group {
            if item.raw["secure"] as? Bool == true { SecureField(item.title, text: $draft) }
            else { TextField(item.title, text: $draft) }
        }
        .onSubmit { save(draft) }
        if draft != (item.value as? String ?? "") {
            Button("Save \(item.title)") { save(draft) }
        }
    }
}

private struct AddonLoginView: View {
    let item: AddonSetting
    let addonID: String
    let client: PlayerClient
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var checking = false
    @State private var pendingCookies: [String: String]?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(item.title).font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.disabled(checking)
            }
            if let url = item.url, item.raw["method"] as? String == "web" {
                Text("Sign in or pass the site’s check. This window closes automatically.")
                    .font(.subheadline)
                AddonLoginWebView(url: url, addonID: addonID, onCookies: checkCookies)
            } else {
                Form {
                    TextField((item.raw["useEmail"] ?? item.raw["use_email"]) as? Bool == true ? "Email" : "Username", text: $username)
                    SecureField("Password", text: $password)
                    Button("Sign in") {
                        authenticate {
                            let accepted = try await client.basicLogin(item.key, username: username, password: password)
                            if !accepted { error = "The site rejected the sign-in." }
                            return accepted
                        }
                    }
                    .disabled(checking || username.isEmpty || password.isEmpty)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(Chika.crimson) }
        }
        .padding()
        .interactiveDismissDisabled(checking)
        #if os(macOS)
        .frame(width: 520, height: 600)
        #endif
    }

    private func checkCookies(_ cookies: [String: String]) {
        if checking { pendingCookies = cookies; return }
        authenticate { try await client.webLogin(item.key, cookies: cookies) }
    }

    private func authenticate(_ action: @escaping () async throws -> Bool) {
        checking = true
        Task {
            do {
                if try await action() { dismiss(); return }
            } catch { self.error = error.localizedDescription }
            checking = false
            if let cookies = pendingCookies {
                pendingCookies = nil
                checkCookies(cookies)
            }
        }
    }
}

private struct AddonLoginWebView {
    let url: URL
    let addonID: String
    let onCookies: ([String: String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, onCookies: onCookies) }

    func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        // BatCave overrides the player's default user agent for its source requests.
        if addonID == "en.batcave" {
            view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"
        } else {
            view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15"
        }
        view.navigationDelegate = coordinator
        config.websiteDataStore.httpCookieStore.add(coordinator)
        view.load(URLRequest(url: url))
        return view
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let url: URL
        let onCookies: ([String: String]) -> Void
        private var lastCookies: [String: String]?

        init(url: URL, onCookies: @escaping ([String: String]) -> Void) {
            self.url = url
            self.onCookies = onCookies
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            collect(webView.configuration.websiteDataStore.httpCookieStore, force: true)
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { collect(cookieStore, force: false) }

        private func collect(_ store: WKHTTPCookieStore, force: Bool) {
            guard let host = url.host?.lowercased() else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self else { return }
                var matched: [String: String] = [:]
                for cookie in cookies {
                    let domain = cookie.domain.lowercased()
                    if host == domain || (domain.hasPrefix(".") &&
                        (host == String(domain.dropFirst()) || host.hasSuffix(domain))) {
                        matched[cookie.name] = cookie.value
                    }
                }
                guard force || matched != self.lastCookies else { return }
                self.lastCookies = matched
                self.onCookies(matched)
            }
        }
    }
}

#if os(iOS)
extension AddonLoginWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#elseif os(macOS)
extension AddonLoginWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
