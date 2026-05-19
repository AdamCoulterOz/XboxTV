# XboxTV Current Context

## Purpose

XboxTV is a clean tvOS 26 SwiftUI app for personal Apple TV Xbox cloud gaming experimentation. It has a Microsoft device-code sign-in gate, native tvOS browse shelves with real Xbox catalog artwork, and a first streaming launch path built locally against Microsoft's xCloud/WebRTC protocol.

## Current State

- Active working repo: `XboxTV`. Do not continue XboxTV work from the cloned Stratix repo; Stratix is frozen as a reference install/app only.
- App target: `Xbox`
- Display name: `Xbox TV`
- Bundle identifier: `au.adamcoulter.xbox`
- Deployment target: tvOS 26.0
- Source of truth for the Xcode project: `project.yml`
- Generated project: `XboxTV.xcodeproj`
- Signing indirection: `Config/Signing.xcconfig` is tracked and optionally includes gitignored `Config/LocalSigning.xcconfig` for the local Apple Developer team id.
- App icon/top shelf assets: `Resources/Assets.xcassets/App Icon & Top Shelf Image.brandassets`
- Mandatory WebRTC dependency: `ThirdParty/WebRTC/WebRTC.xcframework`

## Current Operational Status

- Latest Release device build succeeded and was installed/launched on the living-room Apple TV.
- The latest deployed build aligns the xCloud session-start envelope with the current `play.xbox.com` browser shape while still requesting the explicit xCloud `1440` resolution alias, web-client-shaped dimensions message, SDP answer envelope parsing, negotiated input protocol version handling, frame metadata feedback, and stream configuration shape logging.
- The current session-start device signal is browser-like: `clientAppId=play.xbox.com`, Chrome browser metadata, `macOS 10.15.7`, Apple hardware metadata, `3024x1964` display dimensions, no `X-Gssv-Client` header, 22-character client session ids, empty `fallbackRegionNames`, `locale=en-GB`, and the current minimal web settings shape.
- Live Chrome-extension observation of Cyberpunk 2077 on `play.xbox.com` confirmed a real promoted 1440p stream: the page overlay reported 1440p and the video element reported `2560x1440` frames after initially spending time at 1080p.
- Fresh Cyberpunk 2077 launch on XboxTV authenticated against `AUSTRALIAEAST` and the `eau.core.gssv-play-prod.xboxlive.com` host.
- The stream configuration endpoint returned HTTP 200 with shape `clientStreamingConfigOverrides`, `keepAlivePulseInSeconds`, `serverDetails`, and `timeoutForNoConnectionSeconds`; the parsed override shape was `chatConfiguration` and `nqiConfiguration` only.
- SDP negotiation succeeded with `status=success`, `sdpType=answer`, `inputVersion=10`, `controlVersion=3`, `messageVersion=1`, and no reliable/unreliable input versions because the current request keeps `useUnreliableInput=false`.
- XboxTV sent message-channel dimensions with preferred size `2560x1440`, physical size approximately `677x380`, and `supportsCustomResolution=true`.
- XboxTV sent control-channel `VideoPreference` for `2560x1440@60` and `userRequestedResolutionUpdate` with `resolutionAlias=1440`.
- Cyberpunk 2077 validation reproduced the browser-style promotion path: XboxTV received a `2560x1440` first frame, immediately dropped to `1920x1080` on frame 2, stayed at 1080p through frame 1800, then promoted back to `2560x1440` at frame 2383 and remained 1440p through later probes.
- The current 1440p path is therefore not a renderer limitation and not a simple first-frame allocation failure. Validation must watch later frame-dimension transitions before concluding a session failed to reach 1440p.
- A local `devicectl --console` process may be attached during live stream validation. Detach it before ending a thread unless the user explicitly asks to keep the live console running.

## Outstanding Streaming Actions

