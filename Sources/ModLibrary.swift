import SwiftUI
import UniformTypeIdentifiers

enum ModLibraryPaths {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Mods", isDirectory: true)
    }()
}

enum ModKind: String, CaseIterable, Codable, Identifiable {
    case shader = "Shader Pack"
    case texture = "Texture Pack"
    case mod = "Mod"
    case other = "Other"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .shader: return "sparkles"
        case .texture: return "square.grid.3x3.fill"
        case .mod: return "puzzlepiece.extension"
        case .other: return "archivebox"
        }
    }
}

struct ModPack: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var kind: ModKind
    var filename: String
    var dateAdded: Date
    var sourceURL: String?

    var fileURL: URL {
        ModLibraryPaths.directory.appendingPathComponent(filename)
    }
}

@MainActor
final class ModLibraryStore: ObservableObject {
    static let shared = ModLibraryStore()
    static let directory = ModLibraryPaths.directory

    @Published private(set) var packs: [ModPack] = []
    @Published var statusMessage: String?

    private var indexURL: URL { Self.directory.appendingPathComponent("library.json") }

    private init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        loadIndex()
    }

    func importFiles(_ urls: [URL], kind: ModKind) async throws {
        let directory = Self.directory
        let imported = try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var newPacks: [ModPack] = []
            var copiedFiles: [URL] = []
            var completed = false
            defer {
                // If any selected file fails validation or copying, roll back
                // earlier copies so failed multi-file imports do not leak storage.
                if !completed {
                    for fileURL in copiedFiles {
                        try? FileManager.default.removeItem(at: fileURL)
                    }
                }
            }
            newPacks.reserveCapacity(urls.count)
            for source in urls {
                let hasAccess = source.startAccessingSecurityScopedResource()
                defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

                // Reject oversized or non-ZIP files before copying them into the
                // library. This keeps imports consistent with Workshop downloads
                // and avoids wasting disk space on unsupported archives.
                let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
                let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard fileSize > 0, fileSize <= 50 * 1024 * 1024 else {
                    throw fileSize > 50 * 1024 * 1024 ? ModLibraryError.tooLarge : ModLibraryError.notZip
                }
                let handle = try FileHandle(forReadingFrom: source)
                defer { try? handle.close() }
                let signature = try handle.read(upToCount: 4) ?? Data()
                guard signature.count >= 4, signature[0] == 0x50, signature[1] == 0x4B else {
                    throw ModLibraryError.notZip
                }

                // Normalize validated ZIP containers to .zip so Bloxd's
                // importer recognizes them regardless of the original filename.
                let filename = "\(UUID().uuidString).zip"
                let destination = directory.appendingPathComponent(filename)
                try FileManager.default.copyItem(at: source, to: destination)
                copiedFiles.append(destination)
                newPacks.append(ModPack(
                    id: UUID(),
                    name: source.deletingPathExtension().lastPathComponent,
                    kind: kind,
                    filename: filename,
                    dateAdded: Date(),
                    sourceURL: nil
                ))
            }
            completed = true
            return newPacks
        }.value

        packs.insert(contentsOf: imported, at: 0)
        do {
            try saveIndex()
        } catch {
            let importedIDs = Set(imported.map(\.id))
            packs.removeAll { importedIDs.contains($0.id) }
            for pack in imported {
                try? FileManager.default.removeItem(at: pack.fileURL)
            }
            throw error
        }
    }

    @discardableResult
    func download(from rawURL: String, name: String, kind: ModKind) async throws -> ModPack {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              (host == "bloxdhub.com" || host.hasSuffix(".bloxdhub.com")) else {
            throw ModLibraryError.invalidURL
        }
        let (temporaryURL, response) = try await URLSession.shared.download(from: url)
        // Remove rejected temporary downloads; a successful move below makes this a harmless no-op.
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ModLibraryError.badResponse(http.statusCode)
        }
        guard let finalURL = response.url,
              let finalHost = finalURL.host?.lowercased(),
              finalURL.scheme?.lowercased() == "https",
              finalHost == "bloxdhub.com" || finalHost.hasSuffix(".bloxdhub.com") else {
            throw ModLibraryError.invalidURL
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0, fileSize <= 50 * 1024 * 1024 else {
            throw fileSize > 50 * 1024 * 1024 ? ModLibraryError.tooLarge : ModLibraryError.notZip
        }
        let handle = try FileHandle(forReadingFrom: temporaryURL)
        defer { try? handle.close() }
        let signature = try handle.read(upToCount: 4) ?? Data()
        guard signature.count >= 4, signature[0] == 0x50, signature[1] == 0x4B else {
            throw ModLibraryError.notZip
        }
        let mimeType = response.mimeType?.lowercased() ?? ""
        let isZipMime = [
            "application/zip",
            "application/octet-stream",
            "application/x-zip",
            "application/x-zip-compressed"
        ].contains(mimeType)
        guard isZipMime || finalURL.pathExtension.lowercased() == "zip" else {
            throw ModLibraryError.notZip
        }
        let filename = "\(UUID().uuidString).zip"
        let destination = Self.directory.appendingPathComponent(filename)
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        let pack = ModPack(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Downloaded pack" : name,
                           kind: kind, filename: filename, dateAdded: Date(), sourceURL: url.absoluteString)
        packs.insert(pack, at: 0)
        do {
            try saveIndex()
        } catch {
            packs.removeAll { $0.id == pack.id }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return pack
    }

    func saveCodePack(name: String, code: String, sourceURL: String? = nil) async throws -> ModPack {
        let directory = Self.directory
        let filename = "\(UUID().uuidString).js"
        let destination = directory.appendingPathComponent(filename)
        // Code mods can be several megabytes. Validate and write off the main
        // actor so a large Workshop snippet cannot freeze the game UI.
        try await Task.detached(priority: .utility) {
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw ModLibraryError.emptyCode }
            guard trimmed.utf8.count <= 8 * 1024 * 1024 else { throw ModLibraryError.codeTooLarge }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(trimmed.utf8).write(to: destination, options: .atomic)
        }.value
        let pack = ModPack(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Bloxd code mod" : name,
            kind: .mod,
            filename: filename,
            dateAdded: Date(),
            sourceURL: sourceURL
        )
        packs.insert(pack, at: 0)
        do {
            try saveIndex()
        } catch {
            packs.removeAll { $0.id == pack.id }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return pack
    }

    func registerDownloadedFile(at fileURL: URL, sourceURL: URL?, name: String, kind: ModKind) async {
        // WKDownload writes directly to disk, but its completion path must apply
        // the same archive limits as Files and URLSession imports.
        let isValidArchive = await Task.detached(priority: .utility) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let fileSize = (attributes[.size] as? NSNumber)?.int64Value,
                  fileSize > 0, fileSize <= 50 * 1024 * 1024,
                  let handle = try? FileHandle(forReadingFrom: fileURL) else {
                return false
            }
            defer { try? handle.close() }
            let signature = (try? handle.read(upToCount: 4)) ?? Data()
            return signature.count >= 4 && signature[0] == 0x50 && signature[1] == 0x4B
        }.value

        guard isValidArchive else {
            try? FileManager.default.removeItem(at: fileURL)
            statusMessage = "The downloaded file was not a valid ZIP pack or exceeded the 50 MB limit."
            return
        }

        let pack = ModPack(
            id: UUID(),
            name: name,
            kind: kind,
            filename: fileURL.lastPathComponent,
            dateAdded: Date(),
            sourceURL: sourceURL?.absoluteString
        )
        packs.insert(pack, at: 0)
        do {
            try saveIndex()
        } catch {
            packs.removeAll { $0.id == pack.id }
            try? FileManager.default.removeItem(at: fileURL)
            statusMessage = "The downloaded pack could not be added to the library index."
        }
    }

    func delete(_ pack: ModPack) {
        try? FileManager.default.removeItem(at: pack.fileURL)
        packs.removeAll { $0.id == pack.id }
        try? saveIndex()
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ModPack].self, from: data) else { return }
        packs = decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
    }

    private func saveIndex() throws {
        let data = try JSONEncoder().encode(packs)
        try data.write(to: indexURL, options: .atomic)
    }
}

