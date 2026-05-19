# XboxTV History

## 2026-05-17 - Clean tvOS Shell Start

Created a new clean tvOS 26 SwiftUI app under `GitHub/AdamCoulterOz` after freezing further Stratix changes. The initial shell deliberately contains only a native top-tab `TabView`, an empty material-backed app background, and no page content.

Command-line automatic provisioning could not create a fresh `au.adamcoulter.xbox` profile from the local Xcode account state. A temporary deployment using Stratix's `au.adamcoulter.appletv` bundle id replaced the living-room Stratix reference install, so Stratix was immediately restored and XboxTV was returned to its own bundle id.

Xcode UI signing then created the managed tvOS development profile for `au.adamcoulter.xbox`. XboxTV deployed and launched side by side with Stratix on the living-room Apple TV.

Settings was removed from the in-app tab set after confirming the tvOS idiom: app settings should live in Apple's Settings app under the app name. The app now includes a `Settings.bundle` and keeps the in-app top tab set to Home, Library, and Search, with Search as the rightmost glyph-only tab.

Removed explicit tab selection state after Home became the first tab. Launch selection now follows native `TabView` default behavior.

Added the tvOS app icon and top shelf brand assets using a white Xbox mark on Xbox green. The first generated project omitted resources entirely, so the built app had no `Assets.car` and no icon metadata. `project.yml` now declares the asset catalog and `Settings.bundle` as resource build-phase entries, and the rebuilt app includes `CFBundlePrimaryIcon` plus top shelf image declarations.

Added the first real authenticated Home data path. The app now exchanges the current-user Keychain Microsoft refresh token for xCloud credentials, loads the signed-in account's `/v2/titles/mru` list, hydrates those product ids through the Game Pass catalog, and renders real poster artwork in `Jump Back In`. The remaining shelves stay placeholder-only while the browse model is still being shaped.

Adjusted the Home shelves toward the Apple Music visual model: tighter leading inset, taller poster-only `Jump Back In` cards, wider vertical rhythm, and subtler material-backed colour in the background. A custom focus wrapper was tried for poster shelves and reverted because it regressed native tvOS card behavior; shelves now keep the native `.card` button style with a one-point outward poster bleed to cover the backing edge.

Removed the bright placeholder gradients from poster cards and added an explicit disk-backed poster image cache. This keeps unloaded cards visually quiet and avoids relying on SwiftUI `AsyncImage`'s implicit URL loading cache behavior across app launches and development redeploys.

Added a disk-backed snapshot of the last real `Jump Back In` shelf. Home now renders cached title/poster URLs immediately after launch and refreshes from the live xCloud MRU/catalog path afterward, avoiding a blank poster row while account and catalog calls complete.

Changed the Home rows below `Jump Back In` from placeholder landscape cards to live Game Pass SIGL category rails. `Recently Added` and `Popular` are pinned first, additional returned category rows follow, and broad utility/input-method rails are filtered out. Category cards use catalog `Image_Tile` square artwork with the game title below the focused artwork.

Fixed artwork selection after introducing square category rows. `Jump Back In` now requests poster artwork first, category rows request tile artwork first, and either layout can fall back to the other catalog image URL if the preferred asset fails to load.

Stopped masking Home load failures with grey sample shelves. The app now starts Home empty unless it has a real cached shelf, can migrate the previous `jump-back-in.json` cache for the first row, and writes a Home diagnostics JSON file into caches whenever the live xCloud/catalog refresh fails or succeeds.

Made Home catalog loading partial-failure tolerant after device diagnostics showed an HTTP 400 could discard otherwise valid shelves. Jump Back In, cached Jump Back In, and category rails now survive independently so one bad Microsoft response does not collapse the whole Home surface back to placeholders.

Adjusted square category card captions to follow tvOS focus more naturally: captions are centered, subdued when unfocused, brighten on focus, and move downward with the focused artwork expansion.

Added native-style row-title avoidance for focused card expansion. Shelf titles now lift while focus is in the first card column under the title and settle back as focus moves away.

Refined row-title avoidance from a fixed first-column rule to a measured title-span rule, so longer shelf titles lift across as many card columns as their rendered text occupies.

Fixed row-title lift flicker when moving backward between covered columns by tracking the shelf's focused card index instead of letting stale blur events directly lower the title.

Tuned the companion text animation for native card focus. Row titles and square-card captions now share a shorter snappy curve so their motion starts and settles closer to the tvOS card expansion.

