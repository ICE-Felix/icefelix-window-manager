# Changelog

## 0.6.2 - 2026-11-30 — Documentation

### Documentation
- The multi-window section of the README links to
  [Felix Deck](https://github.com/ICE-Felix/felix-deck), a complete app built
  on the multi-window API. No code changes.

## 0.6.1 - 2026-11-29 — Docking while windows are occluded

### Fixed
- **macOS:** a window attached with `windows.attach` while hidden now starts
  following its parent as soon as it is shown, even when it is occluded at
  that moment (screen locked, window on another Space). Until now the
  docking waited for macOS to report the window as visible, which never
  happens while it stays occluded, so the window was left behind when its
  parent moved. The same applies to a docked window hidden and shown again.

## 0.6.0 - 2026-11-29 — Multiple windows on macOS

### Added
- **`WindowManager.instance.windows` (macOS):** open additional windows, each
  running its own Flutter engine and controlled by the existing API from its
  own code.
  - `create` opens a window at a named entrypoint, with launch arguments,
    bounds and an option to start hidden.
  - `send` and `messages` pass standard-codec values between windows.
  - `attach` and `detach` dock a window to another so they move together.
  - `list`, `close`, `current`, `arguments` and `changes` cover the rest.
- **`IcefelixWindowManagerPlugin.onWindowCreated` (Swift):** hook for
  registering the app's plugins in the windows created this way.
- The example app opens a docked second window.

### Fixed
- **macOS:** `startDrag()` no longer makes the window jump when it is called
  after the mouse-down event has passed, which is the normal case from a
  Flutter gesture callback such as `onPanStart`.

### Notes
- No existing API changed. On Windows and Linux `windows.isSupported` is
  false, the new methods fail with `UnsupportedError`, and nothing touches a
  platform channel.
- Entrypoints have to be declared in the same file as `main`.
- Windows created with `create` are force-closed when the last window the app
  created itself closes.
- The multi-window integration tests run with `flutter drive` (see the header
  of `example/integration_test/multi_window_integration_test.dart`).

### Known issues
- macOS logs "Communicating on a dead channel." when a created window closes.
  It comes from the Flutter engine during shutdown and has no visible effect.

## 0.5.1 - 2026-11-29 — Maintenance: bug fixes from a code and security review

### Fixed
- The first display notification no longer reports already connected monitors
  as added: `ensureInitialized` seeds every connected display.
- `ensureInitialized` no longer overwrites a snapshot pushed by the native side
  while it is still running, and a second overlapping call throws `StateError`.
- **macOS:** `close()` works on frameless and non-closable windows.
- **macOS:** `setSize`, `setBounds` and drag-resize clamp to the minimum and
  maximum size.
- **macOS:** a close request is allowed when Dart does not answer within 5 s
  (a listener that never completes), matching Windows.
- **macOS:** a hidden window reports `hidden` instead of `maximized`, and
  `hide()`/`show()` push a snapshot.
- **macOS:** no crash when no screen is attached; reading the snapshot fails
  with `PlatformException(code: 'no_screens')` instead.
- **macOS:** `startResize` does nothing when no mouse button is pressed.
- The podspec version follows the package version again.
- `pana` reports 160/160 again: formatting of the example integration tests
  and self-contained analysis options.

### Changed
- **`setBounds(display:)` now does what its documentation says:** when both a
  position and a display are given, the position is relative to that display's
  origin, and an unknown display id throws
  `PlatformException(code: 'display_not_found')`. Until now the display was
  ignored on every platform and the position was treated as global. If you
  pass global coordinates together with `display:`, drop the `display:`
  argument. With a size only, the display is still ignored.
- Geometry arguments are validated before they reach native code: NaN,
  infinite or negative sizes and non-finite positions, opacity and shape points
  throw `ArgumentError`. An infinite maximum size is still accepted and leaves
  that axis unbounded.
- `ensureInitialized` also loads the display list; it fails if that call fails.
- Documentation: `setIcon` must be given a path from a trusted source and sets
  the Dock icon on macOS; `WindowSnapshot.alwaysOnTop` is the last value set
  through this API on Windows and Linux.

### Known issues
- Linux and Windows fixes found in the same review (registrar lifetime, min/max
  hints and refresh rate on Linux; `destroy()` during a pending close request
  and mixed-DPI coordinates on Windows) are tracked for a later release.

## 0.5.0 - 2026-06-08 — Swift Package Manager support (pub.dev 160/160)

### Added
- **Swift Package Manager support on macOS.** Added
  `macos/icefelix_window_manager/Package.swift` and moved the Swift sources to
  `macos/icefelix_window_manager/Sources/icefelix_window_manager/`. CocoaPods
  remains fully supported (the podspec now points at the new source location),
  so existing apps are unaffected. This earns the final 10 pub points
  (Platform support 20/20) → **pana 160/160**.

### Fixed
- Removed unreachable `homepage`/`funding` URLs on `icefelix.com` from the
  pubspec (kept the working GitHub Sponsors funding link).

## 0.4.2 - 2026-05-25 — Description & docs update

### Fixed
- Package description now mentions Linux alongside macOS and Windows.
- README migration section updated to reference `^0.4.0`.

## 0.4.1 - 2026-05-25 — Integration test fixes for Linux headless

### Fixed
- `flutter test -d linux` (headless, no real GtkWindow) now passes
  14/14: GTK-dependent tests auto-skip via a `hasRealWindow` probe.
- Added `WindowManager.refreshSnapshot()` (`@visibleForTesting`) for
  pull-based snapshot polling in integration tests.
- Made `install_signal_handlers` idempotent (prevents signal handler
  duplication on repeated `ensureInitialized` calls).

## 0.4.0 - 2026-05-24 — Linux support

Adds Linux as a first-class platform alongside macOS and Windows. Both
X11 and Wayland are supported; the Wayland-position-is-null reality is
honored via the existing nullable `WindowBoundsRaw.position` field
(no schema change).

### Added
- **Linux native backend** (`linux/`): GTK 3 + Pigeon GObject
  implementation of the full `WindowHostApi` surface.
- Real GdkMonitor enumeration with hot-plug signals
  (`monitor-added`/`monitor-removed` → `onDisplaysChanged`).
- Two-pass close interception via `delete-event` ↔ `onCloseRequest`,
  honoring `WindowManager.events` `sync: true` contract.
- `startDrag` and `startResize` with captured button-press context.
- `setBackgroundColor` via `GtkCssProvider`.
- `scripts/xvfb-with-wm.sh` wrapper for headless integration tests.
- 4 Linux-specific integration tests (X11 position, Wayland position).

### Known limitations on Linux
- `setShape` is a no-op (logs a one-shot warning). Real impl deferred
  to a 0.4.x patch.
- `setMovable` is flag-only; GTK exposes no titlebar-drag-disable API.
- `setAlwaysOnTop` is best-effort on Wayland (compositors may ignore
  `keep_above` without `wlr-layer-shell`).
- Stable display IDs concatenate `manufacturer|model`; falls back to
  `linux-monitor-N` on VMs / virtual displays.
- Headless integration tests (via xvfb + openbox) cannot validate
  FlutterApi push-channel behavior during `testWidgets` due to a
  flutter_linux + `LiveTestWidgetsFlutterBinding` interaction.
  Manual GNOME smoke testing is recommended for full validation.

### Tested on
Ubuntu 24.04.4 LTS ARM64, Flutter 3.44 stable, GTK 3.24, GNOME 46
(both X11 and Wayland sessions).

## 0.3.0 - 2026-05-24 — Monolithic cross-platform release

Major restructuring: collapses the four federated packages into a single
plugin. No API changes from 0.2.1 — same `WindowManager`, same setters,
same events, same `setShape`. Just one package on pub.dev instead of four.

### Changed
- **Layout: federated → monolithic.** The native code for macOS (Swift +
  AppKit) and Windows (C++ + Win32) now ships inside the same
  `icefelix_window_manager` package as the Dart API. The four packages
  used in 0.2.x are collapsed into one:
  - `icefelix_window_manager_macos@0.2.0` — **discontinued**, code merged
  - `icefelix_window_manager_windows@0.2.0` — **discontinued**, code merged
  - `icefelix_window_manager_platform_interface@0.2.0` — **discontinued**,
    schema and abstract base merged in
  - `icefelix_window_manager@0.2.1` → **`icefelix_window_manager@0.3.0`**
- Pigeon-generated bindings now live at `lib/src/messages.g.dart`,
  `macos/Classes/Messages.g.swift`, `windows/messages.g.{h,cpp}` inside
  the single package.
- Swift plugin class renamed `IcefelixWindowManagerMacosPlugin` →
  `IcefelixWindowManagerPlugin`. Windows C-API plugin class renamed
  similarly. App code does not import these directly so this is
  transparent; only an issue if you were manually invoking
  `IcefelixWindowManagerMacos.registerWith()` — Flutter now
  auto-registers via the `pluginClass` in pubspec.yaml.

### Why
The federated pattern is recommended when multiple vendors own different
platform impls (e.g. Google maintains macOS, community maintains Linux
for a Google plugin). For a single-owner plugin, the federated overhead
— four pubspecs to keep in sync, four CHANGELOGs, version-coordination
bugs every time the schema changes — outweighs the benefits. v0.2.0
shipped with a real broken dep-version mismatch that we papered over in
0.2.1; rather than continue to maintain four packages, we collapse to
one.

### Migration
```yaml
# Before (any 0.2.x):
dependencies:
  icefelix_window_manager: ^0.2.0     # the only thing you wrote anyway
# Plus possibly indirect deps on _macos, _windows, _platform_interface

# After (0.3.0):
dependencies:
  icefelix_window_manager: ^0.3.0     # same one-line dep, fewer transitive packages
```

If your code did `IcefelixWindowManagerMacos.registerWith()` or
`IcefelixWindowManagerWindows.registerWith()` directly, **remove those
calls** — Flutter now auto-registers the plugin via the pubspec
`pluginClass` declarations.

### Verified
- 72 unit tests pass
- 10 integration tests pass on real macOS NSWindow (including the
  `setMaxSize honored by maximize() in frame coords` and `preventClose:
  synchronous preventDefault blocks close` regression contracts)

## 0.2.1 - 2026-05-24

### Changed
- Dependency on `icefelix_window_manager_platform_interface` bumped to
  `^0.2.0` so the new `setShape` API resolves to a platform interface
  version that actually declares the channel. The 0.2.0 release shipped
  with stale `^0.1.0` constraints and the Pigeon channel was missing at
  runtime — pana / pub.dev flagged the resulting compile error. No API
  changes; consumer apps should bump from 0.2.0 → 0.2.1.

## Unreleased

### Added
- `setShape(List<Offset>? points)` — sets the OS window region to a polygon
  defined by the given points (window-relative logical pixels). Pixels
  outside the polygon don't paint AND clicks pass through to the desktop
  (true non-rectangular hit-testing). Pass `null` to clear and restore the
  default rectangular region. Windows: `CreatePolygonRgn` + `SetWindowRgn`.
  macOS: `NSWindow.contentView.layer` mask (visual only — chrome stays
  rectangular; pair with `setFrameless(true)` for the expected effect).
  Linux: not implemented in v0.3.x.
- `example/polygon_demo/` — showcase Flutter Windows app exercising the
  new shape API together with `setFrameless`, `setOpacity`, `setSize`,
  `startDrag`, `minimize`, and `destroy`. Argv-parameterized so a launcher
  script can spawn a swarm of differently-shaped windows for promo art.
- Promo screenshot at `screenshots/polygon_promo.png` showing 10 such
  windows side-by-side. Declared via the pubspec `screenshots:` field for
  pub.dev rendering.

### Fixed
- `WindowManager.events` stream is now `sync: true` so a listener's
  synchronous `event.preventDefault()` on a `WindowCloseRequestEvent`
  actually blocks the close. Previously the default async broadcast queued
  the listener as a microtask, so the Pigeon-generated synchronous handler
  returned `allow` before the listener could vote — making the
  preventClose flow a silent no-op end-to-end on every platform.

## 0.2.0 - 2026-05-24

### Added
- Windows 10+ support via the new `icefelix_window_manager_windows` package (Win32 implementation, full 42-method `WindowHostApi` coverage). See its CHANGELOG for the platform-specific behavior + limitations.

### Changed
- `pubspec.yaml` `platforms:` now declares `windows:` alongside `macos:`.

## [0.1.0] - 2026-05-22 — First stable (macOS-only)

App-facing public API for the icefelix_window_manager federated plugin.
macOS implementation ships in v0.1.0 of `icefelix_window_manager_macos`;
Windows and Linux are on the roadmap.

### Public API surface (frozen for v0.1.x)
- `WindowManager` singleton: `ensureInitialized()`, `snapshot` (a
  `ValueListenable<WindowSnapshot>`), `events` stream, every setter for
  bounds / state / focus / drag-resize / lifecycle / title / properties /
  visual / close interception
- `WindowDisplays` sub-namespace with `list()`, `getCurrent()`,
  `getPrimary()`, and a broadcast `events` stream
  (`DisplayAdded/Removed/Changed`)
- `WindowPlatform` introspection (`target`, `displayServer`, `isSandboxed`)
- Sealed `WindowEvent` hierarchy (Resize, Move, Focus, StateChange,
  DisplayChange, CloseRequest) and `DisplayEvent` hierarchy
- `WindowCloseRequestEvent.preventDefault()` — sync, idempotent

### Coordinate semantics (documented)
- `setSize`, `setMinSize`, `setMaxSize`, and `snapshot.bounds.size` all
  share frame coordinates (titlebar included on styles that have one).

## [0.1.0-dev.3] - 2026-05-22

### Added (W2 — macOS native impl)
- `icefelix_window_manager_macos` package — Swift + AppKit implementation
  for macOS 10.15+
- All WindowHostApi methods backed by NSWindow APIs (bounds, state, focus,
  drag/resize, lifecycle, title/props, frameless, visual, multi-monitor,
  close interception)
- ForwardingWindowDelegate preserves Flutter's NSWindowDelegate while
  intercepting windowShouldClose: for preventClose flow
- 9 NSWindow notification observers + NSApplication.didChangeScreenParameters
  → 10 ms coalesced WindowFlutterApi.onSnapshotChanged / onDisplaysChanged
- DisplayRaw conversion uses CGDirectDisplayID (stable session ID),
  CGDisplayScreenSize for physicalSize, CGDisplayCopyDisplayMode for refresh rate

### Changed
- Pure-property setters (setTitle, setAlwaysOnTop, setOpacity, etc.) now
  explicitly call scheduleSnapshotEmit() since they don't trigger NSWindow
  notifications natively — fixes "snapshot doesn't update after property
  change" gap discovered during W2.5 integration testing

### W2 integration test coverage
- 7 integration tests on macOS verify happy paths end-to-end (ensureInitialized,
  setSize, setTitle, setAlwaysOnTop, platform.target, displays.list, minimize→restore)
- Comprehensive testbed app at packages/icefelix_window_manager_macos/example/
  mirrors design spec §7 manual checklist for fast verification

## [0.1.0-dev.1] - 2026-05-22

### Added (W1 — Dart foundation)
- `WindowManager` singleton with `ensureInitialized()` (throws `StateError`
  on double-call, `UnsupportedError` on android/ios/web/fuchsia)
- `ValueListenable<WindowSnapshot>` as single source of truth (throws
  `StateError` on pre-init access)
- Full API surface: bounds, size, position, state, focus, drag/resize,
  lifecycle (close/destroy), title, properties, frameless, visual,
  close interception
- `WindowDisplays` sub-namespace with hot-plug events (broadcast stream
  emitting `DisplayAddedEvent` / `DisplayRemovedEvent` / `DisplayChangedEvent`)
- `WindowPlatform` runtime introspection (display server detection,
  sandbox detection, target platform)
- Sealed `WindowEvent` hierarchy (Resize, Move, Focus, StateChange,
  DisplayChange, CloseRequest)
- Sealed `DisplayEvent` hierarchy (Added, Removed, Changed)
- `WindowCloseRequestEvent.preventDefault()` (idempotent, sync-only)

### Notes
- Native implementations pending: macOS (W2), Windows (W3), Linux (W4)
- API surface frozen for v0.1.0
