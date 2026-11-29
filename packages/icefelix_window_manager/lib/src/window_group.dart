// Copyright 2026 icefelix.com. BSD-3-Clause.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'window_snapshot.dart';

/// Identifier of one window of the running app. **Valid only for the current
/// process session**: ids are assigned as windows open and are never reused
/// while the app runs.
extension type const WindowId(int value) {}

/// A message received from another window of the same app.
@immutable
class WindowMessage {
  const WindowMessage({required this.from, required this.data});

  /// The window that sent the message.
  final WindowId from;

  /// The payload, as passed to [WindowGroup.send].
  final Object? data;

  @override
  String toString() => 'WindowMessage(from: ${from.value}, data: $data)';
}

/// Multi-window sub-namespace.
///
/// Access via `WindowManager.instance.windows`.
///
/// Every window runs its own Flutter engine and therefore its own Dart
/// isolate: windows share no memory. Each window starts at its own top-level
/// entrypoint function, calls `WindowManager.instance.ensureInitialized()`,
/// and from then on the rest of the `WindowManager` API controls *that*
/// window. Windows coordinate through [send] and [messages].
///
/// **Platform support:** macOS only. On other platforms [isSupported] is
/// false, [current] is `WindowId(1)`, [list] returns just that id, and every
/// other method throws [UnsupportedError].
class WindowGroup {
  WindowGroup._();

  /// Channel name shared with the native implementations.
  @visibleForTesting
  static const String channelName = 'icefelix_window_manager/windows';

  static const MethodChannel _channel = MethodChannel(channelName);
  static const WindowId _fallbackId = WindowId(1);

  final StreamController<List<WindowId>> _changes =
      StreamController<List<WindowId>>.broadcast();

  // Messages can arrive between `ensureInitialized()` completing and the app
  // subscribing to [messages]; they are held here until the first listener.
  final List<WindowMessage> _backlog = <WindowMessage>[];
  late final StreamController<WindowMessage> _messages =
      StreamController<WindowMessage>.broadcast(onListen: _flushBacklog);

  WindowId? _current;
  String? _arguments;
  bool _supported = false;

  /// Whether this platform can open additional windows.
  ///
  /// Throws [StateError] before `WindowManager.ensureInitialized()` completes.
  bool get isSupported {
    _requireInitialized();
    return _supported;
  }

  /// The id of the window this code is running in.
  ///
  /// Throws [StateError] before `WindowManager.ensureInitialized()` completes.
  WindowId get current => _requireInitialized();

  /// The `arguments` string this window was created with, or null for a
  /// window the app created itself (such as the main window).
  ///
  /// Throws [StateError] before `WindowManager.ensureInitialized()` completes.
  String? get arguments {
    _requireInitialized();
    return _arguments;
  }

  /// Messages sent to this window by other windows. **Broadcast stream.**
  ///
  /// Messages that arrive before the first listener subscribes are kept and
  /// delivered to that first listener.
  Stream<WindowMessage> get messages => _messages.stream;

  /// Emits the ids of all open windows whenever a window opens or closes.
  /// **Broadcast stream.**
  Stream<List<WindowId>> get changes => _changes.stream;

  /// Opens a new window that runs [entrypoint] in its own Flutter engine.
  ///
  /// [entrypoint] is the name of a top-level function annotated with
  /// `@pragma('vm:entry-point')` and **declared in the same file as `main`**:
  /// macOS resolves entrypoints only in the app's main library. It must call
  /// `WindowManager.instance.ensureInitialized()`; the returned future
  /// completes once it has, so the new window can be messaged or attached
  /// right away.
  ///
  /// [arguments] is handed to the new window as [WindowGroup.arguments].
  ///
  /// [bounds] uses the same coordinates as `WindowManager.setBounds`: the
  /// size is the window frame size and the position is in global virtual
  /// desktop coordinates. Without a position the window is centered; without
  /// [bounds] it also gets a default size.
  ///
  /// With [visible] false the window stays hidden until its own code calls
  /// `WindowManager.instance.show()`, which avoids showing a default-looking
  /// window before it has styled itself (for example as frameless).
  ///
  /// Each window costs one additional Flutter engine. Plugins other than this
  /// one are available in the new window only if the host app registers them
  /// for it; see the README section on multiple windows.
  ///
  /// Throws a [PlatformException] with code `window_start_failed` if the
  /// window's Dart side does not start in time (for example because
  /// [entrypoint] does not exist), and [ArgumentError] if [entrypoint] is
  /// empty or [bounds] holds a NaN, infinite or negative value.
  /// Throws [UnsupportedError] where [isSupported] is false.
  Future<WindowId> create({
    required String entrypoint,
    String? arguments,
    WindowBounds? bounds,
    bool visible = true,
  }) async {
    if (entrypoint.isEmpty) {
      throw ArgumentError.value(entrypoint, 'entrypoint', 'must not be empty');
    }
    final position = bounds?.position;
    final size = bounds?.size;
    if (position != null) {
      _checkFinite(position.dx, 'bounds.position.dx');
      _checkFinite(position.dy, 'bounds.position.dy');
    }
    if (size != null) {
      _checkFinite(size.width, 'bounds.size.width', nonNegative: true);
      _checkFinite(size.height, 'bounds.size.height', nonNegative: true);
    }
    final id = await _invoke<int>('create', <String, Object?>{
      'entrypoint': entrypoint,
      'arguments': arguments,
      'x': position?.dx,
      'y': position?.dy,
      'width': size?.width,
      'height': size?.height,
      'visible': visible,
    });
    return WindowId(id!);
  }

