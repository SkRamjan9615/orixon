# ORIXON Senior Engineering Audit & Improvement Roadmap

Audit baseline: `security/harden-file-hub` at `25d3de11a9568d8150eb3089a1b37b0877a6a335` (2026-11-28).
This is a source-level review, not a claim that every hardware/device scenario has been tested.

## Product direction

Build ORIXON as a reliable, privacy-conscious multimedia hub for Android phones and Android TV:
- Live TV / IPTV and M3U playlist management
- Local media library and playback
- File management and controlled local sharing
- WebX browser
- TV-friendly launcher and settings

Use leading products as quality references, not as features to copy blindly. Prioritize correctness, accessibility, predictable controls, privacy, and maintainability over feature count.

## P0 — correctness, user trust, and security

1. **Never alter system volume on launch.** Current native startup code forces media volume to 75% multiple times in `MainActivity.onCreate`; the launcher also invokes the same operation before its startup chime. Remove this behavior. A startup animation/sound must respect the user's existing mute and volume state.
2. **Remove misleading media claims.** The current HDR-labelled modes apply Flutter color matrices; they are not an HDR10 output pipeline. The current VR-labelled modes transform/crop a flat video surface and show a side-by-side view; they are not a verified spherical 360-degree renderer. Keep these hidden or label them clearly as experimental visual effects until real rendering pipelines and device tests exist.
3. **Keep sharing secure by default.** Maintain TLS verification, authenticated Wi-Fi portal, strict path confinement, bounded downloads/uploads and safe ZIP extraction. FTP remains disabled until authentication, root confinement, passive/active mode behavior and tests are complete.
4. **Harden Android file opening/sharing.** Do not fall back to `file://` URIs on Android N+ when FileProvider cannot create a content URI. Return a clear error instead. Test internal storage, removable SD/USB, content URIs, APKs and large files.
5. **Permission minimization.** Audit every manifest permission against a user-visible feature and runtime request. Avoid broad storage, microphone, package-install and network permissions unless the user invokes the feature that needs them. Explain why each permission is requested.
6. **WebX privacy/security.** Retain HTTPS-first navigation, Safe Browsing, disabled file/content access and blocked mixed content. Add clear-data controls (cookies, cache, history, downloads), per-site permissions, download confirmation and robust redirect/URL validation. Current ad blocking is a small host denylist, not comprehensive tracker protection; describe it honestly.
7. **No silent failures for critical actions.** Replace empty catch blocks around user-visible file, playback, permission, import/export and network actions with safe, actionable error states and logs that do not expose secrets.

## P1 — playback and library reliability

1. Add a playback test matrix for H.264/H.265/VP9/AV1, MP4/MKV/TS/M3U8, AAC/MP3/FLAC/AC3/EAC3, subtitle formats, variable frame rate, rotation, damaged files, HTTP redirects, headers and network interruptions. Results must be device/codec-specific; never promise universal codec support.
2. Verify hardware decoding fallback and audio passthrough against actual Android TV/phone hardware. Do not label passthrough as Dolby Atmos unless the device, codec, output route and receiver confirm it.
3. Persist playback position safely (throttled writes and final save on pause/exit), restore it accurately, and handle missing/deleted media gracefully.
4. Improve Live TV: deterministic M3U matching, import preview, duplicate/invalid URL diagnostics, category/channel numbering safety, per-stream headers, reconnect/backoff, timeout controls, and clear buffering/error states. Do not claim DRM support without validating license flows and legal playback rights.
5. Improve local library scanning: incremental MediaStore scans, cancellation, removable-volume detection, permission recovery, deduplication, and bounded thumbnail caching. Avoid rescanning the entire device on every screen open.
6. Make recent-history queries bounded and deduplicated. Keep database indexes and migration tests aligned with real query patterns.

## P1 — premium UX and accessibility

1. Establish one design system: spacing, typography, iconography, focus states, motion durations, surfaces and semantic colors. Keep the existing dark cinematic direction but avoid neon overload and inconsistent accent colors.
2. Make phone and 10-foot TV layouts deliberate: D-pad focus order, visible focus ring, remote Back behavior, readable distance typography, overscan-safe margins, and touch targets.
3. Support reduced motion, screen readers/semantics, font scaling, contrast, keyboard navigation and landscape/portrait transitions.
4. Add polished loading, empty, offline, permission-denied, playback-failed and retry states. Avoid blocking startup with long splash animations or audio.
5. Provide one coherent navigation model and searchable settings. Remove duplicate settings and controls that do not change actual behavior.

## P2 — capabilities to add only after validation

- Favorites, playlists and smart collections for local media.
- Reliable subtitle discovery/download with explicit user consent and source attribution.
- Audio-only library/player and background audio controls.
- Queue management, resume-next, sleep timer and playback speed persistence.
- M3U editor/validator with preview and export.
- Secure device-to-device transfer using authenticated local pairing and explicit confirmation; keep Android Sharesheet as the platform fallback.
- Browser tab isolation, private mode, site permissions and clear browsing data.
- Optional encrypted backup/restore with schema versioning and integrity checks.
- TV remote onboarding and optional phone-as-remote only if a secure pairing protocol is implemented.

## Remove, defer, or relabel

- Remove forced startup volume changes and any startup sound behavior that overrides system mute/volume.
- Remove unverified HDR10 / HDR+ / Dolby Atmos / full VR 360 claims; use accurate experimental labels until verified.
- Keep FTP unavailable rather than exposing an insecure or incomplete server.
- Remove dead settings, fake toggles, duplicate providers, unused permissions and UI that advertises unsupported platforms/features.
- Do not add accounts, cloud sync, analytics, ads or telemetry by default. Any future optional service must be transparent and consent-based.

## Engineering quality gates

- Every fix gets a regression test where practical.
- Run formatter, full Flutter analyze, full Flutter test suite, and Android debug build on the feature branch.
- Add Kotlin/native tests or instrumentation coverage for platform bridges and file/permission handling.
- Test on at least one low-memory phone, one modern phone, and one Android TV / remote-control device before release claims.
- Measure cold start, memory, battery, scan duration, player startup, dropped frames and network recovery.
- Maintain dependency/license inventory, privacy policy, security policy, release notes and reproducible signed release builds.
- Do not merge into `main` until review and CI pass. Do not describe debug artifacts as production releases.

## Work order

P0 trust/security fixes -> media playback correctness -> library and IPTV reliability -> TV/mobile UX/accessibility -> optional new features. Each stage must be independently tested and releasable.