- Keep the direct sample-buffer renderer as the active video path; it is producing non-black video and should not be the next suspected 1440p blocker.
- Treat 1080p during the first several dozen seconds as inconclusive for 1440p-capable titles. Cyberpunk 2077 can promote after startup once the session is stable.
- If 1440p regresses, compare against the current browser-like session-start profile first, then investigate whether the browser sends additional quality/NQI telemetry that affects promotion timing.
- Retrieve or reattach fresh `stream-diagnostics.jsonl` evidence for any future run before changing protocol assumptions.
- If testing another stream-protocol patch, log requested profile, first-frame dimensions, later frame-dimension changes, and delivered steady-state dimensions separately so regressions do not get hidden by successful audio/video connection.

## Remote Apple TV Development Workflow

- The normal working loop is couch/remote development: Codex edits and builds on the Mac, deploys to the living-room Apple TV, attaches console logs, and the user validates the visible TV experience from the couch.
- Always start future threads in this repo: `Code/GitHub/AdamCoulterOz/XboxTV`. Do not continue XboxTV work from `Code/GitHub/nafields/stratix`.
- Build for the Apple TV device with Xcode's active signing state:

```sh
xcodebuild -project XboxTV.xcodeproj -scheme Xbox -configuration Release -destination 'id=<xcode-apple-tv-destination-id>' build
```

- Install the built app through CoreDevice:

```sh
xcrun devicectl device install app --device <devicectl-apple-tv-device-id> <DerivedData>/Build/Products/Release-appletvos/XboxTV.app
```

- Relaunch with live stdout/stderr attached:

```sh
xcrun devicectl device process launch --device <devicectl-apple-tv-device-id> --terminate-existing --console au.adamcoulter.xbox
```

- CoreDevice and Xcode destination identifiers are local machine/device state. Re-discover them from live Xcode/devicectl state when a command fails instead of hard-coding them as repo truth.
- If a `devicectl --console` session is no longer needed, prefer ending the stream/app cleanly before detaching. Killing the local `devicectl device process launch ... --console au.adamcoulter.xbox` process has terminated the app with signal 15 in live testing, so do not rely on it as a non-disruptive console detach.
- If a stream is active, prefer the app's clean stop path before relaunching: hold L3 + R3 or otherwise use the stream teardown path so Microsoft-side sessions are not intentionally orphaned.
- Xcode UI control is part of the working method. When command-line signing/provisioning cannot create or repair profiles, use the Xcode UI via desktop/app control to select the team, register the Apple TV, accept managed-profile prompts, and retry the build/deploy loop. Keep Apple account/team IDs in `Config/LocalSigning.xcconfig` or local Xcode state; do not commit personal signing state.
- The same UI-control path is valid for performance instrumentation. Use Xcode/Instruments on the physical Apple TV when needed, usually from a Release/Profile-style device build, then ask the user to perform the couch interaction being measured while Codex captures and interprets SwiftUI, Animation Hitches, Time Profiler, or related traces.
- Treat the user's live TV observations and photos as part of the validation signal. Device logs prove protocol/runtime state; the living-room TV proves visual quality, focus behavior, latency feel, and first-frame/black-screen symptoms.

## Shell Contract

