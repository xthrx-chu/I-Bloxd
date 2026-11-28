# I-Bloxd

An unofficial native iOS/iPadOS client for [Bloxd.io](https://bloxd.io/) with the [Bloxdhub Workshop](https://bloxdhub.com/workshop) built into the app.

## Features

- Native SwiftUI Home, Play, Shop, Mods, and Settings tabs
- Bloxd.io game view and embedded Bloxdhub Workshop
- Automatic capture of ZIP downloads started from the Workshop into the local Mods library
- Import ZIP packs from the iOS Files app
- Local library with pack type, date, delete, and send-to-game actions
- Best-effort ZIP handoff to Bloxd's file input
- Automatic cookie cleanup on every app launch (website sign-ins may need to be repeated; local storage and cached assets are preserved)
- WKWebView configuration tuned for touch gameplay and platform GPU acceleration
- Session reload and keep-screen-awake controls
- GitHub Actions workflow that packages an unsigned iOS IPA

## Mods and packs

The Mods tab stores downloaded ZIP files in the app's Documents/Mods directory and keeps a small JSON library index. When a ZIP download is initiated from the embedded Bloxdhub Workshop, the WebKit download delegate saves it into this library. You can also import ZIPs through the Files picker or paste a direct HTTPS ZIP URL from Bloxdhub.

The arrow action beside a ZIP attempts to hand the archive to a file input in the Bloxd game page. For shader packs, first open Bloxd Settings → Shader Pack so its ZIP input exists, then send the pack from the Mods tab. Bloxd still controls validation and the final Apply action; the handoff is experimental and may not work if Bloxd changes its page structure or WebKit blocks programmatic file assignment. The in-app handoff currently limits files to 8 MB; larger ZIPs can be selected through Bloxd's own file picker.

**Shader compatibility:** Bloxd shader packs require the New WebGPU Renderer and a device/browser that exposes WebGPU to the game. Bloxdhub's guide currently recommends a recent desktop Chrome or Edge; WebGPU availability in iOS WKWebView is not guaranteed. Some game modes also disable shader packs. Texture packs and other mods may use different import flows, so the generic ZIP handoff is not a promise that every Workshop item can be applied automatically.

See the [Bloxdhub shader loading guide](https://bloxdhub.com/guides/how-to-use-shader-packs-in-bloxd) and the [Workshop](https://bloxdhub.com/workshop).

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

The game remains Bloxd's own web game. I-Bloxd does not copy or reimplement Bloxd's proprietary engine. It uses the native WebKit framework with persistent storage, hardware-accelerated rendering where supported, multi-touch, a focused game view, and reduced browser UI. Actual WebGL/WebGPU features and frame rate depend on the iOS version, device GPU, and Bloxd's current renderer. Graphics quality and frame-rate options remain controlled by Bloxd's in-game settings.

## Automatic cookie cleanup

On every app launch, before either embedded website is loaded, I-Bloxd deletes cookies from its shared WebKit website data store. This can sign users out of Bloxd/Bloxdhub when those services rely on cookies. Local storage and cached website assets are intentionally preserved.

## Ad filtering

I-Bloxd does not integrate an advertising SDK. Its embedded game and shop WebViews also install a conservative WebKit content rule list that blocks requests to a set of common third-party advertising networks (including DoubleClick, Google Syndication, Adnxs, Taboola and Outbrain).

This is best-effort filtering, not a guarantee that every advert disappears. First-party promotions or ad content served from Bloxd/Bloxdhub domains may still be displayed. The filter is intentionally limited to known ad-network hosts to reduce the risk of breaking game functionality.

## Disclaimer

I-Bloxd is an independent, unofficial client. It is not affiliated with, endorsed by, or sponsored by Bloxd LTD. Bloxd.io and Bloxdhub are third-party services, and their terms, login systems, content, and availability apply.
