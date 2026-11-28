# I-Bloxd

An unofficial native iOS/iPadOS client for [Bloxd.io](https://bloxd.io/) with the [Bloxdhub](https://bloxdhub.com/) community shop built into the app.

## Features

- Native SwiftUI home, play, shop, and settings tabs
- Dedicated Bloxd.io game surface with minimal browser chrome
- Integrated Bloxdhub browsing tab
- Automatic cookie cleanup on every app launch (website sign-ins may need to be repeated; local storage and cached assets are preserved)
- WKWebView configuration tuned for touch gameplay and platform GPU acceleration
- Session reload and keep-screen-awake controls
- GitHub Actions workflow that packages an unsigned iOS IPA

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

## Disclaimer

I-Bloxd is an independent, unofficial client. It is not affiliated with, endorsed by, or sponsored by Bloxd LTD. Bloxd.io and Bloxdhub are third-party services, and their terms, login systems, content, and availability apply.


## Automatic cookie cleanup\n\nOn every app launch, before either embedded website is loaded, I-Bloxd deletes cookies from its shared WebKit website data store. This helps remove stale login/session cookies, but it also signs users out of Bloxd/Bloxdhub when those services rely on cookies. Local storage and cached website assets are intentionally preserved.\n\n## Ad filtering

I-Bloxd does not integrate an advertising SDK. Its embedded game and shop WebViews also install a conservative WebKit content rule list that blocks requests to a set of common third-party advertising networks (including DoubleClick, Google Syndication, Adnxs, Taboola and Outbrain).

This is best-effort filtering, not a guarantee that every advert disappears. First-party promotions or ad content served from Bloxd/Bloxdhub domains may still be displayed. The filter is intentionally limited to known ad-network hosts to reduce the risk of breaking game functionality.