- The root UI is a native SwiftUI `TabView`.
- The app first checks for a current-tvOS-user scoped Microsoft refresh token. If none exists, it shows the sign-in screen instead of the tab shell.
- Home is the default launch tab because it is the first tab in the native `TabView`.
- Tabs are Home, Library, and Search, in that order.
- Consoles is intentionally omitted for now.
- Settings is intentionally omitted from the app shell. tvOS settings belong in Apple's Settings app under Apps / Xbox, backed by `Resources/Settings.bundle`.
- Search uses only the system search glyph in the tab item.
- Other tabs use text-only tab items.
- Home uses Apple Music-style native shelves: `Jump Back In` is the large first row, followed by dynamic Xbox Game Pass SIGL category rows.
- The `Jump Back In` row loads the signed-in account's xCloud MRU titles, hydrates catalog metadata, uses real `Image_Poster` artwork at the catalog's 2:3 poster aspect, and shows a subtle last-play age below each title from `titleHistory.lastTimePlayed`.
- Category rows are ordered with `Recently Added` and `Popular` first, then additional returned category rails. Broad utility rails such as `All Games`, `Buy And Stream`, and input-method rails are filtered out.
- Home shelves use a 20pt horizontal inset.
- Category rows use 328pt square cards with 30pt spacing, giving five full cards and roughly one third of a sixth visible on a 1920pt tvOS canvas.
- Home uses a slightly larger vertical pause after `Jump Back In` before `Recently Added`; other shelf gaps stay tighter.
- Category loading currently reads up to 12 rows with 24 source products per row, matching the richer Game Pass browse surface. Home renders one card per grouped cloud-playable title, so the visible card count can be lower than the raw source-product count.
- Category cards decode Microsoft catalog grouping/playability fields: `XCloudTitleId`, `XboxTitleId`, `CompareEditions`, `Streamability`, `AvailablePlatforms`, and `XCloudOfferings`.
- Category cards filter out non-cloud-playable catalog products, then union products sharing `XCloudTitleId` or `XboxTitleId`. `CompareEditions` is retained as detail-screen metadata, not used by itself as the Home grouping key because it can include bundles or cross-game packages.
- `GameCard` keeps grouped `variants` and `editionReferences` so a later game-detail screen can present different play buttons/editions without Home needing to render duplicate edition/platform cards.
- Home cards are selectable through native SwiftUI `NavigationStack` / `NavigationLink` navigation. Selecting a card pushes a clean title detail view with artwork, description, publisher/developer/release metadata, conditionally visible playable versions/editions, and a native `Play Now` button.
- `Jump Back In` cards expose a native SwiftUI context menu on long press. The account-level `Hide from Jump Back In` action is present but intentionally disabled until a real Microsoft account-side API is identified; do not implement local-only hiding because it would drift from the signed-in account's MRU state.
- Detail release dates are formatted for display instead of showing raw ISO/Zulu timestamps. Platform metadata is intentionally hidden because cloud play already implies the relevant target.
- `Play Now` presents the full-screen stream surface for the selected grouped cloud title. The stream launch/loading background uses only catalog 16:9 landscape/hero artwork; it does not fall back to poster or square tile art because those look wrong on a full-screen loading surface.
- Home live refresh is incremental: cached shelves render immediately, Jump Back In is resolved independently, category SIGL product-ID requests run in parallel, category product hydration runs per row in parallel, and completed category shelves are overlaid onto the cached grid by stable shelf id instead of replacing the whole surface with a partial live result.
- Live shelf replacement is quality-gated per shelf: grouped live category rows must be fully artwork-backed and must carry enough grouped variant information to replace cached rows, preventing partially hydrated rows from creating missing-card gaps while a refresh is in flight.
- Home live refresh publishes a new `sections` value only when it is value-distinct from the currently rendered grid. This avoids no-op background catalog refreshes invalidating the visible nested shelf surface.
- Home loading is guarded per model instance so tab lifecycle churn cannot accidentally start a duplicate catalog refresh.
- Home snapshot load repairs previously bad caches by discarding incomplete category shelves and rewriting `home-sections.json`; newly discovered category shelves are not appended until they have a complete artwork-backed grouped title set.
- `Jump Back In` chooses poster artwork first and category rows choose square `Image_Tile` artwork first; both fall back to the other catalog artwork URL if the preferred image is unavailable.
- Home loading is intentionally partial-failure tolerant: a failing MRU refresh must not prevent category rails from rendering, and a failing category rail must not blank `Jump Back In`.
- Square category card captions are centred under the artwork, use a 32pt medium system font, sit slightly lower at rest, stay dark grey while unfocused, and brighten plus move further down with the focused highlight expansion.
- Shelf titles shift upward while the focused card's measured on-screen frame overlaps the rendered title span, so native tvOS card expansion does not cover the title text even after horizontal shelf scrolling moves later cards under the pinned title.
- Shelf title overlap measurement stores only the derived lift boolean, not the focused card frame, so horizontal scroll does not invalidate the shelf on every geometry tick.
- Row-title and square-card caption companion motion uses the same short snappy animation so text movement stays visually attached to native tvOS card focus expansion.
- Square-card caption motion is derived directly from the card's focus state. Do not reintroduce a separate per-card caption animation `@State`; Instruments showed that extra focus mutation creates avoidable SwiftUI update transactions during shelf scanning.
- Card rows iterate directly over stable `GameCard.id` values. Avoid wrapping card rows in enumerated arrays for rendering, because that creates `Array<(Int, GameCard)>` update churn and weakens SwiftUI's delta path while horizontally scrolling.
- Home shelves are hosted in a vertical `LazyVStack`, not an eager `VStack`, so off-screen rows do not remain fully hot while the user scans visible shelves.
- Visible Home rows use eager horizontal `HStack` containers, not `LazyHStack`, because rows are only about 20-24 cards and lazy horizontal construction caused distracting card pop-in while scanning.
- Home shelf, card tile, and artwork subtrees use explicit `Equatable` boundaries around stable value inputs to reduce parent-driven rebuilds while preserving local focus state updates.
- Focus geometry is attached only to the currently focused card. Do not put a `GeometryReader`/preference emitter behind every card; the row-title lift only needs the focused frame.
- Loaded artwork replaces the quiet grey placeholder instead of layering over it. Artwork buttons currently use native borderless button styling plus SwiftUI `.hoverEffect(.highlight)` to get tvOS specular focus motion without the `.card` platter edge.
- The last real Home shelf set is snapshotted to `Library/Caches/home-sections.json` and rendered immediately on next launch before the live xCloud/catalog refresh completes.
- Cached category shelves are normalized to the current 328pt square-card layout when read, so old snapshots do not briefly render with stale row density before live refresh completes.
- Home shelf identity is stable by shelf title, and Home card identity is stable by catalog grouping identity rather than horizontal slot offset, so live row updates can delta through SwiftUI without throwing focus back to the start of the row.
- Home card identity is catalog-backed (`Jump Back In` product id or category alias plus grouped `XCloudTitleId`/`XboxTitleId`/product id). Legacy snapshots without stored card ids are repaired on load with unique fallback ids and rewritten, preventing duplicate-title/version rows from colliding in SwiftUI `ForEach`.
- Home refreshes are quality-gated: a live refresh with no browse/category shelves must not replace an existing cached multi-row Home grid.
- The current Home loader can also read the older `Library/Caches/jump-back-in.json` cache as a temporary migration fallback for the first shelf.
- Home load failures write `Library/Caches/home-diagnostics.json` so device-side catalog/auth failures can be inspected without relying on stdout logs.
- Artwork is loaded through the local `ArtworkImageCache`, backed by a 64 MB memory cache and 256 MB disk `URLCache` in the app caches directory.
- Artwork bytes are decoded/downsampled through ImageIO off the main actor into a target-size `CGImage` cache before SwiftUI renders them. Avoid reverting to `UIImage(data:)` in the view layer; that pushes decode/resize cost back into scrolling and focus movement.
- Shelf artwork uses native tvOS hover/focus effects rather than a custom card surface.
- Library and Search page bodies are intentionally empty except that Search uses native SwiftUI `.searchable`.
- The app background uses system regular material over a dark, subtle full-screen colour wash to approximate the Apple Music glass feel without owning a custom page chrome. The colour wash must stay cheap to composite; avoid full-screen explicit blur filters behind scrolling shelves.
- The app icon is a white Xbox mark on Xbox green, compiled through the tvOS brand asset catalog.