Removed random shelf/card identities from Home rendering after live refreshes caused the cached grid to be torn down and briefly repainted grey. Shelves now keep stable title identity and card rows reconcile by slot position so image views survive background refresh.

Removed the permanent grey backing layer from loaded artwork cards after focus animation showed edge shimmer. The placeholder now draws only while artwork is unavailable; decoded images render alone inside the clipped card surface.

Removed the custom inner rounded clip and negative artwork bleed from Home cards so the native tvOS `.card` button owns the rounded mask and focus transform as a single surface.

Removed the remaining custom `.buttonBorderShape` and rounded `contentShape` hints from Home cards after research showed `CardButtonStyle` should own the tvOS card focus surface directly.

Added bitmap overscan to loaded artwork while keeping native `.card` clipping/motion ownership, to prevent subpixel focus movement from exposing the underlying card plate at the edges. Device testing showed large overscan solved a different plate-peek issue but not the transform-edge shimmer, so the overscan was reduced to 1 percent.

Swapped Home artwork buttons from native `.card` style to borderless buttons with `.hoverEffect(.highlight)` after the `.card` platter continued to flicker at image edges during focus-size transforms.

Removed the remaining artwork overscan after borderless buttons with `.hoverEffect(.highlight)` eliminated the `.card` platter edge problem without needing bitmap cropping.

Retuned square-card caption placement after settling the borderless/highlight card surface. Captions now sit lower by default, travel further downward on focus, and use explicit focus-state animation to start closer to the card highlight motion.

Added a Home refresh quality gate after a live refresh saved a Jump Back In-only snapshot and made all category rows disappear. Live refreshes with no browse/category shelves no longer replace an existing cached multi-row grid.

Capped Home category refresh to 10 rows with 10 products per row after device behaviour and endpoint timing showed the previous 12 x 24 shape hydrated about 200 products and a multi-megabyte catalog payload for the initial grid.

Restored the Home category refresh to 12 rows with 24 products per row after confirming the richer browse surface is intentional. The remaining performance direction is to preserve the full surface while improving load staging, diagnostics, caching, and parallel network work.

Changed Home live loading from one blocking all-shelves refresh to incremental shelf updates. Cached shelves still render first, Jump Back In resolves independently, category SIGL ID fetches and per-row hydrations run concurrently, and rows are applied in stable top-to-bottom order as each contiguous shelf becomes ready.

Fixed the incremental refresh merge after device testing showed a partially loaded live grid could replace the complete cached grid and reset horizontal focus. Live shelves now overlay matching cached shelves by stable shelf id, cached rows remain present until their live replacement is ready, and card rows use stable card identity rather than slot offset.

Added per-shelf quality gating after partially hydrated live rows produced visible missing-card gaps. Cached shelves now remain active unless the live replacement has at least the same card count and artwork-backed card count.

Added Home snapshot repair after bad partial rows could persist in `home-sections.json`. Snapshot load now filters incomplete category shelves, rewrites the repaired cache, and only appends newly discovered category shelves once they meet the expected item/artwork count.

Replaced title/artwork-derived Home card identity with catalog-backed card ids after duplicate titles in the same row caused SwiftUI `ForEach` identity collisions and visible gaps. Legacy snapshots without card ids are rewritten on load with unique fallback ids, then live catalog refreshes persist product-id based identities.

Changed Home shelf-title lift from original-column index logic to focused-card geometry. The title now lifts when the focused card's current on-screen frame overlaps the rendered title span, including after horizontal scrolling moves later cards underneath the pinned row title.

Reduced shelf-title geometry invalidation during horizontal scrolling by storing only the derived overlap/lift boolean instead of publishing the focused card frame on every scroll tick.

Captured SwiftUI and Animation Hitches Instruments traces on the living-room Apple TV after the shelf identity and title-lift fixes. The traces still showed real scroll hitching, with SwiftUI update work concentrated around card `ForEach`, hover/focus effects, text updates, and a per-card caption-focus state mutation. Home card rows now iterate directly over stable `GameCard.id` values instead of rebuilding enumerated arrays, and square-card captions derive their animation from the existing focus state instead of mutating an extra `@State` on every focus move.

Changed the Home vertical shelf stack from eager `VStack` to `LazyVStack` after device testing still felt less solid than Apple Music. The Home structure is a nested media grid, so off-screen shelves should not be eagerly built and kept hot while the focus engine is scanning visible rows.

