# XboxTV Interface Contract

## Purpose

XboxTV owns a clean native tvOS app for Apple TV Xbox cloud-gaming experiments.

## Public Interfaces

- Xcode project: `XboxTV.xcodeproj`
- XcodeGen spec: `project.yml`
- Signing config: tracked `Config/Signing.xcconfig`, with local developer team state in gitignored `Config/LocalSigning.xcconfig`.
- App target: `Xbox`
- User-visible app name: `Xbox TV`
- Bundle identifier: `au.adamcoulter.xbox`
- App icon/top shelf brand assets: `Resources/Assets.xcassets/App Icon & Top Shelf Image.brandassets`
- Microsoft device-code sign-in screen and service under `App/Auth`.
- Home catalog shelf loader under `App/Home`.
- Stream launch, xCloud session lifecycle, WebRTC negotiation, and controller input under `App/Streaming`.
- Vendored WebRTC binary framework at `ThirdParty/WebRTC/WebRTC.xcframework`.

## Invariants

- The app shell is native SwiftUI `TabView`.
- In-app tabs are Home, Library, and Search only. Search is the rightmost glyph-only tab.
- App settings belong to Apple's Settings app through `Resources/Settings.bundle`, not an in-app Settings tab.
- The app does not depend on Stratix.
- Streaming is app-local and references Stratix only for xCloud protocol understanding. Do not import Stratix source, settings, UI overlays, renderer policy, or diagnostics concepts.
- Streaming has no user-facing settings yet; the Apple TV profile is hard-coded to the current preferred xCloud path, including the Microsoft-returned `australiaeast` cloud region.
- Auth stores only a Microsoft refresh token in the tvOS current-user Keychain. Do not opt into `kSecUseUserIndependentKeychain` unless the intended behavior changes to device-wide credentials.
- Home may call Microsoft identity, Xbox auth, xCloud GSSV, xCloud title MRU, Game Pass catalog, and Microsoft-hosted artwork URLs for the signed-in Apple TV user.
- Stream launch may call Microsoft identity for a Passport console-transfer token, xCloud session start/state/waittime/configuration/connect/SDP/ICE/keepalive endpoints, and must call the xCloud session stop endpoint when ending a stream.
- Stream launch writes a redacted latest-attempt diagnostic trace to `Library/Caches/stream-diagnostics.jsonl`. The trace is an operational debugging artifact only and must not contain tokens, raw SDP, raw ICE candidate addresses, or controller input payloads.
- WebRTC is a mandatory build and runtime dependency. XboxTV does not support a no-WebRTC streaming mode.
- Controller input is captured through `GameController` only while the stream surface is active; holding L3 + R3 is the current clean-exit controller contract.
- Streaming requests the hard-coded Apple TV profile through xCloud's session-start/device-info headers, message-channel dimensions, control-channel video preference, and control-channel resolution alias. Do not expose this as settings until a specific user-facing choice is validated.
- Input packets must follow the input protocol version negotiated in the SDP answer; do not assume the newest binary header shape unless the server selected that version.
- Diagnostics must distinguish requested stream dimensions from delivered frame dimensions over time. A connected stream at lower startup resolution is not equivalent to steady-state failure or success; frame-dimension transitions are part of the streaming contract.
- WebRTC video renders through XboxTV's minimal direct sample-buffer display path: `RTCVideoTrack` emits `RTCCVPixelBuffer` frames, the app wraps them as display-immediate `CMSampleBuffer`s, and `AVSampleBufferDisplayLayer` presents them.
- No app-side upscaler, frame interpolation, MetalFX path, renderer ladder, renderer settings UI, or diagnostics overlay is part of the current interface.
- Library page content is intentionally empty until explicitly added.
- Device deployment uses the dedicated `au.adamcoulter.xbox` tvOS development profile. Do not use Stratix's bundle id for XboxTV deployments.
- Apple Developer team id and provisioning choices are local signing state. Keep them out of tracked project files and place the local team id in gitignored `Config/LocalSigning.xcconfig` when command-line builds need it.
- Resource directories must be included in the generated Xcode project resources build phase so asset catalogs compile into `Assets.car`.

## Agent Guidance

- Preserve the clean-shell baseline.
- Prefer native tvOS controls and system materials before adding custom UI.
- Use the remote Apple TV workflow in `CONTEXT.md` for build, deploy, live logging, Xcode signing/profile repair, and Instruments profiling before asking the user to leave the couch.
- Treat Apple Developer account/team/profile choices as local operational state. The durable repo contract is the optional local signing file, not a committed team id.
- Update this file when the app gains a public runtime boundary, network side effect, persistence surface, or external dependency.
