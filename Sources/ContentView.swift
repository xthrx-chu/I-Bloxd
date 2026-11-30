import SwiftUI
import UIKit

enum ClientTab: Hashable {
    case home, play, shop, mods, settings
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: ClientTab = .home
    @State private var reloadToken = UUID()
    @State private var hasOpenedGame = false
    @State private var modLibrary: ModLibraryStore? = nil
    @AppStorage("ibloxd.keepScreenAwake") private var keepScreenAwake = true

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(selectedTab: $selectedTab)
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(ClientTab.home)

            GameView(reloadToken: $reloadToken, isLoaded: hasOpenedGame)
                .tabItem { Label("Play", systemImage: "gamecontroller.fill") }
                .tag(ClientTab.play)

            ShopView(isLoaded: selectedTab == .shop)
                .tabItem { Label("Shop", systemImage: "bag.fill") }
                .tag(ClientTab.shop)

            Group {
                if let store = modLibrary {
                    ModsView(store: store, selectedTab: $selectedTab)
                } else {
                    Color.black.overlay {
                        Text("Open Mods to load your library")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tabItem { Label("Mods", systemImage: "puzzlepiece.extension") }
            .tag(ClientTab.mods)

            SettingsView(reloadToken: $reloadToken)
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(ClientTab.settings)
        }
        .tint(.cyan)
        // Keep the display awake only during gameplay. Leaving this enabled
        // on Home, Shop, Mods, or Settings needlessly drains battery.
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && keepScreenAwake && selectedTab == .play
        }
        .onChange(of: keepScreenAwake) { value in
            UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && value && selectedTab == .play
        }
        .onChange(of: selectedTab) { tab in
            UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && keepScreenAwake && tab == .play
            if tab == .play { hasOpenedGame = true }
            if tab == .mods && modLibrary == nil {
                // Defer the library index read until the user opens Mods.
                // Workshop download flows can still initialize the shared store on demand.
                modLibrary = ModLibraryStore.shared
            }
        }
        .onChange(of: scenePhase) { phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .active && keepScreenAwake && selectedTab == .play
        }
        .onReceive(NotificationCenter.default.publisher(for: .ibloxdOpenGame)) { _ in
            selectedTab = .play
        }
    }
}

