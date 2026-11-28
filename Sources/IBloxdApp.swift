import SwiftUI
import WebKit

@main
struct IBloxdApp: App {
    @State private var cookiesCleared = false

    var body: some Scene {
        WindowGroup {
            Group {
                if cookiesCleared {
                    ContentView()
                } else {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        ProgressView("Preparing I-Bloxd…")
                            .tint(.white)
                    }
                    .task {
                        // Clear only cookies, preserving local storage, cached assets,
                        // and other website data. Complete this before creating any
                        // WebViews so the first navigation cannot race the cleanup.
                        await withCheckedContinuation { continuation in
                            WKWebsiteDataStore.default().removeData(
                                ofTypes: [WKWebsiteDataTypeCookies],
                                modifiedSince: .distantPast
                            ) {
                                continuation.resume()
                            }
                        }
                        cookiesCleared = true
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}
