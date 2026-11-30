import SwiftUI
import WebKit
import UIKit

extension Notification.Name {
    static let ibloxdOpenGame = Notification.Name("io.xthrx.ibloxd.openGame")
}

@MainActor
final class BloxdPackBridge {
    static let shared = BloxdPackBridge()
    private weak var gameWebView: WKWebView?

    private struct PendingPack {
        let fileURL: URL
        let filename: String
        let kind: ModKind
    }

    private var pendingPack: PendingPack?
    private var isPreparingPack = false
    private var isDeliveringPack = false
    private var isOpeningImporter = false
    private var importerReady = false
    private var gamePageReady = false
    private var deliveryGeneration = UUID()
    private var activeTransferID: String?
    private var activeTransferFileURL: URL?
    private let transferChunkSize = 512 * 1024

    private func isCodeFile(_ filename: String) -> Bool {
        ["js", "txt"].contains((filename as NSString).pathExtension.lowercased())
    }

    func retryPendingInstall() {
        guard pendingPack != nil else {
            ModLibraryStore.shared.statusMessage = "No pending installation was found. Return to Mods and tap Install again."
            return
        }
        // A failed JavaScript handoff can leave the bridge marked as delivering.
        // Clear any stale transfer before starting a fresh attempt.
        if let transferID = activeTransferID, let webView = gameWebView {
            clearTransfer(transferID, webView: webView)
        }
        activeTransferID = nil
        activeTransferFileURL = nil
        isDeliveringPack = false
        isOpeningImporter = false
        importerReady = false

        if let host = gameWebView?.url?.host?.lowercased(),
           host == "bloxd.io" || host.hasSuffix(".bloxd.io") {
            gamePageReady = true
        }
        guard gameWebView != nil, gamePageReady else {
            ModLibraryStore.shared.statusMessage = "Open Play and wait for Bloxd to finish loading, then retry the install."
            return
        }
        ModLibraryStore.shared.statusMessage = "Retrying installation in Bloxd…"
        tryDeliverPending()
    }

    func setImporterReady(_ ready: Bool) {
        importerReady = ready
        if ready {
            ModLibraryStore.shared.statusMessage = nil
            tryDeliverPending()
        } else if let transferID = activeTransferID, let webView = gameWebView {
            // Code mods do not use the ZIP importer. Only archive transfers
            // are cancelled when the user closes the pack panel.
            clearTransfer(transferID, webView: webView)
        }
    }

    func setGamePageReady(_ ready: Bool) {
        gamePageReady = ready
        if !ready {
            importerReady = false
            deliveryGeneration = UUID()
            isDeliveringPack = false
            if let transferID = activeTransferID, let webView = gameWebView {
                clearTransfer(transferID, webView: webView)
            }
        } else {
            tryDeliverPending()
        }
    }

    func attach(_ webView: WKWebView, isGame: Bool) {
        if isGame {
            gameWebView = webView
            gamePageReady = false
            importerReady = false
        }
    }

    func queue(_ pack: ModPack) async throws {
        pendingPack = PendingPack(fileURL: pack.fileURL, filename: pack.fileURL.lastPathComponent, kind: pack.kind)
        tryDeliverPending()
    }

