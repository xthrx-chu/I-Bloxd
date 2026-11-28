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
                        // Preserve the requested automatic cookie cleanup and
                        // finish it before WebViews make their first request.
                        // Local storage and cached assets remain untouched.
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
