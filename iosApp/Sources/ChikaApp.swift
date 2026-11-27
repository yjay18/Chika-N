import SwiftUI

@main
struct ChikaApp: App {
    @StateObject private var settings = ChikaSettings()

    @StateObject private var library = LibraryStore()
    @StateObject private var addons = AddonStore()

    init() {
        BrowserHost.shared.register(presentChallenge: BrowserChallengeSheet.present)
    }

    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(macCatalyst)
            MacLibraryView()
                .environmentObject(settings)
            #else
            LibraryView()
                .environmentObject(settings)
                .environmentObject(library)
                .environmentObject(addons)
            #endif
        }
    }
}
