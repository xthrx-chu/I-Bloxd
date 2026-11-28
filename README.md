# I-Bloxd

An unofficial native iOS/iPadOS client for [Bloxd.io](https://bloxd.io/) with the [Bloxdhub Workshop](https://bloxdhub.com/workshop) built into the app.

## Features

- Native SwiftUI Home, Play, Shop, Mods, and Settings tabs
- Bloxd.io game view and embedded Bloxdhub Workshop
- Automatic capture of ZIP downloads started from the Workshop into the local Mods library
- Import ZIP packs from the iOS Files app
- Local library with pack type, date, delete, and send-to-game actions
- Per-pack Install button that attempts to hand ZIP files to Bloxd's pack importer
- Injected Download & Install button beside direct Bloxdhub Workshop ZIP downloads and code-mod panels
- Apple memory capability requests plus an in-app available-memory diagnostic
- WebKit-managed JavaScript execution for the embedded game
- Automatic cookie cleanup on every app launch (website sign-ins may need to be repeated; local storage and cached assets are preserved)
- WKWebView configuration tuned for touch gameplay and platform GPU acceleration
- Game and Workshop WebViews created lazily on first use to reduce startup work and idle memory
- Session reload and keep-screen-awake controls
- GitHub Actions workflow that packages an unsigned iOS IPA

## Mods and packs

The Mods tab stores downloaded ZIP files in the app's Documents/Mods directory and keeps a small JSON library index. When a ZIP download is initiated from the embedded Bloxdhub Workshop, the WebKit download delegate saves it into this library. You can also import ZIPs through the Files picker or paste a direct HTTPS ZIP URL from Bloxdhub. Both imported files and Workshop downloads are checked for a ZIP signature and limited to 50 MB before they enter the library, preventing oversized or unrelated files from consuming storage.

Every saved ZIP has an Install button. ZIP archives are read from disk in the background and streamed into WebKit in bounded 512 KB chunks using WebKit's argument bridge, avoiding one large Base64 JavaScript source payload. The app then transfers a File to a matching Bloxd importer input and attempts to press an enabled Apply button. If Bloxd's importer is not open, open the relevant Shader Pack or Texture Pack import panel first and tap Install again. Bloxd still controls validation and application. The handoff is experimental: it may fail if Bloxd changes its UI or WebKit blocks programmatic file assignment. The in-app transfer is limited to 8 MB; larger ZIPs must be imported using Bloxd's own file picker.

On Bloxdhub Workshop item detail pages, I-Bloxd injects a Download & Install button next to direct ZIP download links and beside the Get the code panel on code-based Mods. ZIP packs are downloaded from Bloxdhub's media host into the local library, queued for the game importer, and the app switches to Bloxd. For code Mods, I-Bloxd captures the code into a local .js library item, then tries to insert it into a matching Bloxd code field; if no suitable field is open, the code is copied to the iOS clipboard for pasting into the world's code editor. This is an app-side enhancement; it does not change Bloxdhub's website for other visitors.

**Shader and texture compatibility:** Bloxd shader packs require the New WebGPU Renderer and a device/browser that exposes a working WebGPU adapter. Modern WebKit releases include WebGPU support, but the API, GPU adapter, supported texture formats, and Bloxd renderer must all be available at runtime. I-Bloxd checks WebGPU adapter availability, WebGL 2, and reported compressed-texture formats in Settings → Graphics compatibility; the probe does not create a GPU device or allocate a shader pipeline. Some game modes disable shader packs. Texture packs and other mods may use different import flows, so the generic ZIP handoff is not a promise that every Workshop item can be applied automatically.

**Pack transfer memory:** ZIP files remain on disk until the game WebView is ready. I-Bloxd reads ZIP data off the main actor, sends 512 KB chunks sequentially, and decodes them into one preallocated byte buffer in WebKit. Temporary transfer buffers are released after completion or cancellation. The in-app transfer remains limited to 8 MB; use Bloxd's own importer for larger archives.

See the [Bloxdhub shader loading guide](https://bloxdhub.com/guides/how-to-use-shader-packs-in-bloxd) and the [Workshop](https://bloxdhub.com/workshop).

## JIT and memory capabilities

Bloxd is a JavaScript game hosted in `WKWebView`. JavaScript JIT is part of Apple's WebKit runtime and is controlled by iOS. An ordinary third-party app cannot add a reliable switch to force JIT on for WebKit's separate web-content process. The app keeps JavaScript enabled and lets WebKit select its supported execution mode; no unsupported JIT entitlement or private API is injected.

The Xcode project now references `Entitlements.plist`, which requests:

- `com.apple.developer.kernel.increased-memory-limit`
- `com.apple.developer.kernel.extended-virtual-addressing`

These are requests, not a way to override iOS memory policy. Apple documents that the increased memory limit is available only on some device models, and that the app must continue to work when extra memory is unavailable. The entitlements only take effect when a signing identity and provisioning profile authorized for these capabilities are used. The current GitHub workflow deliberately produces an **unsigned** IPA, so that artifact does not receive the capabilities merely because the plist is present. A free-account or generic sideload signature cannot be assumed to authorize them.

Settings displays the current process-available-memory estimate using Apple's `os_proc_available_memory()` API. This is a changing estimate, not the app's configured memory ceiling or a guaranteed amount of free physical RAM.

## Reference analysis

A static architectural audit of the user-supplied Bloxd 1.5.0 iOS IPA is available in [docs/REFERENCE-IPA-AUDIT.md](docs/REFERENCE-IPA-AUDIT.md). It records verified package/framework observations and separates them from assumptions that require runtime testing.

## Build locally

Requires macOS, Xcode, and XcodeGen:

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project IBloxd.xcodeproj -scheme IBloxd -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO
```

The **Build I-Bloxd iOS** workflow runs on pushes to `main` and via manual dispatch. It uploads an `I-Bloxd-unsigned-IPA` artifact. The IPA is unsigned and must be signed with an appropriate Apple signing identity before ordinary device installation.

## Performance approach

The game remains Bloxd's own web game. I-Bloxd does not copy or reimplement Bloxd's proprietary engine. It uses native WebKit with a shared process pool and persistent website data, hardware-accelerated rendering where supported, multi-touch, a focused game view, and reduced browser UI. The game and Workshop WebViews are created only when their tabs are first opened, avoiding unnecessary startup work and idle web-content processes. The compiled ad-blocking content rules are cached and reused between WebViews; Workshop DOM enhancements batch mutation handling to avoid repeated synchronous scans.

The app uses the system URL cache policy rather than forcing stale cached game documents, while WebKit retains normal HTTP cache behavior for static resources. The Mods index is loaded only when the Mods tab is opened, and the keep-awake setting is disabled whenever the app leaves the active foreground scene. Pack type is also used to select the matching shader or texture importer when multiple file inputs are present. Large mod downloads are capped at 50 MB and checked for a ZIP signature before entering the library. Automatic ZIP capture is restricted to Bloxdhub hosts, and the JavaScript bridge checks the calling page's main-frame origin.

Actual WebGL/WebGPU features, memory ceilings, and frame rate depend on the iOS version, device GPU, signing entitlements, and Bloxd's current renderer. I-Bloxd cannot safely force a higher game frame rate or override WebKit/iOS memory policy. Graphics quality and frame-rate options remain controlled by Bloxd's in-game settings.

## Automatic cookie cleanup

On every app launch, before either embedded website is loaded, I-Bloxd deletes cookies from its shared WebKit website data store. This can sign users out of Bloxd/Bloxdhub when those services rely on cookies. Local storage and cached website assets are intentionally preserved.

## Ad filtering

I-Bloxd does not integrate an advertising SDK. Its embedded game and shop WebViews also install a conservative WebKit content rule list that blocks requests to a set of common third-party advertising networks (including DoubleClick, Google Syndication, Adnxs, Taboola and Outbrain).

This is best-effort filtering, not a guarantee that every advert disappears. First-party promotions or ad content served from Bloxd/Bloxdhub domains may still be displayed. The filter is intentionally limited to known ad-network hosts to reduce the risk of breaking game functionality.

## Disclaimer

I-Bloxd is an independent, unofficial client. It is not affiliated with, endorsed by, or sponsored by Bloxd LTD. Bloxd.io and Bloxdhub are third-party services, and their terms, login systems, content, and availability apply.
