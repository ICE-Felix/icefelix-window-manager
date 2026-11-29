# icefelix_window_manager

[![pub package](https://img.shields.io/pub/v/icefelix_window_manager.svg)](https://pub.dev/packages/icefelix_window_manager)
[![License: BSD-3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue.svg)](LICENSE)

Cross-platform window management for Flutter desktop apps. Control your app's own window — size, position, state, multi-monitor, frameless mode, custom shapes, and events — with a type-safe Pigeon-backed API and reactive `ValueListenable<WindowSnapshot>` as the single source of truth.

**v0.4.0 — single package, macOS + Windows + Linux native.** Adds Linux as a first-class platform alongside macOS and Windows. Both X11 and Wayland are supported. This release builds on v0.3.0's monolithic layout — macOS (Swift + AppKit), Windows (C++ + Win32), and Linux (C + GTK 3) all ship inside one package.

## Platform support

| Platform | Status |
|----------|--------|
| macOS 10.15+ | ✅ Shipping, including multiple windows (v0.6.0) |
| Windows 10+ | ✅ Shipping |
| Linux (X11 + Wayland) | ✅ Shipping (v0.4.0) |

## Installation

```bash
flutter pub add icefelix_window_manager
```

## Quick start

```dart
import 'package:flutter/material.dart';
import 'package:icefelix_window_manager/icefelix_window_manager.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WindowManager.instance.ensureInitialized();
  runApp(const MyApp());
}
```

## API overview

```dart
// Reactive UI — single source of truth
ValueListenableBuilder<WindowSnapshot>(
  valueListenable: WindowManager.instance.snapshot,
  builder: (context, snap, _) => Text('${snap.bounds.size}'),
);

// Imperative ops
await WindowManager.instance.setSize(const Size(1024, 768));
await WindowManager.instance.center();
await WindowManager.instance.setAlwaysOnTop(true);

// Multiple windows (macOS) — see the section below
final second = await WindowManager.instance.windows.create(entrypoint: 'secondMain');
await WindowManager.instance.windows.attach(second);

// Multi-monitor
final displays = await WindowManager.instance.displays.list();
await WindowManager.instance.moveToDisplay(displays.last.id);

// Events with exhaustive pattern matching (Dart 3 sealed)
WindowManager.instance.events.listen((event) {
  switch (event) {
    case WindowResizeEvent(:final newSize): print('Resized to $newSize');
    case WindowCloseRequestEvent(:final preventDefault):
      preventDefault();
      // Show dialog, then if confirmed: WindowManager.instance.destroy();
    default: // exhaustive
  }
});
```

## Multiple windows (macOS)

Open more windows, let them talk to each other, and dock them so they move
together. Available on **macOS only**; on Windows and Linux
`WindowManager.instance.windows.isSupported` is `false` and `create` throws
`UnsupportedError`.

Every window runs its own Flutter engine, so windows share no memory. Each
one starts at its own entrypoint and then uses the regular `WindowManager`
API to control itself.

```dart
// main.dart — entrypoints must be declared in the same file as `main`.
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WindowManager.instance.ensureInitialized();
  runApp(const PlayerApp());
}

@pragma('vm:entry-point')
Future<void> playlistMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WindowManager.instance.ensureInitialized();
  await WindowManager.instance.setFrameless(true);
  await WindowManager.instance.show();
  runApp(const PlaylistApp());
}
```

```dart
final windows = WindowManager.instance.windows;

// Open a window under this one, hidden until it has styled itself.
final playlist = await windows.create(
  entrypoint: 'playlistMain',
  arguments: 'compact',
  bounds: const WindowBounds(position: Offset(100, 400), size: Size(275, 116)),
  visible: false,
);

// Dock it: dragging this window now drags the playlist too.
await windows.attach(playlist);

// Talk to it. Payloads are standard-codec values (maps, lists, strings…).
await windows.send(playlist, {'track': 3});
windows.messages.listen((message) => print('${message.from}: ${message.data}'));

// Follow windows opening and closing.
windows.changes.listen((ids) => print('open windows: $ids'));
```

Things to know:

- **Plugins in the new windows.** A new engine starts with only this plugin
  registered. To use your other plugins there, add this once to
  `macos/Runner/MainFlutterWindow.swift`:

  ```swift
  import icefelix_window_manager

  // in awakeFromNib, after RegisterGeneratedPlugins(registry: flutterViewController)
  IcefelixWindowManagerPlugin.onWindowCreated = { controller in
    RegisterGeneratedPlugins(registry: controller)
  }
  ```

- **Cost.** Each additional window costs one Flutter engine. As a rough
  guide, a nearly empty second window added about 45 MB to a release build on
  an Apple Silicon Mac (one measurement, not a benchmark).
- **State.** Keep shared state in one window (usually the first) and have the
  others send it commands.
- **Docking.** A docked window stays in front of the window it is docked to
  and is hidden and minimized with it. Docking only applies while both
  windows are visible, so a window created with `visible: false` can be
  attached right away and starts following once it calls `show()`.
- **Lifetime.** Windows created with `create` are force-closed when the last
  window the app created itself closes, without asking their `preventClose`.
  `windows.close(id)`, by contrast, is a request the target can refuse.
- **`create` waits** until the new window has called `ensureInitialized()`,
  and fails with `window_start_failed` after 10 seconds if it never does. The
  window appears only once that has happened.
- **Messages** sent to a window that is not listening yet are kept, up to the
  most recent 1000.

For a complete app built on this API, see
[Felix Deck](https://github.com/ICE-Felix/felix-deck): an audio player whose
player, equalizer and playlist are three separate windows that dock
magnetically, move as one unit and exchange state through messages.

## Showcase: polygon-shaped windows

`setShape` lets the OS window itself be non-rectangular — pixels outside
the polygon don't paint AND clicks pass through to the desktop. A small
runnable example lives at `example/polygon_demo`:

![10 polygon-shaped counter windows running side by side](screenshots/polygon_promo.png)

```dart
await WindowManager.instance.setFrameless(true);
await WindowManager.instance.setShape([
  for (var i = 0; i < 6; i++)
    Offset(180 + 180 * cos(-pi / 2 + i * pi / 3),
           180 + 180 * sin(-pi / 2 + i * pi / 3)),
]);
```

## Migrating from 0.2.x

`dependencies: icefelix_window_manager: ^0.4.0` — that's it. If you ever called `IcefelixWindowManagerMacos.registerWith()` or `IcefelixWindowManagerWindows.registerWith()` directly, remove those calls. Flutter now auto-registers the plugin via the pubspec `pluginClass` declarations. Nothing else changes.

## Linux

Linux support (X11 + Wayland via GTK 3) ships in v0.4.0. Both display servers are supported; Wayland's position-is-null reality is honored via the existing nullable `WindowBoundsRaw.position` field. See CHANGELOG.md for known limitations (`setShape` is a no-op pending a follow-up patch). Track development on [GitHub](https://github.com/ICE-Felix/icefelix-window-manager).

## License

BSD-3-Clause © 2026 icefelix.com — Alex Bordei <alex.bordei@icefelix.com>