Deepened the Home scroll-smoothness pass. The model now skips duplicate loads and no-op `sections` publications, visible shelf/card/artwork subtrees have explicit value-equatable boundaries, card tiles no longer carry the whole shelf value, only the focused card emits title-lift geometry, unused horizontal `scrollTargetLayout()` metadata was removed, artwork decode/downsample moved from view-local `UIImage(data:)` to an actor-backed ImageIO `CGImage` cache, and the expensive full-screen explicit background blur was removed. Device smoothness should be judged from Release builds because Debug uses unoptimized Swift.

Increased Home category row density to larger Apple Music-style square cards: shelves now use a 20pt horizontal inset and category cards are 328pt square with 30pt spacing, so a 1920pt tvOS canvas shows five full cards plus a partial sixth. Cached category shelves are normalized to this layout when read so old snapshots do not briefly render stale 250pt rows.

Increased square-card bottom titles from 24pt to 32pt and expanded the caption box so the larger text can use the extra row height without clipping two-line game names.

Changed horizontal Home shelves from `LazyHStack` to eager `HStack` after device use showed cards popping in while already on screen. The vertical shelf stack remains lazy, but each visible row now builds its full small card set up front.

Changed Home category rows from one-card-per-catalog-product to one-card-per-grouped cloud title. The catalog decoder now keeps Microsoft's `XCloudTitleId`, `XboxTitleId`, `CompareEditions`, `Streamability`, `AvailablePlatforms`, and `XCloudOfferings`; category rows filter out non-cloud-playable products, union products sharing `XCloudTitleId` or `XboxTitleId`, and retain grouped variants plus edition references on `GameCard` for a later detail/play surface.

Added the first title drill-in surface. Home now uses native SwiftUI `NavigationStack` / `NavigationLink` card selection to push a restrained tvOS detail view with artwork, catalog metadata, grouped playable versions, edition references, and a native `Play Now` button placeholder.

Polished the title detail view by adding more space before `Play Now`, hiding platform metadata, formatting raw ISO/Zulu release dates for display, and showing playable versions/editions only when there is more than one actual playable choice.

Added extra vertical breathing room after the `Jump Back In` shelf before `Recently Added` while keeping the remaining Home shelf rhythm tighter.

Added a native long-press context menu to `Jump Back In` cards. The account-level hide action is intentionally disabled for now because the app has only identified the xCloud MRU read path and should not fake account state with a local-only hide.

Added full MRU payload capture for schema discovery. Successful `/v2/titles/mru` responses now write both the formatted raw JSON and an inferred field/type schema into app caches so undocumented fields can be inspected before widening the model. The first captured schema was preserved without account data in `Docs/XCloud_MRU_Schema.json` and shows `titleHistory.lastTimePlayed`.

Wired MRU `titleHistory.lastTimePlayed` into `Jump Back In` cards and removed the runtime payload/schema capture now that the schema is preserved. Home now cleans up any old captured MRU payload/schema files from the app cache.

## 2026-05-17 - First Native Streaming Launch Path

Added the first stream launch implementation to the clean XboxTV app. `Play Now` now opens a full-screen tvOS loading/stream surface, starts an xCloud cloud-play session, negotiates WebRTC SDP/ICE, renders video through `RTCMTLVideoView`, sends controller input over the xCloud input data channel, and keeps the Microsoft session alive while connected.

The stream profile is intentionally hard-coded for the living-room Apple TV setup rather than exposed as settings: 2560x1440 target dimensions, 60 fps preference, H.264-first codec ordering, stereo Opus audio, 48 kHz tvOS playback audio, IPv6 ICE preference, direct WebRTC Metal video rendering, and no MetalFX/upscaler/frame-interpolation layer.

Added controller-owned clean exit. Holding L3 + R3 ends the stream, tears down WebRTC/data channels/keepalive, and sends the xCloud session stop request so Microsoft-side sessions are not intentionally left hanging during development relaunches.

Vendored the local tvOS WebRTC framework into `ThirdParty/WebRTC/WebRTC.xcframework` and linked it through `project.yml` with `-DWEBRTC_AVAILABLE`. XboxTV remains independent from Stratix; Stratix was used as protocol reference only.

## 2026-05-17 - xCloud Connect Token Correction

Fixed the first stream-launch auth veto by separating the normal Microsoft/Xbox Live sign-in token chain from the xCloud session `/connect` token. Stream launch now refreshes a Passport console-transfer Long Play Token and sends that token to `/connect`, while XSTS/GSSV still use the normal Microsoft access-token path.

