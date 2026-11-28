# Reference IPA audit: bloxd 1.5.0

> This document records static observations from the user-supplied `io.bloxd.play-1.5.0-Decrypted.ipa`. It is an architectural reference only. It does not reproduce the app's proprietary JavaScript, assets, credentials, backend configuration, or implementation.

## Package facts

| Item | Observed value |
|---|---|
| Display name | bloxd |
| Bundle identifier | `io.bloxd.play` |
| Marketing version | `1.5.0` |
| Build number | `31` |
| Minimum iOS | `15.1` |
| Device families | iPhone and iPad |
| Required CPU capability | arm64 |
| Orientation | Portrait and landscape |

## Runtime and framework evidence

The package contains:

- React Native framework and React Native native dependencies
- Hermes JavaScript engine
- Expo SDK configuration identifying SDK 54
- Expo Router and the React Native new architecture enabled in the app config
- React Native WebView native component symbols (`RNCWebView`) in the executable
- Expo SecureStore native module
- Firebase Core, Firebase App Check and Firebase Installations
- Google Sign-In and Apple Sign-In integration
- GameKit / Game Center integration
- StoreKit and OpenIAP native purchase integration
- Google Mobile Ads and tracking-transparency components
- Expo Notifications and screen-orientation modules

The presence of a WebView implementation in the binary is strong evidence that the app can host web content. Static inspection of this archive alone does **not** establish which screen uses it, which URL it loads, or whether all listed integrations are active at runtime.

## App configuration observations

The bundled Expo app configuration declares:

- `expo-router`
- `expo-secure-store`
- `expo-screen-orientation`
- `expo-notifications`
- `expo-apple-authentication`
- `@react-native-google-signin/google-signin`
- `@react-native-firebase/app` and `@react-native-firebase/app-check`
- `react-native-google-mobile-ads`
- a project-local Game Services plugin with Game Center enabled
- a project-local Store Billing plugin

These are declared build-time integrations. Their presence is not proof that each feature is exposed or functioning in every app session.

## What this means for I-Bloxd

### Architecture direction

The reference demonstrates a React Native + Expo app architecture with native iOS modules and a WebView component available. It does not prove that React Native is inherently faster than SwiftUI or that a full rewrite would improve game frame rate.

For I-Bloxd, retain a native shell and treat the Bloxd game runtime as a separately managed surface. The main performance bottleneck is likely to be the game page, JavaScript, GPU workload, network, and WebKit limits—not the tab bar framework.

### Features worth implementing independently

1. **Dedicated game surface**
   - Use WKWebView (or a React Native WebView if the project migrates to Expo).
   - Preserve cookies and website storage for session continuity.
   - Support multi-touch, landscape, fullscreen requests, safe-area handling, and external-link policy.
   - Handle navigation failures, downloads, popups, and authentication redirects explicitly.

2. **Native account/session security**
   - Store I-Bloxd-owned secrets in Keychain/Secure Enclave-backed facilities where appropriate.
   - Never copy the reference app's Firebase configuration, OAuth client secrets, app identifiers, or entitlements.
   - Use official Bloxd authentication flows; do not extract or replay private tokens.

3. **Optional platform integrations**
   - Evaluate Game Center only if I-Bloxd adds a legitimate feature that needs it.
   - Evaluate StoreKit only for I-Bloxd's own permitted digital purchases; do not intercept or proxy Bloxd purchases.
   - Add notifications, ads, analytics, and tracking only if genuinely needed, with privacy disclosures and consent.

4. **Performance engineering**
   - Profile on physical iPhones and iPads.
   - Measure frame pacing, memory footprint, thermal state, page load, and input latency.
   - Avoid repeatedly destroying the game WebView; preserve its process and session when switching app tabs where safe.
   - Add a low-memory recovery path and a deliberate reload control.
   - Do not claim forced 120 FPS, WebGPU, or GPU acceleration beyond what iOS and the game actually expose.

## Static-analysis limitations

The main JavaScript bundle is Hermes bytecode rather than readable source. This audit does not claim to have recovered the app's React component tree, exact routes, game URL, runtime API calls, or performance settings. Those require legitimate runtime observation or source access. The IPA's signing and embedded service configuration should be treated as sensitive and are intentionally not reproduced here.

## Next validation steps

- Build and install I-Bloxd on a physical iOS device.
- Compare the existing SwiftUI shell against an Expo prototype only if maintainability or native-module requirements justify migration.
- Verify login persistence, fullscreen, touch input, orientation changes, external links, and memory recovery.
- Benchmark the same Bloxd game mode and device settings against Safari and the reference app.


## Advertising and I-Bloxd's ad-filtering change

The reference IPA contains Google Mobile Ads and tracking-transparency components. Those SDKs were observed in the supplied reference archive; they are **not dependencies of I-Bloxd's SwiftUI project**.

I-Bloxd now installs a WebKit content rule list before the initial page request in both the Bloxd game and Bloxdhub shop views. The rules block requests to a conservative set of common third-party ad-network domains. This does not remove first-party promotions served from Bloxd/Bloxdhub domains and cannot guarantee a completely ad-free website. The filter is deliberately host-based rather than attempting to remove arbitrary page elements, which could damage the game interface.
