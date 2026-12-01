import SwiftUI

@main
struct ChikaApp: App {
    @StateObject private var settings = ChikaSettings()

    @StateObject private var library = LibraryStore()
    @StateObject private var addons: AddonStore
    @StateObject private var store: StoreModel

    init() {
        let addons = AddonStore()
        _addons = StateObject(wrappedValue: addons)
        _store = StateObject(wrappedValue: StoreModel(catalog: addons))
        BrowserHost.shared.register(presentChallenge: BrowserChallengeSheet.present)
    }

    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(macCatalyst)
            MacLibraryView()
                .environmentObject(settings)
                .environmentObject(library)
                .environmentObject(addons)
                .environmentObject(store)
            #else
            LibraryView()
                .environmentObject(settings)
                .environmentObject(library)
                .environmentObject(addons)
                .environmentObject(store)
            #endif
        }
    }
}
