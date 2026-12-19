import SwiftUI

@main
struct FolioApp: App {
    @State private var library = PhotoLibraryService()
    @State private var store = CleanupStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(store)
        }
    }
}