struct HomeView: View {
    @Binding var selectedTab: ClientTab

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("I-BLOXD")
                            .font(.system(size: 34, weight: .black, design: .rounded))
                            .tracking(2)
                        Text("Your Bloxd session, tuned for iPhone and iPad.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 24)

                    Button { selectedTab = .play } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("JUMP IN").font(.caption.weight(.bold)).tracking(1.5)
                                Text("Play Bloxd.io").font(.title2.bold())
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.title2.bold())
                        }
                        .padding(22)
                        .background(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)

                    Button { selectedTab = .shop } label: {
                        HStack(spacing: 16) {
                            Image(systemName: "bag.fill").font(.largeTitle)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Bloxdhub Shop").font(.headline)
                                Text("Browse community mods, shaders and textures").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(18)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)

                    Button { selectedTab = .mods } label: {
                        Label("Manage downloaded packs", systemImage: "puzzlepiece.extension")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .background(Color.white.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Built for Apple devices", systemImage: "speedometer")
                            .font(.headline)
                        Text("Persistent website data, hardware-accelerated WebKit rendering, reduced browser chrome, and a focused full-screen play view.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                }
                .padding(20)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }
}

struct GameView: View {
    @Binding var reloadToken: UUID
    let isLoaded: Bool
    @State private var isImmersive = false
    @ObservedObject private var modStore = ModLibraryStore.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if isLoaded {
                OptimizedWebView(url: URL(string: "https://bloxd.io/")!, reloadToken: $reloadToken)
                    .ignoresSafeArea(edges: isImmersive ? .all : [])
            } else {
                Color.black.overlay {
                    Text("Open Play to start Bloxd")
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                isImmersive.toggle()
            } label: {
                Image(systemName: isImmersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.headline)
                    .padding(12)
                    .background(.black.opacity(0.65), in: Circle())
            }
            .padding(.top, 8)
            .padding(.trailing, 10)
        }
        .overlay(alignment: .bottom) {
            if let message = modStore.statusMessage {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mod installation")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Retry install") {
                            BloxdPackBridge.shared.retryPendingInstall()
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                        Button("Dismiss") {
                            modStore.statusMessage = nil
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(14)
                .frame(maxWidth: 520, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding()
            }
        }
        .background(Color.black)
        .onAppear { BloxdPackBridge.shared.tryDeliverPending() }
    }
}

struct ShopView: View {
    let isLoaded: Bool

    var body: some View {
        NavigationView {
            Group {
                if isLoaded {
                    OptimizedWebView(url: URL(string: "https://bloxdhub.com/workshop")!)
                } else {
                    Color.black.overlay {
                        Text("Open Shop to load the Workshop")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Bloxdhub Workshop")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
    }
}

struct SettingsView: View {
    @Binding var reloadToken: UUID
    @AppStorage("ibloxd.keepScreenAwake") private var keepScreenAwake = true
    @State private var availableMemory = ProcessMemoryDiagnostics.availableMemoryDescription
    @StateObject private var graphicsDiagnostics = GraphicsCapabilityStore.shared

    var body: some View {
        NavigationView {
            Form {
                Section("Gameplay") {
                    Toggle("Keep screen awake while playing", isOn: $keepScreenAwake)
                    Button {
                        reloadToken = UUID()
                    } label: {
                        Label("Reload game session", systemImage: "arrow.clockwise")
                    }
                }
                Section("JIT & Memory") {
                    Label("WebKit JavaScript engine", systemImage: "bolt.fill")
                    Text("Bloxd runs inside WKWebView. iOS manages JavaScript JIT for WebKit; I-Bloxd cannot force-enable JIT with an app switch. The WebKit content process is managed separately by the operating system.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    HStack {
                        Label("Available process memory", systemImage: "memorychip")
                        Spacer()
                        Text(availableMemory)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        availableMemory = ProcessMemoryDiagnostics.availableMemoryDescription
                    } label: {
                        Label("Refresh memory reading", systemImage: "arrow.clockwise")
                    }

                    Text("This build requests Apple's Increased Memory Limit and Extended Virtual Addressing entitlements. iOS only honors them on supported devices when the app is signed with a provisioning profile authorized for those capabilities. The unsigned IPA does not activate them by itself.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Graphics compatibility") {
                    Label(graphicsDiagnostics.webGPUStatus, systemImage: "cube.transparent")
                    Label(graphicsDiagnostics.webGLStatus, systemImage: "viewfinder")
                    Label(graphicsDiagnostics.textureFormatsStatus, systemImage: "square.3.layers.3d")
                    Text("WebGPU shader packs need an available GPU adapter and the Bloxd New WebGPU Renderer enabled. The diagnostics report WebGL 2, supported compressed-texture features and the adapter's texture-size limit where available. Bloxd and each pack still control actual compatibility and loading.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Performance") {
                    Label("Hardware-accelerated WebKit", systemImage: "cpu")
                    Label("Persistent game session storage", systemImage: "externaldrive")
                    Label("Community ad & tracker blocklists", systemImage: "hand.raised")
                    Text("I-Bloxd keeps a built-in fallback filter and automatically downloads 1Hosts Lite, domain-wide EasyList rules, StevenBlack Unified Hosts, HaGeZi Multi Light, AdGuard DNS Filter, OISD Small and URLhaus. Available feeds are merged and deduplicated; an unavailable feed is skipped rather than blocking updates from the others. The compiled WebKit request filters refresh about weekly when online. Complex filter syntax and cosmetic hiding are not supported by WebKit. First-party Bloxd and Bloxdhub domains are allowlisted. This is in-app filtering, not device-wide DNS protection.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("Native app navigation", systemImage: "square.stack.3d.up")
                    Text("Actual frame rate and graphics quality remain controlled by Bloxd's in-game settings and the device's supported graphics APIs.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Links") {
                    Link("Bloxd.io", destination: URL(string: "https://bloxd.io/")!)
                    Link("Bloxdhub Workshop", destination: URL(string: "https://bloxdhub.com/workshop")!)
                }
                Section {
                    Text("I-Bloxd is an unofficial community client and is not affiliated with Bloxd LTD.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
        .navigationViewStyle(.stack)
    }
}