## Streaming

- Streaming is implemented locally under `App/Streaming`.
- Streaming exists only in the app target for now; there are no shared packages or imported Stratix modules.
- Stratix is used only as a protocol reference. Do not copy its app architecture, navigation model, settings surface, overlay, MetalFX path, or renderer-switching UI into XboxTV.
- `XCloudStreamAPI` owns the Microsoft xCloud HTTP session lifecycle: start cloud play, poll state/wait time, fetch the stream configuration shape for diagnostics, send the Passport console-transfer connect token, exchange SDP/ICE, send keepalives, and stop the session.
- `CloudStreamModel` is the `@MainActor` coordinator for one launched stream. It starts controller observation before requesting the session, performs the WebRTC negotiation, starts keepalive after ICE exchange, and tears down WebRTC plus the Microsoft session on exit.
- Stream exit is controller-first: holding L3 + R3 for about 900 ms calls the clean stop path, closes WebRTC/data channels, cancels keepalive, and sends `DELETE` to the xCloud session path.
- Dismissing the full-screen stream view also calls the same teardown path so development relaunches do not intentionally orphan a cloud session.
- Microsoft server-initiated disconnect transactions are terminal for the active stream surface. The app acknowledges the transaction, tears down local WebRTC/control/input state without sending a redundant stop request, and dismisses back to the Xbox shell rather than falling back to the idle "Preparing stream" loading state.
- Video is rendered through a minimal direct `RTCVideoTrack` to `AVSampleBufferDisplayLayer` path in `DirectSampleBufferVideoRenderer`. It accepts WebRTC `RTCCVPixelBuffer` frames, wraps them in display-immediate `CMSampleBuffer`s, and enqueues them directly into the sample-buffer display layer.
- XboxTV intentionally does not include Stratix's MetalFX/upscaler/frame-interpolation renderer ladder, renderer settings, or diagnostics overlay.
- `RTCMTLVideoView` is not the active video path. Device testing showed xCloud could deliver non-black decoded `RTCCVPixelBuffer` frames while the `RTCMTLVideoView` surface stayed black on Apple TV; the direct sample-buffer display path fixed video output.
- The active stream profile is hard-coded for the living-room setup: Microsoft-returned `australiaeast` xCloud region, 2560x1440 target stream/control/message dimensions, explicit xCloud user-requested resolution alias `1440`, browser-like `play.xbox.com` / Chrome / macOS `X-MS-Device-Info` with `3024x1964` display dimensions, 60 fps preference, H.264 preferred by SDP/codec ordering, stereo Opus audio, 48 kHz tvOS playback audio, IPv6 ICE preference, and no app-side bitrate cap. The server may temporarily deliver a lower frame size during startup before promoting; diagnostics record first-frame, frame-transition, and periodic delivered dimensions.
- Controller input uses `GameController` extended gamepads, disables bound system gestures while streaming, coalesces input into xCloud binary gamepad packets, sends input at an 8 ms flush cadence, and routes vibration reports back through controller haptics where available.
- Input packets are encoded against the negotiated xCloud legacy input protocol version returned in the SDP answer. Client metadata is sent only when the server-selected input version supports it, and frame metadata/gamepad packet headers switch between legacy byte flags and current word flags as required.
- xCloud data channels are `message`, `control`, `input`, and `chat`, with protocol names matching Microsoft's WebRTC expectations. Message/control handshakes are staged before input starts.
- Remote ICE application skips Xbox's `end-of-candidates` sentinel, trims candidate SDP before handing it to WebRTC, retries rejected candidates without `sdpMid`, and continues past individual candidate failures as long as at least one usable remote candidate is applied.
- The stream UI treats the first sample-buffer enqueue as the visual connection point. A peer-connection `.connected` callback alone must not hide the loading surface because audio/data can connect before video frames render.
- The xCloud message channel handshake is still the preferred gate for control/input startup, but the app has a short diagnostic fallback that starts the control/input protocol if the message handshake does not arrive. This avoids an audio-only black-screen deadlock and logs the fallback explicitly.
- Loading UX is a native full-screen tvOS surface over the selected game's 16:9 landscape/hero artwork when available, with system `ProgressView` and large centered status text inside a rounded Liquid Glass panel. If an old cached card lacks `backgroundURL`, stream startup rehydrates the selected product after auth and updates the loading background when wide art is found.
- Each stream attempt writes a redacted latest-attempt diagnostic trail to `Library/Caches/stream-diagnostics.jsonl` and prints the same event names to stdout when launched with an attached console. The trace records phase changes, server states, wait-time HTTP status/JSON shape/decoded estimate, stream-configuration shape, SDP/ICE counts, negotiated channel versions, WebRTC state changes, data-channel state changes, message/control protocol milestones, input server metadata dimensions, video track attachment, direct-renderer buffer format, first sample-buffer enqueue, frame-size/luma probes, failures, and clean-stop events; it must not log tokens, raw SDP, raw ICE candidate addresses, raw wait-time payloads, or controller input payloads.