    func tryDeliverPending() {
        guard let webView = gameWebView,
              gamePageReady,
              let pack = pendingPack,
              !isPreparingPack,
              !isDeliveringPack,
              !isOpeningImporter else { return }

        if !isCodeFile(pack.filename) && !importerReady {
            isOpeningImporter = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    let opened = try await webView.callAsyncJavaScript(
                        """
                        const kind = (packKind || '').toLowerCase();
                        const isVisible = el => {
                          const style = getComputedStyle(el);
                          const rect = el.getBoundingClientRect();
                          return style.display !== 'none' && style.visibility !== 'hidden' &&
                                 rect.width > 0 && rect.height > 0;
                        };
                        const labelOf = el => [
                          el.innerText, el.textContent, el.getAttribute('aria-label'),
                          el.getAttribute('title'), el.getAttribute('data-testid')
                        ].filter(Boolean).join(' ').replace(/\\s+/g, ' ').trim().toLowerCase();
                        const controls = () => Array.from(document.querySelectorAll(
                          'button,[role="button"],label,[aria-label],[title]'
                        )).filter(isVisible);
                        const describeInput = input => {
                          const labels = Array.from(input.labels || []).map(label => label.textContent || '');
                          const parts = [input.accept, input.getAttribute('aria-label'), input.getAttribute('title'),
                            input.name, input.id, ...labels];
                          let node = input.parentElement;
                          for (let depth = 0; node && depth < 5 && node !== document.body; depth++, node = node.parentElement) {
                            const style = getComputedStyle(node);
                            const rect = node.getBoundingClientRect();
                            if (style.display === 'none' || style.visibility === 'hidden' || rect.width <= 0 || rect.height <= 0) continue;
                            parts.push(node.getAttribute('aria-label'), node.textContent?.slice(0, 240));
                          }
                          return parts.filter(Boolean).join(' ').toLowerCase();
                        };
                        const importerInput = () => {
                          const inputs = Array.from(document.querySelectorAll('input[type="file"]:not(:disabled)'));
                          const pattern = kind.includes('shader') ? /shader/
                            : kind.includes('texture') ? /texture/
                            : /(shader|texture|pack)/;
                          const described = inputs.find(input => pattern.test(describeInput(input)));
                          if (described) return described;
                          return inputs.find(input => {
                            const rect = input.getBoundingClientRect();
                            const style = getComputedStyle(input);
                            return rect.width > 0 && rect.height > 0 &&
                              style.display !== 'none' && style.visibility !== 'hidden';
                          }) || null;
                        };
                        const hasImporter = () => importerInput();
                        const waitFor = async (test, timeoutMs = 2600) => {
                          const start = Date.now();
                          while (Date.now() - start < timeoutMs) {
                            const value = test();
                            if (value) return value;
                            await new Promise(resolve => setTimeout(resolve, 100));
                          }
                          return test();
                        };
                        if (!hasImporter()) {
                          // Bloxd keeps pack importers inside Settings. Open Settings
                          // first, then select the pack-specific tab; clicking only
                          // the tab label was the reason the old retry repeated the
                          // same failed action without ever reaching the importer.
                          const settings = controls().find(el =>
                            /^(settings|open settings|game settings|options)$/i.test(labelOf(el))
                          );
                          if (settings) {
                            settings.click();
                            await new Promise(resolve => setTimeout(resolve, 350));
                          } else {
                            document.dispatchEvent(new KeyboardEvent('keydown', {
                              key: 'o', code: 'KeyO', bubbles: true
                            }));
                            document.dispatchEvent(new KeyboardEvent('keyup', {
                              key: 'o', code: 'KeyO', bubbles: true
                            }));
                            await new Promise(resolve => setTimeout(resolve, 350));
                          }
                          const tabPattern = kind.includes('shader') ? /shader\\s*pack/
                            : kind.includes('texture') ? /texture\\s*pack/
                            : /(texture|shader)\\s*pack/;
                          const tab = controls().find(el => tabPattern.test(labelOf(el)));
                          if (tab) {
                            tab.click();
                            await new Promise(resolve => setTimeout(resolve, 350));
                          }
                        }
                        const input = await waitFor(hasImporter, 2200);
                        const ready = Boolean(input);
                        window.__ibloxdPackImporterOpen = ready;
                        return ready;
                        """,
                        arguments: ["packKind": pack.kind.rawValue],
                        in: nil,
                        contentWorld: .page
                    )
                    self.isOpeningImporter = false
                    guard self.pendingPack?.fileURL == pack.fileURL else {
                        self.tryDeliverPending()
                        return
                    }
                    if (opened as? Bool) == true {
                        self.importerReady = true
                        self.tryDeliverPending()
                    } else {
                        ModLibraryStore.shared.statusMessage = "Bloxd's \(pack.kind.rawValue.lowercased()) importer could not be opened automatically. Open the pack importer once, then tap Install again."
                    }
                } catch {
                    self.isOpeningImporter = false
                    ModLibraryStore.shared.statusMessage = "Could not open Bloxd's pack importer: \(error.localizedDescription)"
                }
            }
            return
        }

        isPreparingPack = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await Task.detached(priority: .userInitiated) { () -> (String?, Int) in
                    let attributes = try FileManager.default.attributesOfItem(atPath: pack.fileURL.path)
                    let fileSize = Int((attributes[.size] as? NSNumber)?.int64Value ?? 0)
                    guard fileSize > 0, fileSize <= 8 * 1024 * 1024 else {
                        throw NSError(domain: "I-Bloxd", code: 1, userInfo: [NSLocalizedDescriptionKey: "This file is empty or larger than the 8 MB in-app install limit. Open Bloxd's pack importer, then choose Files > On My iPad > I-Bloxd > Mods to import larger packs."])
                    }
                    let code: String?
                    if ["js", "txt"].contains((pack.filename as NSString).pathExtension.lowercased()) {
                        code = try String(contentsOf: pack.fileURL, encoding: .utf8)
                    } else {
                        code = nil
                    }
                    return (code, fileSize)
                }.value

                self.isPreparingPack = false
                guard self.pendingPack?.fileURL == pack.fileURL else {
                    self.tryDeliverPending()
                    return
                }
                guard self.gamePageReady else { return }
                guard self.isCodeFile(pack.filename) || self.importerReady else { return }

                if let code = prepared.0 {
                    self.deliverCode(code, pack: pack, to: webView)
                } else {
                    self.beginZIPTransfer(pack, byteCount: prepared.1, to: webView)
                }
            } catch {
                self.isPreparingPack = false
                if self.pendingPack?.fileURL == pack.fileURL {
                    ModLibraryStore.shared.statusMessage = error.localizedDescription
                    self.pendingPack = nil
                } else {
                    self.tryDeliverPending()
                }
            }
        }
    }

    private func deliverCode(_ code: String, pack: PendingPack, to webView: WKWebView) {
        isDeliveringPack = true
        let generation = deliveryGeneration
        let script = """
        const code = payload;
        const fields = Array.from(document.querySelectorAll('textarea,input:not([type="file"]),[contenteditable="true"]'));
        const target = fields.find(el => /world.?code|code/i.test([el.placeholder, el.getAttribute('aria-label'), el.name, el.id].join(' '))) ||
                       (document.querySelectorAll('textarea').length === 1 ? document.querySelector('textarea') : null);
        if (!target) return 'code-copied';
        if (target.isContentEditable) target.textContent = code;
        else {
          const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(target), 'value')?.set;
          if (setter) setter.call(target, code); else target.value = code;
        }
        target.dispatchEvent(new Event('input', { bubbles: true }));
        target.dispatchEvent(new Event('change', { bubbles: true }));
        return 'code-inserted';
        """
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await webView.callAsyncJavaScript(
                    script,
                    arguments: ["payload": code],
                    in: nil,
                    contentWorld: .page
                )
                guard self.deliveryGeneration == generation, self.gamePageReady else { return }
                self.isDeliveringPack = false
                guard self.pendingPack?.fileURL == pack.fileURL else {
                    self.tryDeliverPending()
                    return
                }
                if let result = result as? String, result == "code-inserted" || result == "code-copied" {
                    self.pendingPack = nil
                    if result == "code-copied" {
                        UIPasteboard.general.string = code
                        ModLibraryStore.shared.statusMessage = "The mod code was copied. Paste it into Bloxd's world-code editor."
                    } else {
                        ModLibraryStore.shared.statusMessage = "The mod code was inserted into Bloxd's code field. Review it and save the world."
                    }
                } else {
                    UIPasteboard.general.string = code
                    ModLibraryStore.shared.statusMessage = "The mod code was copied as a fallback. Paste it into Bloxd's world-code editor; the item remains saved in Mods."
                }
                self.tryDeliverPending()
            } catch {
                guard self.deliveryGeneration == generation else { return }
                self.isDeliveringPack = false
                if self.pendingPack?.fileURL == pack.fileURL {
                    UIPasteboard.general.string = code
                    ModLibraryStore.shared.statusMessage = "The mod code was copied because automatic insertion failed. Paste it into Bloxd's world-code editor. (\(error.localizedDescription))"
                } else {
                    self.tryDeliverPending()
                }
            }
        }
    }

    private func beginZIPTransfer(_ pack: PendingPack, byteCount: Int, to webView: WKWebView) {
        let transferID = UUID().uuidString
        activeTransferID = transferID
        activeTransferFileURL = pack.fileURL
        isDeliveringPack = true

        Task { [weak self] in
            guard let self else { return }
            do {
                let started = try await webView.callAsyncJavaScript(
                    """
                    window.__ibloxdPackTransfer = {
                      id: transferID,
                      bytes: new Uint8Array(byteCount),
                      filename: filename
                    };
                    return true;
                    """,
                    arguments: [
                        "transferID": transferID,
                        "byteCount": byteCount,
                        "filename": pack.filename
                    ],
                    in: nil,
                    contentWorld: .page
                )
                guard self.activeTransferID == transferID, self.importerReady else {
                    self.clearTransfer(transferID, webView: webView)
                    return
                }
                guard (started as? Bool) == true else {
                    throw NSError(domain: "I-Bloxd", code: 3, userInfo: [NSLocalizedDescriptionKey: "WebKit could not allocate the pack transfer buffer."])
                }

                let handle = try await Task.detached(priority: .userInitiated) {
                    try FileHandle(forReadingFrom: pack.fileURL)
                }.value
                defer { try? handle.close() }

                var offset = 0
                while offset < byteCount {
                    guard self.activeTransferID == transferID, self.importerReady else {
                        self.clearTransfer(transferID, webView: webView)
                        return
                    }

                    let requestedCount = min(self.transferChunkSize, byteCount - offset)
                    let encodedChunk = try await Task.detached(priority: .userInitiated) { () throws -> (base64: String, byteCount: Int) in
                        let data = try handle.read(upToCount: requestedCount) ?? Data()
                        return (data.base64EncodedString(), data.count)
                    }.value
                    guard encodedChunk.byteCount > 0 else {
                        throw NSError(domain: "I-Bloxd", code: 4, userInfo: [NSLocalizedDescriptionKey: "The pack file ended before the transfer completed."])
                    }

                    let result = try await webView.callAsyncJavaScript(
                        """
                        const transfer = window.__ibloxdPackTransfer;
                        if (!transfer || transfer.id !== transferID) return false;
                        const raw = atob(base64);
                        const bytes = new Uint8Array(raw.length);
                        for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
                        transfer.bytes.set(bytes, offset);
                        return true;
                        """,
                        arguments: [
                            "transferID": transferID,
                            "base64": encodedChunk.base64,
                            "offset": offset
                        ],
                        in: nil,
                        contentWorld: .page
                    )
                    guard self.activeTransferID == transferID, self.importerReady else {
                        self.clearTransfer(transferID, webView: webView)
                        return
                    }
                    guard (result as? Bool) == true else {
                        throw NSError(domain: "I-Bloxd", code: 5, userInfo: [NSLocalizedDescriptionKey: "WebKit rejected a pack transfer chunk."])
                    }
                    offset += encodedChunk.byteCount
                }

                let result = try await webView.callAsyncJavaScript(
                    """
                    const transfer = window.__ibloxdPackTransfer;
                    if (!transfer || transfer.id !== transferID) return 'transfer-missing';
                    if (window.__ibloxdPackImporterOpen !== true) {
                      delete window.__ibloxdPackTransfer;
                      return 'no-file-input';
                    }
                    const file = new File([transfer.bytes], transfer.filename, { type: 'application/zip' });
                    // File takes its own immutable byte sequence; release the
                    // large staging buffer before the importer processes it.
                    transfer.bytes = null;
                    delete window.__ibloxdPackTransfer;
                    const data = new DataTransfer();
                    data.items.add(file);
                    const inputs = Array.from(document.querySelectorAll('input[type="file"]:not(:disabled)'));
                    const kindLabel = (packKind || '').toLowerCase();
                    const kindPattern = kindLabel.includes('shader') ? /shader/
                      : kindLabel.includes('texture') ? /texture/
                      : /(shader|texture|pack)/;
                    const describesInput = input => {
                      const labels = Array.from(input.labels || []).map(label => label.textContent || '');
                      const parts = [input.accept, input.getAttribute('aria-label'), input.getAttribute('title'), input.name, input.id, ...labels];
                      let node = input.parentElement;
                      for (let depth = 0; node && depth < 5 && node !== document.body; depth++, node = node.parentElement) {
                        const style = getComputedStyle(node);
                        const rect = node.getBoundingClientRect();
                        if (style.display === 'none' || style.visibility === 'hidden' || rect.width <= 0 || rect.height <= 0) continue;
                        parts.push(node.getAttribute('aria-label'), node.textContent?.slice(0, 240));
                      }
                      return parts.filter(Boolean).join(' ').toLowerCase();
                    };
                    const kindInput = inputs.find(input => kindPattern.test(describesInput(input)));
                    const visibleInput = inputs.find(input => {
                      const rect = input.getBoundingClientRect();
                      const style = getComputedStyle(input);
                      return rect.width > 0 && rect.height > 0 &&
                        style.display !== 'none' && style.visibility !== 'hidden';
                    });
                    const input = kindInput || visibleInput || (inputs.length === 1 ? inputs[0] : null);
                    if (!input) {
                      delete window.__ibloxdPackTransfer;
                      return 'no-file-input';
                    }
                    try {
                      input.files = data.files;
                      input.dispatchEvent(new Event('input', { bubbles: true }));
                      input.dispatchEvent(new Event('change', { bubbles: true }));
                      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
                      if (!input.isConnected || window.__ibloxdPackImporterOpen !== true) return 'no-file-input';

                      const importerRoot = input.closest('form,[role="dialog"],dialog') || input.parentElement || document;
                      const importerStillOpen = () => input.isConnected && window.__ibloxdPackImporterOpen === true;
                      const findApply = () => importerStillOpen()
                        ? Array.from(importerRoot.querySelectorAll('button,[role="button"]'))
                            .find(el => /^apply$/i.test((el.innerText || el.textContent || '').trim()) && !el.disabled)
                        : null;
                      await new Promise(resolve => {
                        let finished = false;
                        let observer;
                        let timeout;
                        const stop = () => {
                          if (finished) return;
                          finished = true;
                          observer.disconnect();
                          clearTimeout(timeout);
                          resolve();
                        };
                        const finish = button => {
                          if (finished || !button) return;
                          finished = true;
                          observer.disconnect();
                          clearTimeout(timeout);
                          button.click();
                          resolve();
                        };
                        observer = new MutationObserver(() => {
                          if (!importerStillOpen()) { stop(); return; }
                          finish(findApply());
                        });
                        observer.observe(importerRoot, {
                          childList: true,
                          subtree: true,
                          attributes: true,
                          attributeFilter: ['disabled']
                        });
                        timeout = setTimeout(stop, 5000);
                        if (!importerStillOpen()) stop();
                        else finish(findApply());
                      });
                      if (!importerStillOpen()) return 'no-file-input';
                      return 'file-sent';
                    } catch (_) {
                      delete window.__ibloxdPackTransfer;
                      return 'file-transfer-blocked';
                    }
                    """,
                    arguments: ["transferID": transferID, "packKind": pack.kind.rawValue],
                    in: nil,
                    contentWorld: .page
                )

                guard self.activeTransferID == transferID else { return }
                self.activeTransferID = nil
                self.activeTransferFileURL = nil
                self.isDeliveringPack = false

                if let result = result as? String, result == "file-sent" {
                    if self.pendingPack?.fileURL == pack.fileURL { self.pendingPack = nil }
                    ModLibraryStore.shared.statusMessage = "The pack was sent to Bloxd. If the game shows an Apply button, check that it completed."
                    self.tryDeliverPending()
                } else if let result = result as? String, result == "no-file-input" {
                    self.importerReady = false
                    ModLibraryStore.shared.statusMessage = "Open Bloxd's Shader Pack or Texture Pack importer, then tap Install again. The ZIP is still saved in Mods."
                } else {
                    ModLibraryStore.shared.statusMessage = "Bloxd did not accept the automatic file handoff. Open its own file picker to install this ZIP."
                }
            } catch {
                self.clearTransfer(transferID, webView: webView)
                if self.pendingPack?.fileURL == pack.fileURL {
                    ModLibraryStore.shared.statusMessage = "Bloxd could not receive this pack. The ZIP remains saved in Mods. (\(error.localizedDescription))"
                } else {
                    self.tryDeliverPending()
                }
            }
        }
    }

    private func clearTransfer(_ transferID: String, webView: WKWebView) {
        let idJSON = (try? JSONSerialization.data(withJSONObject: transferID, options: [.fragmentsAllowed]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        Task { @MainActor in
            _ = try? await webView.evaluateJavaScript("""
            if (window.__ibloxdPackTransfer?.id === \(idJSON)) delete window.__ibloxdPackTransfer;
            """)
        }
        if activeTransferID == transferID {
            activeTransferID = nil
            activeTransferFileURL = nil
            isDeliveringPack = false
        }
    }
}

@MainActor
final class GraphicsCapabilityStore: ObservableObject {
    static let shared = GraphicsCapabilityStore()

    @Published var webGPUStatus = "Open Play to check"
    @Published var webGLStatus = "Open Play to check"
    @Published var textureFormatsStatus = "Open Play to check"

    func update(_ report: [String: Any]) {
        let hasWebGPU = report["webgpu"] as? Bool ?? false
        let hasWebGL2 = report["webgl2"] as? Bool ?? false
        let formats = report["compressedTextureFormats"] as? [String] ?? []

        if let adapterAvailable = report["adapterAvailable"] as? Bool {
            webGPUStatus = adapterAvailable
                ? "WebGPU adapter available"
                : "WebGPU API exposed, but no adapter is available"
        } else {
            webGPUStatus = hasWebGPU
                ? "WebGPU API exposed; checking adapter"
                : "WebGPU API unavailable"
        }
        webGLStatus = hasWebGL2 ? "WebGL 2 available" : "WebGL 2 unavailable"
        let formatSummary = formats.isEmpty
            ? "No compressed texture formats reported"
            : formats.joined(separator: ", ").uppercased()
        let maxTextureDimension = report["maxTextureDimension2D"] as? Int
        let textureLimit = maxTextureDimension.map { " · max 2D texture: \($0) px" } ?? ""
        textureFormatsStatus = formatSummary + textureLimit
    }
}

/// WKWebView wrapper with a conservative third-party ad-network content blocker.
/// The filter targets known advertising hosts; it does not rewrite Bloxd game code
/// or block the first-party Bloxd domains.
struct OptimizedWebView: UIViewRepresentable {
    let url: URL
    var reloadToken: Binding<UUID>? = nil

    private static let adRuleListIdentifier = "io.xthrx.ibloxd.third-party-ad-filter.v1"
    private static let sharedProcessPool = WKProcessPool()

    private static let bloxdhubInstallScript = """
    (() => {
      if (location.hostname === 'bloxd.io' || location.hostname.endsWith('.bloxd.io')) {
        // Probe the real WebGPU adapter without creating a device or compiling
        // a competing shader pipeline. This reports texture support without
        // allocating GPU resources during the game's startup path.
        const reportGraphics = async () => {
          const gl = document.createElement('canvas').getContext('webgl2');
          const compressedTextureFormats = gl
            ? (gl.getSupportedExtensions() || []).filter(name => /compressed_texture/i.test(name))
            : [];
          // This is a detached diagnostic canvas, not the game's renderer.
          // Explicitly release its temporary WebGL context after reading caps.
          gl?.getExtension('WEBGL_lose_context')?.loseContext();
          if (!navigator.gpu) {
            window.webkit.messageHandlers.bloxdGraphics.postMessage({
              webgpu: false,
              webgl2: Boolean(gl),
              compressedTextureFormats
            });
            return;
          }
          try {
            const adapter = await navigator.gpu.requestAdapter();
            const adapterFeatures = adapter
              ? Array.from(adapter.features).filter(name => name.startsWith('texture-compression-'))
              : [];
            window.webkit.messageHandlers.bloxdGraphics.postMessage({
              webgpu: true,
              adapterAvailable: Boolean(adapter),
              webgl2: Boolean(gl),
              compressedTextureFormats: [...compressedTextureFormats, ...adapterFeatures],
              maxTextureDimension2D: adapter?.limits?.maxTextureDimension2D ?? null
            });
          } catch (_) {
            window.webkit.messageHandlers.bloxdGraphics.postMessage({
              webgpu: true,
              adapterAvailable: false,
              webgl2: Boolean(gl),
              compressedTextureFormats
            });
          }
        };
        // Defer capability probing until the browser is idle so the
        // temporary WebGL context and adapter query do not compete with the
        // game's initial renderer and texture startup work.
        const scheduleGraphicsProbe = window.requestIdleCallback
          ? callback => window.requestIdleCallback(callback, { timeout: 5000 })
          : callback => window.setTimeout(callback, 1500);
        scheduleGraphicsProbe(() => { void reportGraphics(); });

        // Avoid a subtree-wide MutationObserver on the live game canvas.
        // Bloxd updates its DOM frequently during play; checking only after a
        // user click keeps pack-import detection off the animation hot path.
        const selector = 'input[type="file"]:not(:disabled)';
        const announceImporter = () => {
          const isOpen = Boolean(document.querySelector(selector));
          window.__ibloxdPackImporterOpen = isOpen;
          window.webkit.messageHandlers.bloxdPackRetry.postMessage(isOpen ? 'open' : 'closed');
        };
        announceImporter();
        document.addEventListener('click', event => {
          const target = event.target instanceof Element ? event.target : event.target?.parentElement;
          const action = target?.closest('button,[role="button"],label,[data-testid]');
          if (!action) return;
          const label = [
            action.textContent,
            action.getAttribute('aria-label'),
            action.getAttribute('title'),
            action.getAttribute('data-testid')
          ].filter(Boolean).join(' ').toLowerCase();
          // Ignore normal gameplay taps. Only inspect the importer after a
          // control whose label suggests opening a pack/upload workflow.
          if (!/(import|shader|texture|pack|upload|browse|close|cancel|back|done)/.test(label)) return;
          requestAnimationFrame(announceImporter);
        }, { capture: true, passive: true });
        return;
      }
      if (!(location.hostname === 'bloxdhub.com' || location.hostname.endsWith('.bloxdhub.com'))) return;
      const isPackDownload = anchor => {
        try {
          const url = new URL(anchor.href, location.href);
          return (url.hostname === 'media.bloxdhub.com' || url.hostname.endsWith('.bloxdhub.com')) &&
                 url.pathname.toLowerCase().endsWith('.zip');
        } catch (_) { return false; }
      };
      // Search only the initial document or newly-added subtrees. Re-scanning
      // every Workshop link after every DOM mutation wastes main-thread time.
      const elementsMatching = (root, selector) => {
        const matches = [];
        if (root.nodeType === 1 && root.matches(selector)) matches.push(root);
        if (root.querySelectorAll) matches.push(...root.querySelectorAll(selector));
        return matches;
      };
      const addInstallButton = root => {
        for (const anchor of elementsMatching(root, 'a[href]')) {
          if (!isPackDownload(anchor)) continue;
          if (anchor.dataset.ibloxdEnhanced === '1') continue;
          anchor.dataset.ibloxdEnhanced = '1';
          const button = document.createElement('button');
          button.type = 'button';
          button.textContent = 'Download & Install';
          button.setAttribute('aria-label', 'Download and install with I-Bloxd');
          button.style.cssText = 'margin-left:10px;padding:11px 16px;border:0;border-radius:10px;background:#06b6d4;color:#001018;font-weight:800;font-size:14px;cursor:pointer;box-shadow:0 2px 10px #0003;';
          button.addEventListener('click', event => {
            event.preventDefault();
            event.stopPropagation();
            const title = document.querySelector('h1')?.textContent?.trim() || 'Bloxdhub pack';
            const itemText = (anchor.closest('article,section,[role="article"],[data-testid]')?.innerText ||
                              anchor.parentElement?.innerText || anchor.textContent || '').toLowerCase();
            const classificationText = [title, itemText, anchor.href].join(' ').toLowerCase();
            const kind = classificationText.includes('shader pack') ? 'Shader Pack'
              : (classificationText.includes('texture pack') ? 'Texture Pack'
              : (classificationText.includes('schematic') ? 'Other' : 'Mod'));
            button.disabled = true;
            button.textContent = 'Installing…';
            window.webkit.messageHandlers.bloxdPackInstall.postMessage({
              url: anchor.href,
              name: title,
              kind
            });
            setTimeout(() => { button.disabled = false; button.textContent = 'Download & Install'; }, 5000);
          });
          anchor.insertAdjacentElement('afterend', button);
        }
      };
      const addCodeInstallButton = root => {
        const heading = elementsMatching(root, 'h2,h3,h4,button,[role="button"]')
          .find(el => (el.textContent || '').trim().toLowerCase() === 'get the code');
        if (!heading || heading.dataset.ibloxdCodeEnhanced === '1') return;
        heading.dataset.ibloxdCodeEnhanced = '1';
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = 'Download & Install';
        button.style.cssText = 'margin:10px 0;padding:11px 16px;border:0;border-radius:10px;background:#06b6d4;color:#001018;font-weight:800;font-size:14px;cursor:pointer;';
        button.addEventListener('click', event => {
          event.preventDefault();
          event.stopPropagation();
          button.disabled = true;
          button.textContent = 'Preparing mod…';
          const extractCode = () => {
            const panel = heading.closest('section') || heading.parentElement?.parentElement || document;
            const collect = root => Array.from(root.querySelectorAll('pre,code,textarea,[data-code]'))
              .map(el => el.value || el.innerText || el.textContent || '')
              .map(value => value.trim())
              .filter(value => value.length > 40);
            const localValues = collect(panel);
            const values = localValues.length ? localValues : collect(document);
            return values.reduce((longest, value) => value.length > longest.length ? value : longest, '');
          };
          const sendCode = code => {
            if (!code) {
              button.disabled = false;
              button.textContent = 'Download & Install';
              window.alert('Open the Get the code panel and try again.');
              return;
            }
            window.webkit.messageHandlers.bloxdPackInstall.postMessage({
              name: document.querySelector('h1')?.textContent?.trim() || 'Bloxd code mod',
              kind: 'Mod',
              code
            });
            button.textContent = 'Sent to I-Bloxd';
          };
          const code = extractCode();
          if (code) {
            sendCode(code);
          } else {
            const toggle = heading.closest('button,[role="button"]') || heading;
            toggle.click();
            setTimeout(() => sendCode(extractCode()), 900);
          }
        });
        heading.insertAdjacentElement('afterend', button);
      };
      const enhanceSubtree = root => {
        addInstallButton(root);
        addCodeInstallButton(root);
      };
      enhanceSubtree(document);
      // MutationObserver batches DOM changes for us. Process only inserted
      // subtrees instead of repeatedly querying the entire Workshop document.
      // Batch bursts of framework-driven DOM insertions into one animation
      // frame. Workshop pages often add several nodes per render; scanning
      // each mutation separately repeats selector work on the main thread.
      const pendingNodes = new Set();
      let enhancementScheduled = false;
      const flushEnhancements = () => {
        enhancementScheduled = false;
        const roots = Array.from(pendingNodes);
        pendingNodes.clear();
        const rootSet = new Set(roots);
        for (const node of roots) {
          // If an inserted ancestor is already queued, its subtree scan will
          // include this node. Skip the nested scan to avoid duplicate work.
          let ancestor = node.parentElement;
          let covered = false;
          while (ancestor) {
            if (rootSet.has(ancestor)) {
              covered = true;
              break;
            }
            ancestor = ancestor.parentElement;
          }
          if (!covered && node.isConnected) enhanceSubtree(node);
        }
      };
      new MutationObserver(records => {
        for (const record of records) {
          for (const node of record.addedNodes) {
            if (node.nodeType === 1) pendingNodes.add(node);
          }
        }
        if (pendingNodes.size && !enhancementScheduled) {
          enhancementScheduled = true;
          requestAnimationFrame(flushEnhancements);
        }
      }).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """

    private static let adBlockingRules = """
    [
      {
        "trigger": {
          "url-filter": ".*",
          "if-domain": [
            "doubleclick.net",
            "*.doubleclick.net",
            "googlesyndication.com",
            "*.googlesyndication.com",
            "googleadservices.com",
            "*.googleadservices.com",
            "googletagservices.com",
            "*.googletagservices.com",
            "adservice.google.com",
            "*.adservice.google.com",
            "adnxs.com",
            "*.adnxs.com",
            "adform.net",
            "*.adform.net",
            "amazon-adsystem.com",
            "*.amazon-adsystem.com",
            "taboola.com",
            "*.taboola.com",
            "outbrain.com",
            "*.outbrain.com"
          ]
        },
        "action": { "type": "block" }
      }
    ]
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .default()
        configuration.processPool = Self.sharedProcessPool
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences

        configuration.userContentController.add(context.coordinator, name: "bloxdPackInstall")
        configuration.userContentController.add(context.coordinator, name: "bloxdPackRetry")
        configuration.userContentController.add(context.coordinator, name: "bloxdGraphics")
                configuration.userContentController.addUserScript(WKUserScript(source: Self.bloxdhubInstallScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

        let webView = WKWebView(frame: .zero, configuration: configuration)
        let isGameWebView = url.host?.lowercased() == "bloxd.io" || url.host?.lowercased().hasSuffix(".bloxd.io") == true
        context.coordinator.isGameWebView = isGameWebView
        webView.navigationDelegate = context.coordinator
        BloxdPackBridge.shared.attach(webView, isGame: isGameWebView)
        webView.uiDelegate = context.coordinator
        // The app uses an opaque black canvas; avoid an unnecessary transparent
        // WebKit compositing layer over the game and Workshop surfaces.
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.scrollView.isOpaque = true
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.delaysContentTouches = false
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.isMultipleTouchEnabled = true

        // Compile and install the content rules before the first page request,
        // so ad-network resources are filtered from the initial navigation.
        let ruleStore = WKContentRuleListStore.default()
        let startInitialLoad: (WKContentRuleList?) -> Void = { ruleList in
            DispatchQueue.main.async {
                if let ruleList {
                    webView.configuration.userContentController.add(ruleList)
                }
                // The maintained community lists are installed from cache when
                // available and refreshed in the background without delaying play.
                AdBlockListManager.shared.install(into: webView.configuration.userContentController)
                guard !context.coordinator.hasStartedInitialLoad else { return }
                context.coordinator.hasStartedInitialLoad = true
                let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45)
                webView.load(request)
            }
        }
        if let ruleStore {
            ruleStore.lookUpContentRuleList(forIdentifier: Self.adRuleListIdentifier) { cachedList, _ in
                if let cachedList {
                    startInitialLoad(cachedList)
                    return
                }

                // Keep the small built-in fallback available immediately while
                // the larger EasyList/1Hosts lists download and compile.
                startInitialLoad(nil)
                ruleStore.compileContentRuleList(
                    forIdentifier: Self.adRuleListIdentifier,
                    encodedContentRuleList: Self.adBlockingRules
                ) { compiledList, compileError in
                    if let compileError {
                        print("I-Bloxd fallback ad filter unavailable: \\(compileError.localizedDescription)")
                    }
                    guard let compiledList else { return }
                    DispatchQueue.main.async {
                        webView.configuration.userContentController.add(compiledList)
                    }
                }
            }
        } else {
            startInitialLoad(nil)
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if let token = reloadToken?.wrappedValue, context.coordinator.lastReloadToken != token {
            context.coordinator.lastReloadToken = token
            webView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
        var lastReloadToken: UUID?
        var hasStartedInitialLoad = false
        var isGameWebView = false
        private var isRecoveringFromTerminatedContentProcess = false

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            let host = message.frameInfo.securityOrigin.host.lowercased()
            if message.name == "bloxdPackRetry" {
                guard host == "bloxd.io" || host.hasSuffix(".bloxd.io") else { return }
                let isOpen = (message.body as? String) == "open"
                Task { @MainActor in BloxdPackBridge.shared.setImporterReady(isOpen) }
                return
            }

            if message.name == "bloxdGraphics" {
                guard host == "bloxd.io" || host.hasSuffix(".bloxd.io"),
                      let report = message.body as? [String: Any] else { return }
                Task { @MainActor in GraphicsCapabilityStore.shared.update(report) }
                return
            }

            guard message.name == "bloxdPackInstall",
                  host == "bloxdhub.com" || host.hasSuffix(".bloxdhub.com"),
                  let body = message.body as? [String: Any],
                  let name = body["name"] as? String else { return }
            let kind = ModKind(rawValue: body["kind"] as? String ?? "") ?? .other
            Task { @MainActor in
                do {
                    let pack: ModPack
                    if let code = body["code"] as? String {
                        pack = try await ModLibraryStore.shared.saveCodePack(name: name, code: code)
                    } else if let rawURL = body["url"] as? String {
                        pack = try await ModLibraryStore.shared.download(from: rawURL, name: name, kind: kind)
                    } else {
                        return
                    }
                    try await BloxdPackBridge.shared.queue(pack)
                    NotificationCenter.default.post(name: .ibloxdOpenGame, object: nil)
                } catch {
                    ModLibraryStore.shared.statusMessage = error.localizedDescription
                }
            }
        }

        private struct DownloadContext {
            var sourceURL: URL?
            var name: String
            var kind: ModKind
            var destination: URL?
        }
        private var activeDownloads: [ObjectIdentifier: DownloadContext] = [:]

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let response = navigationResponse.response
            let host = response.url?.host?.lowercased() ?? ""
            let isBloxdhub = host == "bloxdhub.com" || host.hasSuffix(".bloxdhub.com")
            let filename = response.suggestedFilename?.lowercased() ?? ""
            let mime = response.mimeType?.lowercased() ?? ""
            if isBloxdhub && (filename.hasSuffix(".zip") || mime == "application/zip" || mime == "application/x-zip-compressed" || mime == "application/x-zip") {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            let pageURL = webView.url?.absoluteString.lowercased() ?? ""
            let kind: ModKind = pageURL.contains("shader") ? .shader : (pageURL.contains("texture") ? .texture : (pageURL.contains("/workshop/") ? .mod : .other))
            activeDownloads[ObjectIdentifier(download)] = DownloadContext(
                sourceURL: navigationResponse.response.url,
                name: "Downloaded pack",
                kind: kind,
                destination: nil
            )
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            let key = ObjectIdentifier(download)
            guard var context = activeDownloads[key] else {
                completionHandler(nil)
                return
            }
            // Reject known oversized downloads before WebKit writes them to disk.
            if response.expectedContentLength > 50 * 1024 * 1024 {
                activeDownloads.removeValue(forKey: key)
                Task { @MainActor in
                    ModLibraryStore.shared.statusMessage = "The download is larger than the 50 MB library limit."
                }
                completionHandler(nil)
                return
            }
            do {
                try FileManager.default.createDirectory(at: ModLibraryPaths.directory, withIntermediateDirectories: true)
                let proposedName = suggestedFilename.isEmpty ? "Downloaded pack.zip" : suggestedFilename
                let cleanName = proposedName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
                context.name = (cleanName as NSString).deletingPathExtension
                let destination = ModLibraryPaths.directory.appendingPathComponent("\(UUID().uuidString).zip")
                context.destination = destination
                activeDownloads[key] = context
                completionHandler(destination)
            } catch {
                activeDownloads.removeValue(forKey: key)
                print("I-Bloxd download destination failed: \(error.localizedDescription)")
                completionHandler(nil)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            let key = ObjectIdentifier(download)
            guard let context = activeDownloads.removeValue(forKey: key),
                  let destination = context.destination else { return }
            Task { @MainActor in
                await ModLibraryStore.shared.registerDownloadedFile(
                    at: destination,
                    sourceURL: context.sourceURL,
                    name: context.name,
                    kind: context.kind
                )
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            print("I-Bloxd Workshop download failed: \(error.localizedDescription)")
            let key = ObjectIdentifier(download)
            if let context = activeDownloads.removeValue(forKey: key),
               let partialDestination = context.destination {
                try? FileManager.default.removeItem(at: partialDestination)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // iOS may terminate a WebKit content process under memory pressure.
            // Recover once automatically; the Settings reload action remains
            // available if the page cannot complete its recovery navigation.
            guard !isRecoveringFromTerminatedContentProcess else { return }
            isRecoveringFromTerminatedContentProcess = true
            webView.reload()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if isGameWebView {
                BloxdPackBridge.shared.setGamePageReady(false)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isRecoveringFromTerminatedContentProcess = false
            if isGameWebView {
                let host = webView.url?.host?.lowercased() ?? ""
                let isBloxdPage = host == "bloxd.io" || host.hasSuffix(".bloxd.io")
                BloxdPackBridge.shared.setGamePageReady(isBloxdPage)
            }

            // Graphics capabilities are reported by the origin-scoped user script
            // after it has checked the WebGPU adapter and texture features.
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            print("I-Bloxd navigation failed: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            print("I-Bloxd load failed: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard navigationAction.targetFrame == nil, let targetURL = navigationAction.request.url else { return nil }
            if ["https", "http"].contains(targetURL.scheme?.lowercased() ?? "") {
                webView.load(URLRequest(url: targetURL))
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let scheme = navigationAction.request.url?.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(["https", "http"].contains(scheme) ? .allow : .cancel)
        }
    }
}