## 2026-05-17 - Stream Negotiation Diagnostics

Added a redacted latest-attempt stream diagnostic trace for WebRTC bring-up. The app now records stream phase transitions, server queue/provisioning states, SDP/ICE counts, WebRTC state changes, data-channel state changes, video readiness, failures, and clean-stop events to `Library/Caches/stream-diagnostics.jsonl` so Apple TV device runs can be diagnosed without exposing tokens or raw signaling payloads.

## 2026-05-17 - Remote ICE Candidate Hardening

Hardened xCloud remote ICE application after the first real stream attempt reached SDP/ICE and failed with WebRTC's `Error processing ice candidate`. The app now filters Xbox's `end-of-candidates` sentinel before WebRTC, trims synthetic Teredo candidates, retries rejected candidates without `sdpMid`, logs candidate application failures through the redacted stream diagnostics, and only fails the launch if every returned candidate is rejected.

## 2026-05-17 - Stream Region Pin and Landscape Loading Art

Pinned XboxTV stream launch to Microsoft's returned `australiaeast` xCloud region for the living-room Apple TV setup. If the login response does not include that region, stream auth now fails loudly rather than silently falling back to another Microsoft default.

Added separate landscape/hero artwork handling for stream launch surfaces. Home cards continue using poster/square artwork, while the full-screen stream loading background now prefers 16:9 catalog art before falling back to tile/poster images.

## 2026-05-17 - Stream Loading Wide-Art Enforcement

Removed poster/tile fallback from the stream loading background after stale cached Home cards could launch a stream before their new 16:9 `backgroundURL` had been hydrated. Stream startup now treats wide landscape art as a separate surface requirement and rehydrates the selected catalog product after auth if the launch card is missing wide art.

## 2026-05-17 - xCloud Wait-Time Diagnostics

Expanded `WaitingForResources` diagnostics so `/waittime/{titleID}` is no longer silent. Stream state logs now include the wait-time endpoint HTTP status, redacted JSON key shape, decoded estimate when present, and a redacted error marker when the endpoint returns no estimate or an unexpected shape.

## 2026-05-17 - First-Frame Stream Readiness

Stream readiness now waits for the first rendered WebRTC video frame rather than treating peer-connection success as visual success. This prevents audio/data-only connections from hiding the loading surface over a black renderer. The stream protocol layer also logs message/control milestones and has a short fallback that starts control/input when the xCloud message handshake does not arrive, so the app can send video preferences and keyframe requests instead of deadlocking in an audio-only state.

## 2026-05-17 - Black-Video Isolation Pass

After device traces showed WebRTC receiving a real `RTCVideoTrack` and first-frame size changes but the TV still presented black, stream startup was made more conservative. Repeated WebRTC video-track callbacks now attach the renderer only once, and the stream profile is temporarily pinned to 1920x1080 to determine whether the 2560x1440 preference is triggering the black-video path.

## 2026-05-17 - Direct Sample-Buffer Video Renderer

Replaced the active `RTCMTLVideoView` display surface with a minimal direct sample-buffer renderer. The new path attaches the remote `RTCVideoTrack` to `DirectSampleBufferVideoRenderer`, accepts WebRTC `RTCCVPixelBuffer` frames, wraps them in display-immediate `CMSampleBuffer`s, and enqueues them into `AVSampleBufferDisplayLayer`.

This keeps XboxTV on a direct stream path and intentionally avoids Stratix's MetalFX/upscaler/frame-interpolation renderer ladder. Device validation showed xCloud delivered real non-black CVPixelBuffer frames and audio, while the previous `RTCMTLVideoView` surface stayed black. The direct sample-buffer path restored video output. The stream profile returned to the intended 2560x1440 target after the 1080p isolation run did not resolve the black-video failure.

## 2026-05-17 - Terminal Stream Stop State Fix

Fixed the stream teardown state after Microsoft sends `/streaming/sessionLifetimeManagement/serverInitiatedDisconnect`. The app previously acknowledged the transaction, ran teardown, then left the full-screen stream view mounted in the idle "Preparing stream" phase. Server-initiated disconnects now dismiss back to the Xbox shell after local teardown, and controller stop remains able to request dismissal if teardown is already underway.

## 2026-05-17 - HQ Device Display Signal