enum ModLibraryError: LocalizedError {
    case invalidURL, notZip, emptyCode, tooLarge, codeTooLarge, badResponse(Int)
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Use a direct HTTPS ZIP download link from bloxdhub.com."
        case .notZip: return "That link did not return a ZIP pack."
        case .emptyCode: return "Bloxdhub did not provide any mod code to save."
        case .tooLarge: return "The download is larger than the 50 MB library limit."
        case .codeTooLarge: return "Code mods are limited to 8 MB for in-app installation."
        case .badResponse(let code): return "The download failed (HTTP \(code))."
        }
    }
}

struct ModsView: View {
    @ObservedObject var store: ModLibraryStore
    @Binding var selectedTab: ClientTab
    @State private var showImporter = false
    @State private var showDownloadPrompt = false
    @State private var downloadURL = ""
    @State private var downloadName = ""
    @State private var selectedKind: ModKind = .shader
    @State private var isDownloading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Group {
                if store.packs.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("No downloaded content yet").font(.headline)
                        Text("Download a pack from Bloxdhub or import a ZIP from Files. Your library stays on this device.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                            .padding(.horizontal, 28)
                        kindPicker
                        actionButtons
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            kindPicker
                            actionButtons
                                .listRowBackground(Color.clear)
                        }
                        Section("Downloaded content · \(store.packs.count)") {
                            ForEach(store.packs) { pack in
                                HStack(spacing: 12) {
                                    Image(systemName: pack.kind.symbol)
                                        .font(.title2)
                                        .frame(width: 38, height: 38)
                                        .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(pack.name).font(.headline)
                                        Text("\(pack.kind.rawValue) · \(pack.fileURL.pathExtension.uppercased())")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(pack.dateAdded, style: .date)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    if ["zip", "js", "txt"].contains(pack.fileURL.pathExtension.lowercased()) {
                                        Button {
                                            Task {
                                                do {
                                                    try await BloxdPackBridge.shared.queue(pack)
                                                    selectedTab = .play
                                                } catch {
                                                    errorMessage = error.localizedDescription
                                                }
                                            }
                                        } label: {
                                            Label("Install", systemImage: "arrow.down.to.line")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                }
                                .padding(.vertical, 4)
                                .swipeActions {
                                    Button(role: .destructive) { store.delete(pack) } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Mods")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button("Import ZIP from Files", systemImage: "folder") { showImporter = true }
                        Button("Download from URL", systemImage: "arrow.down.circle") { showDownloadPrompt = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip, .archive], allowsMultipleSelection: true) { result in
                do {
                    let urls = try result.get()
                    Task {
                        do {
                            try await store.importFiles(urls, kind: selectedKind)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Download Bloxdhub pack", isPresented: $showDownloadPrompt) {
                TextField("Pack name", text: $downloadName)
                TextField("Direct ZIP URL", text: $downloadURL)
                Button("Download") { startDownload() }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Paste the direct HTTPS .zip download address from a Bloxdhub Workshop item.")
            }
            .alert("Mods", isPresented: Binding(get: { errorMessage != nil || store.statusMessage != nil }, set: { if !$0 { errorMessage = nil; store.statusMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil; store.statusMessage = nil }
            } message: {
                Text(errorMessage ?? store.statusMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private var kindPicker: some View {
        Picker("Content type", selection: $selectedKind) {
            ForEach(ModKind.allCases) { kind in
                Text(kind.rawValue).tag(kind)
            }
        }
        .pickerStyle(.segmented)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button { showImporter = true } label: {
                Label("Import from Files", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { showDownloadPrompt = true } label: {
                Label("Download from Bloxdhub URL", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isDownloading)
        }
        .padding(.vertical, 6)
    }

    private func startDownload() {
        isDownloading = true
        Task {
            do {
                try await store.download(from: downloadURL, name: downloadName, kind: selectedKind)
                downloadURL = ""
                downloadName = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isDownloading = false
        }
    }
}