## Auth and Persistence

- Auth is implemented locally from scratch under `App/Auth`.
- Device-code sign-in uses Microsoft's consumer OAuth device-code endpoints with the same public client id and scopes currently used by Stratix.
- The QR code points to Microsoft's returned complete verification URI when available.
- The app stores only the Microsoft refresh token. Runtime Microsoft/Xbox access tokens are derived on demand for catalog and stream calls.
- The refresh token is stored in the tvOS Keychain service `au.adamcoulter.xbox.auth`.
- The app entitlement includes `com.apple.developer.user-management = runs-as-current-user-with-user-independent-keychain`.
- The app does not use `kSecUseUserIndependentKeychain`, so normal keychain access remains scoped by tvOS's current-user execution model rather than shared across Apple TV profiles.
- On Home load, the refresh token is exchanged for an xCloud GSSV token, then the app calls `/v2/titles/mru`, `catalog.gamepass.com/sigls/v2`, and `catalog.gamepass.com/v3/products`.
- On stream launch, the refresh token is exchanged for both the xCloud GSSV token and a Passport console-transfer Long Play Token used by the xCloud session connect step. The app requires Microsoft to return the `australiaeast` region and fails loudly instead of silently falling back to a different region.
- Stream launch writes `Library/Caches/stream-diagnostics.jsonl` for the latest attempt so device-side WebRTC/session stalls can be inspected without relying on the visible loading overlay.
- `/v2/titles/mru` payload capture was used only for schema discovery and is no longer active. A redacted schema snapshot is preserved at `Docs/XCloud_MRU_Schema.json`; current live evidence shows `titleHistory.lastTimePlayed` is available. The app removes any old `Library/Caches/mru-payload.json` and `Library/Caches/mru-schema.json` files left by the discovery build.

## Constraints

- Keep this repo independent from Stratix.
- Do not import Stratix code, assets, settings, or routing concepts.
- Xcode has created a managed tvOS development profile for `au.adamcoulter.xbox`; the app can deploy side by side with Stratix. Do not reuse Stratix's `au.adamcoulter.appletv` bundle id because that replaces the reference Stratix install on the Apple TV.
- Resource directories in `project.yml` must be declared as `sources` entries with `buildPhase: resources`. The earlier top-level `resources` key did not produce a resources build phase in the generated project, so the app built without `Assets.car` or icon metadata.
- Smoothness should be judged on a Release device build where possible. Debug builds use `SWIFT_OPTIMIZATION_LEVEL = -Onone` and are not comparable to Apple's first-party apps.
- Stream behavior is intentionally not configurable yet. Keep the app-side stream settings hard-coded until real device testing identifies a specific user-facing setting worth exposing.