Aligned XboxTV's xCloud session-start device-info display signal with current Better xCloud's `1080p-hq` / `tizen` path. XboxTV still requests a 2560x1440 stream through the control/message protocol, but `X-MS-Device-Info` now advertises a 4096x2160 display because Better xCloud's HQ path uses that display capability hint while mapping the resolution tier to `osName: "tizen"`.

## 2026-05-17 - Explicit 1440p Protocol Request

Aligned more of XboxTV's native stream negotiation with the current Microsoft web client. The control channel now sends `userRequestedResolutionUpdate` with resolution alias `1440`, the message channel sends the dimensions-changed payload in the same physical-size/preferred-size shape as the web client, and session start now uses a real client session id plus the current web settings shape.

The SDP answer is now parsed as an envelope instead of as a bare SDP string. XboxTV records the negotiated channel versions, encodes legacy input packets according to the server-selected input version, sends client metadata only for input versions that support it, and logs input server-metadata dimensions when the server reports them.

The stream launch path also records the redacted `/configuration` response shape. This is diagnostic only for now, but it preserves visibility into Microsoft's client streaming overrides without importing the web client's settings surface.

## 2026-05-17 - 1440p Request Validation Run

Built, installed, and launched the explicit-1440p protocol build on the living-room Apple TV. A fresh Halo MCC session negotiated successfully in `AUSTRALIAEAST`, selected input protocol version 10, sent the message-channel `2560x1440` preferred dimensions, sent control-channel `VideoPreference`, and sent `userRequestedResolutionUpdate` with alias `1440`.

The server still delivered a first rendered video frame of `1920x1080` in the direct sample-buffer renderer. That keeps the current 1440p work focused on server allocation and capability signaling rather than renderer black-screen or late control-channel preference issues.

## 2026-05-17 - Remote Apple TV Workflow Captured

Documented the operational couch-coding workflow in `CONTEXT.md`: Codex builds on the Mac, deploys and relaunches XboxTV on the living-room Apple TV through `xcodebuild` and `devicectl`, attaches live console logs, and uses Xcode UI control for signing/profile/device-registration prompts or Instruments captures when command-line tooling is not enough.

The workflow explicitly keeps Stratix separate as the reference install and keeps Apple Developer account/team/provisioning state local unless the user asks to make a signing change durable.

## 2026-05-17 - Local Signing Indirection

Moved the Apple Developer team id out of the tracked Xcode project and XcodeGen spec. The project now references tracked `Config/Signing.xcconfig`, which optionally includes gitignored `Config/LocalSigning.xcconfig` so the local Apple TV deploy loop keeps working without publishing personal signing state.

## 2026-05-17 - Browser-Shaped 1440p Promotion Path

Captured a live Cyberpunk 2077 `play.xbox.com` stream through the Codex Chrome Extension after the DevTools bridge attached to a separate blank Chrome instance. The integrated extension confirmed the real logged-in browser tab was receiving 2560x1440 video frames while the Xbox quality overlay reported 1440p.

Aligned XboxTV's xCloud session-start profile with the current web client shape: `play.xbox.com` app id, placeholder SDK version, Chrome browser metadata, macOS/Apple hardware metadata, `3024x1964` display dimensions, 22-character client session ids, empty fallback regions, no `X-Gssv-Client` header, and the current minimal web settings body. The app still sends the explicit 2560x1440 message/control dimensions and `1440` resolution alias after WebRTC data channels open.

Added direct-renderer diagnostics for delivered frame-dimension transitions, not just first-frame probes. A fresh Cyberpunk 2077 Apple TV run reproduced the browser-style behavior: the stream delivered a 2560x1440 first frame, immediately demoted to 1920x1080 on frame 2, then promoted back to 2560x1440 at frame 2383 and stayed 1440p through later probes.

During cleanup, killing the local `devicectl --console` process terminated the app with signal 15 rather than detaching harmlessly. XboxTV was relaunched afterward, and the remote workflow notes now treat console detach as disruptive unless proven otherwise.

## 2026-05-18 - WebRTC Made Mandatory

Removed the `WEBRTC_AVAILABLE` compile-time fallback path. XboxTV's purpose is streaming through xCloud WebRTC, so a build without the vendored WebRTC framework is invalid and should fail at build time rather than presenting a black non-streaming surface at runtime.

## 2026-05-19 - User-Visible App Name

Changed the user-visible tvOS app name from `Xbox` to `Xbox TV` because `Xbox` is reserved. The build product remains `XboxTV.app`, the target remains `Xbox`, and the bundle identifier remains `au.adamcoulter.xbox`.
