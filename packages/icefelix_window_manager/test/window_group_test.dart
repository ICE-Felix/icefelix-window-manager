// Copyright 2026 icefelix.com. BSD-3-Clause.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:icefelix_window_manager/icefelix_window_manager.dart';
import 'package:icefelix_window_manager/src/window_group.dart';

const MethodChannel _channel = MethodChannel(WindowGroup.channelName);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late WindowGroup windows;

  /// Installs a fake native side. [responses] maps a method name to the value
  /// it returns; unlisted methods return null.
  void mockNative([
    Map<String, Object? Function(MethodCall)> responses = const {},
  ]) {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'getContext' && !responses.containsKey('getContext')) {
        return <String, Object?>{'id': 1, 'arguments': null};
      }
      return responses[call.method]?.call(call);
    });
  }

  /// Simulates a call from the native side into this window.
  Future<void> pushFromNative(String method, Object? arguments) async {
    await messenger.handlePlatformMessage(
      WindowGroup.channelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );
  }

  setUp(() {
    calls = <MethodCall>[];
    windows = createWindowGroup();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_channel, null);
    windows.dispose();
  });

  test('dispose before initialize does not touch the platform channel', () {
    // Regression: resetForTesting() used to require an initialized binary
    // messenger even when nothing had been initialized.
    createWindowGroup().dispose();
    expect(calls, isEmpty);
  });

  group('before initialization', () {
    test('current, arguments and isSupported throw StateError', () {
      expect(() => windows.current, throwsStateError);
      expect(() => windows.arguments, throwsStateError);
      expect(() => windows.isSupported, throwsStateError);
    });

    test('create throws StateError', () {
      expect(() => windows.create(entrypoint: 'other'), throwsStateError);
    });
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    group('on $platform', () {
      setUp(() async {
        debugDefaultTargetPlatformOverride = platform;
        mockNative();
        await windows.initialize();
      });

      test('reports a single unsupported window without calling native',
          () async {
        expect(windows.isSupported, isFalse);
        expect(windows.current, const WindowId(1));
        expect(windows.arguments, isNull);
        expect(await windows.list(), const [WindowId(1)]);
        expect(calls, isEmpty);
      });

      test('every other method fails its future with UnsupportedError', () {
        // The futures fail; nothing is thrown at the call site, so
        // `unawaited(...)` and `.catchError(...)` behave as expected.
        final futures = <Future<void>>[
          windows.create(entrypoint: 'other'),
          windows.close(const WindowId(2)),
          windows.send(const WindowId(2), 'x'),
          windows.attach(const WindowId(2)),
          windows.detach(const WindowId(2)),
        ];
        for (final future in futures) {
          expect(future, throwsUnsupportedError);
        }
      });
    });
  }

  test('macOS without the native plugin falls back to a single window',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await windows.initialize();

    expect(windows.isSupported, isFalse);
    expect(windows.current, const WindowId(1));
    expect(() => windows.create(entrypoint: 'other'), throwsUnsupportedError);
  });

  group('with a native implementation', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);

    test('initialize reads this window id and launch arguments', () async {
      mockNative({
        'getContext': (_) => <String, Object?>{'id': 3, 'arguments': 'eq'},
      });
      await windows.initialize();

      expect(windows.isSupported, isTrue);
      expect(windows.current, const WindowId(3));
      expect(windows.arguments, 'eq');
    });

    test('create sends entrypoint, arguments, bounds and visibility', () async {
      mockNative({'create': (_) => 2});
      await windows.initialize();

      final id = await windows.create(
        entrypoint: 'playlistMain',
        arguments: 'dark',
        bounds: const WindowBounds(
          position: Offset(10, 20),
          size: Size(300, 200),
        ),
        visible: false,
      );

      expect(id, const WindowId(2));
      expect(calls.last.method, 'create');
      expect(calls.last.arguments, <String, Object?>{
        'entrypoint': 'playlistMain',
        'arguments': 'dark',
        'x': 10.0,
        'y': 20.0,
        'width': 300.0,
        'height': 200.0,
        'visible': false,
      });
    });

    test('create without bounds sends no geometry and is visible', () async {
      mockNative({'create': (_) => 2});
      await windows.initialize();

      await windows.create(entrypoint: 'playlistMain');

      final args = calls.last.arguments as Map<Object?, Object?>;
      expect(args['x'], isNull);
      expect(args['y'], isNull);
      expect(args['width'], isNull);
      expect(args['height'], isNull);
      expect(args['visible'], isTrue);
    });

    test('create rejects an empty entrypoint without calling native', () async {
      mockNative();
      await windows.initialize();
      calls.clear();

      await expectLater(
        windows.create(entrypoint: ''),
        throwsArgumentError,
      );
      expect(calls, isEmpty);
    });

    test('create rejects sizes and positions native cannot represent',
        () async {
      mockNative();
      await windows.initialize();
      calls.clear();

      for (final bounds in const [
        WindowBounds(position: Offset(double.nan, 0), size: Size(1, 1)),
        WindowBounds(position: Offset(0, double.infinity), size: Size(1, 1)),
        WindowBounds(position: Offset(-1e9, 0), size: Size(1, 1)),
        WindowBounds(size: Size(double.infinity, 1)),
        WindowBounds(size: Size(1, -1)),
        WindowBounds(size: Size(0, 100)),
        WindowBounds(size: Size(3e9, 3e9)),
      ]) {
        await expectLater(
          windows.create(entrypoint: 'other', bounds: bounds),
          throwsArgumentError,
        );
      }
      expect(calls, isEmpty);
    });

    test('create surfaces the native start failure', () async {
      mockNative({
        'create': (_) => throw PlatformException(code: 'window_start_failed'),
      });
      await windows.initialize();

      await expectLater(
        windows.create(entrypoint: 'missing'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'window_start_failed',
          ),
        ),
      );
    });

    test('list returns ids in the order native reports them', () async {
      mockNative({
        'list': (_) => <int>[1, 2, 5],
      });
      await windows.initialize();

      expect(
        await windows.list(),
        const [WindowId(1), WindowId(2), WindowId(5)],
      );
    });

    test('close, attach and detach address the given window', () async {
      mockNative();
      await windows.initialize();

      await windows.close(const WindowId(4));
      expect(calls.last.method, 'close');
      expect(calls.last.arguments, <String, Object?>{'id': 4});

      await windows.attach(const WindowId(5));
      expect(calls.last.method, 'attach');
      expect(calls.last.arguments, <String, Object?>{'child': 5});

      await windows.detach(const WindowId(6));
      expect(calls.last.method, 'detach');
      expect(calls.last.arguments, <String, Object?>{'child': 6});
    });

    test('send passes the target and a structured payload', () async {
      mockNative();
      await windows.initialize();

      await windows.send(const WindowId(2), <String, Object?>{'volume': 0.5});

      expect(calls.last.method, 'send');
      expect(calls.last.arguments, <String, Object?>{
        'to': 2,
        'data': <String, Object?>{'volume': 0.5},
      });
    });

    test('messages delivers what other windows send', () async {
      mockNative();
      await windows.initialize();
      final received = <WindowMessage>[];
      final subscription = windows.messages.listen(received.add);

      await pushFromNative('onMessage', <String, Object?>{
        'from': 2,
        'data': 'play',
      });

      expect(received, hasLength(1));
      expect(received.single.from, const WindowId(2));
      expect(received.single.data, 'play');
      await subscription.cancel();
    });

    test('messages received before the first listener are not lost', () async {
      mockNative();
      await windows.initialize();

      await pushFromNative('onMessage', <String, Object?>{
        'from': 2,
        'data': 'first',
      });
      await pushFromNative('onMessage', <String, Object?>{
        'from': 2,
        'data': 'second',
      });

      final received = <Object?>[];
      final subscription = windows.messages.listen((m) => received.add(m.data));
      await pushFromNative('onMessage', <String, Object?>{
        'from': 2,
        'data': 'third',
      });
      await Future<void>.delayed(Duration.zero);

      expect(received, ['first', 'second', 'third']);
      await subscription.cancel();
    });

    test('the backlog keeps only the most recent messages', () async {
      mockNative();
      await windows.initialize();

      for (var i = 0; i < WindowGroup.maxBacklog + 5; i++) {
        await pushFromNative('onMessage', <String, Object?>{
          'from': 2,
          'data': i,
        });
      }
      final received = <Object?>[];
      final subscription = windows.messages.listen((m) => received.add(m.data));
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(WindowGroup.maxBacklog));
      expect(received.first, 5);
      expect(received.last, WindowGroup.maxBacklog + 4);
      await subscription.cancel();
    });

    test('dispose after initialize stops delivering native calls', () async {
      mockNative();
      await windows.initialize();
      final seen = <List<WindowId>>[];
      windows.changes.listen(seen.add);

      windows.dispose();
      await pushFromNative('onWindowsChanged', <int>[1, 2]);

      expect(seen, isEmpty);
      // tearDown disposes again; a second dispose must be harmless.
      windows = createWindowGroup();
    });

    test('changes emits the open windows when native reports them', () async {
      mockNative();
      await windows.initialize();
      final seen = <List<WindowId>>[];
      final subscription = windows.changes.listen(seen.add);

      await pushFromNative('onWindowsChanged', <int>[1, 2]);
      await pushFromNative('onWindowsChanged', <int>[1]);

      expect(seen, const [
        [WindowId(1), WindowId(2)],
        [WindowId(1)],
      ]);
      await subscription.cancel();
    });
  });
}