  /// The ids of all open windows, in creation order.
  Future<List<WindowId>> list() async {
    if (!_requireSupportKnown()) return const <WindowId>[_fallbackId];
    final ids = await _channel.invokeListMethod<int>('list');
    return _toIds(ids ?? const <int>[]);
  }

  /// Asks window [id] to close, exactly as if that window had called
  /// `WindowManager.instance.close()`: a window that set `preventClose` gets
  /// a close request it may refuse.
  ///
  /// Throws a [PlatformException] with code `window_not_found` if no open
  /// window has that id.
  Future<void> close(WindowId id) =>
      _invoke<void>('close', <String, Object?>{'id': id.value});

  /// Sends [data] to window [to], where it arrives on [messages].
  ///
  /// [data] must be a value the standard message codec supports: null, bool,
  /// num, String, typed data, and lists and maps of those.
  ///
  /// Throws a [PlatformException] with code `window_not_found` if no open
  /// window has that id.
  Future<void> send(WindowId to, Object? data) => _invoke<void>(
        'send',
        <String, Object?>{'to': to.value, 'data': data},
      );

  /// Docks window [child] to this window: from now on, moving this window
  /// moves [child] by the same amount. [child] can still be moved on its own
  /// and keeps its position relative to this window afterwards.
  ///
  /// A window is docked to at most one other window; attaching it again moves
  /// it to the new one. A docked window stays in front of the window it is
  /// docked to. Closing either window ends the docking.
  ///
  /// Throws a [PlatformException] with code `window_not_found` if [child] is
  /// not open, or `invalid_argument` if [child] is this window or one this
  /// window is (directly or indirectly) docked to.
  Future<void> attach(WindowId child) =>
      _invoke<void>('attach', <String, Object?>{'child': child.value});

  /// Undoes [attach]. Does nothing if [child] is not docked to this window.
  ///
  /// Throws a [PlatformException] with code `window_not_found` if [child] is
  /// not open.
  Future<void> detach(WindowId child) =>
      _invoke<void>('detach', <String, Object?>{'child': child.value});

  // =========================================================================
  // INTERNAL
  // =========================================================================

  /// Called by `WindowManager.ensureInitialized`.
  @internal
  Future<void> initialize() async {
    _channel.setMethodCallHandler(_handleCall);
    try {
      final context =
          await _channel.invokeMapMethod<String, Object?>('getContext');
      _current = WindowId(context!['id']! as int);
      _arguments = context['arguments'] as String?;
      _supported = true;
    } on MissingPluginException {
      // No native multi-window implementation on this platform.
      _current = _fallbackId;
      _arguments = null;
      _supported = false;
    }
  }

  @internal
  void dispose() {
    _channel.setMethodCallHandler(null);
    _messages.close();
    _changes.close();
  }

  Future<void> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'onMessage':
        final args = call.arguments as Map<Object?, Object?>;
        final message = WindowMessage(
          from: WindowId(args['from']! as int),
          data: args['data'],
        );
        if (_messages.hasListener) {
          _messages.add(message);
        } else {
          _backlog.add(message);
        }
      case 'onWindowsChanged':
        final ids = (call.arguments as List<Object?>).cast<int>();
        _changes.add(_toIds(ids));
    }
  }

  void _flushBacklog() {
    if (_backlog.isEmpty) return;
    final pending = List<WindowMessage>.of(_backlog);
    _backlog.clear();
    pending.forEach(_messages.add);
  }

  List<WindowId> _toIds(List<int> ids) =>
      List<WindowId>.unmodifiable(ids.map(WindowId.new));

  WindowId _requireInitialized() {
    final id = _current;
    if (id == null) {
      throw StateError(
        'WindowManager.windows accessed before ensureInitialized(). '
        'Call `await WindowManager.instance.ensureInitialized()` first.',
      );
    }
    return id;
  }

  bool _requireSupportKnown() {
    _requireInitialized();
    return _supported;
  }

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) {
    if (!_requireSupportKnown()) {
      throw UnsupportedError(
        'WindowManager.windows.$method() is not supported on this platform.',
      );
    }
    return _channel.invokeMethod<T>(method, arguments);
  }
}

void _checkFinite(double value, String name, {bool nonNegative = false}) {
  if (value.isNaN || value.isInfinite) {
    throw ArgumentError.value(value, name, 'must be finite');
  }
  if (nonNegative && value < 0) {
    throw ArgumentError.value(value, name, 'must not be negative');
  }
}

// Internal factory (shared with WindowManager).
WindowGroup createWindowGroup() => WindowGroup._();
