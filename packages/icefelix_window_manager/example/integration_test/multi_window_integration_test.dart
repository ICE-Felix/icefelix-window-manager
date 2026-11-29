// Copyright 2026 icefelix.com. BSD-3-Clause.
//
// Integration tests for WindowManager.windows — run against real native
// windows on macOS:
//
//     flutter drive --driver=test_driver/integration_test.dart \
//       --target=integration_test/multi_window_integration_test.dart -d macos
//
// `flutter test` cannot run this file: it wraps the test in a generated main
// library, and macOS resolves window entrypoints only in the main library.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:icefelix_window_manager/icefelix_window_manager.dart';
import 'package:icefelix_window_manager_example/secondary_window.dart';
import 'package:integration_test/integration_test.dart';

// macOS resolves a window's entrypoint only in the library that holds
// `main`, so the test binary needs its own top-level entrypoint here.
@pragma('vm:entry-point')
Future<void> testSecondaryWindowMain() => runSecondaryWindow();

const String _entrypoint = 'testSecondaryWindowMain';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final wm = WindowManager.instance;
  // Multiple windows exist only on macOS; elsewhere the tests are reported
  // as skipped rather than as passing.
  final unsupported = defaultTargetPlatform != TargetPlatform.macOS;
  final inbox = StreamController<WindowMessage>.broadcast();
  final changes = <List<WindowId>>[];
  final opened = <WindowId>[];

  setUpAll(() async {
    await wm.ensureInitialized();
    runApp(const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
    wm.windows.messages.listen(inbox.add);
    wm.windows.changes.listen(changes.add);
  });

  Future<void> waitUntil(
    FutureOr<bool> Function() condition,
    String description, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('Timed out waiting for: $description');
  }

  Future<void> waitUntilClosed(WindowId id) => waitUntil(
        () async => !(await wm.windows.list()).contains(id),
        'window ${id.value} to close',
      );

  tearDown(() async {
    final open = (await wm.windows.list()).toSet();
    for (final id in opened.where(open.contains)) {
      // A test may have left the window refusing close requests.
      await wm.windows.send(id, <String, Object?>{'preventClose': false});
      await wm.windows.close(id);
      await waitUntilClosed(id);
    }
    opened.clear();
  });

  Future<WindowId> open({
    String? arguments,
    WindowBounds? bounds,
    bool visible = true,
  }) async {
    final id = await wm.windows.create(
      entrypoint: _entrypoint,
      arguments: arguments,
      bounds: bounds,
      visible: visible,
    );
    opened.add(id);
    return id;
  }

  /// Asks window [id] for its state until [predicate] holds.
  Future<Map<Object?, Object?>> waitForState(
    WindowId id,
    bool Function(Map<Object?, Object?>) predicate, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    Map<Object?, Object?>? last;
    while (DateTime.now().isBefore(deadline)) {
      final reply = inbox.stream
          .firstWhere(
            (m) =>
                m.from == id && m.data is Map && (m.data! as Map)['id'] != null,
          )
          .timeout(const Duration(seconds: 2));
      await wm.windows.send(id, 'state');
      last = (await reply).data! as Map<Object?, Object?>;
      if (predicate(last)) return last;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('State predicate not satisfied within $timeout. Last state: $last');
  }

  /// Checks that window [id] keeps satisfying [predicate] for [duration].
  Future<void> expectStateStays(
    WindowId id,
    bool Function(Map<Object?, Object?>) predicate, {
    Duration duration = const Duration(milliseconds: 600),
  }) async {
    final deadline = DateTime.now().add(duration);
    while (DateTime.now().isBefore(deadline)) {
      final state = await waitForState(id, (_) => true);
      expect(predicate(state), isTrue, reason: 'state changed to $state');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> moveMainTo(Offset position) async {
    await wm.setPosition(position);
    await waitUntil(() async {
      await wm.refreshSnapshot();
      return wm.snapshot.value.bounds.position == position;
    }, 'main window to reach $position');
  }

  bool at(Map<Object?, Object?> state, double x, double y) =>
      state['x'] == x && state['y'] == y;

  Matcher platformError(String code) =>
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

  testWidgets(
    'the first window is supported and listed',
    (tester) async {
      expect(wm.windows.isSupported, isTrue);
      expect(wm.windows.arguments, isNull);
      expect(await wm.windows.list(), contains(wm.windows.current));
    },
    skip: unsupported,
  );

  testWidgets(
    'create opens a window with its own id, arguments and bounds',
    (tester) async {
      final id = await open(
        arguments: 'playlist',
        bounds: const WindowBounds(
          position: Offset(120, 140),
          size: Size(320, 240),
        ),
      );

      expect(id, isNot(wm.windows.current));
      expect(await wm.windows.list(), contains(id));
      final state = await waitForState(
        id,
        (s) => s['width'] == 320.0 && s['state'] == 'normal',
      );
      expect(state['id'], id.value);
      expect(state['arguments'], 'playlist');
      expect(state['height'], 240.0);
      expect(state['x'], 120.0);
      expect(state['y'], 140.0);
      expect(state['state'], 'normal');
    },
    skip: unsupported,
  );

  testWidgets(
    'each window controls only itself',
    (tester) async {
      await wm.setTitle('first window');
      await wm.setSize(const Size(640, 480));
      final id = await open(bounds: const WindowBounds(size: Size(300, 200)));

      await wm.windows.send(id, <String, Object?>{'setTitle': 'second window'});
      final state =
          await waitForState(id, (s) => s['title'] == 'second window');

      expect(state['width'], 300.0);
      expect(state['height'], 200.0);
      await wm.refreshSnapshot();
      expect(wm.snapshot.value.title, 'first window');
      expect(wm.snapshot.value.bounds.size, const Size(640, 480));
    },
    skip: unsupported,
  );

  testWidgets(
    'an attached window follows this window, a detached one stays',
    (tester) async {
      await wm.setSize(const Size(400, 300));
      await moveMainTo(const Offset(100, 100));
      final id = await open(
        bounds: const WindowBounds(
          position: Offset(100, 420),
          size: Size(400, 150),
        ),
      );
      await waitForState(id, (s) => at(s, 100, 420));

      await wm.windows.attach(id);
      await moveMainTo(const Offset(180, 130));
      final followed = await waitForState(id, (s) => at(s, 180, 450));
      expect(followed['width'], 400.0);

      await wm.windows.detach(id);
      await moveMainTo(const Offset(100, 100));
      await expectStateStays(id, (s) => at(s, 180, 450));
    },
    skip: unsupported,
  );

  testWidgets(
    'attaching a hidden window keeps it hidden; it follows once shown',
    (tester) async {
      await wm.setSize(const Size(400, 300));
      await moveMainTo(const Offset(100, 100));
      final id = await open(
        visible: false,
        bounds: const WindowBounds(
          position: Offset(100, 420),
          size: Size(400, 150),
        ),
      );

      await wm.windows.attach(id);
      await expectStateStays(id, (s) => s['state'] == 'hidden');

      await wm.windows.send(id, <String, Object?>{'visible': true});
      await waitForState(id, (s) => s['state'] == 'normal' && at(s, 100, 420));
      await moveMainTo(const Offset(160, 120));
      await waitForState(id, (s) => at(s, 160, 440));
    },
    skip: unsupported,
  );

  testWidgets(
    'a docked window stays docked after it is hidden and shown again',
    (tester) async {
      await wm.setSize(const Size(400, 300));
      await moveMainTo(const Offset(100, 100));
      final id = await open(
        bounds: const WindowBounds(
          position: Offset(100, 420),
          size: Size(400, 150),
        ),
      );
      await waitForState(id, (s) => at(s, 100, 420));
      await wm.windows.attach(id);

      await wm.windows.send(id, <String, Object?>{'visible': false});
      await waitForState(id, (s) => s['state'] == 'hidden');
      await wm.windows.send(id, <String, Object?>{'visible': true});
      await waitForState(id, (s) => s['state'] == 'normal');

      await moveMainTo(const Offset(150, 140));
      await waitForState(id, (s) => at(s, 150, 460));
    },
    skip: unsupported,
  );

  testWidgets(
    'attach rejects this window itself and docking cycles',
    (tester) async {
      await expectLater(
        wm.windows.attach(wm.windows.current),
        platformError('invalid_argument'),
      );

      final id = await open();
      await wm.windows.attach(id);
      final reply = inbox.stream
          .firstWhere(
            (m) => m.from == id && (m.data! as Map)['attachResult'] != null,
          )
          .timeout(const Duration(seconds: 5));
      await wm.windows.send(id, <String, Object?>{
        'attach': wm.windows.current.value,
      });

      expect(((await reply).data! as Map)['attachResult'], 'invalid_argument');
    },
    skip: unsupported,
  );

  testWidgets(
    'close removes the window and reports the change',
    (tester) async {
      changes.clear();
      final id = await open();
      await waitUntil(
        () => changes.any((ids) => ids.contains(id)),
        'a change event listing the new window',
      );

      await wm.windows.close(id);
      await waitUntilClosed(id);

      await waitUntil(
        () => changes.isNotEmpty && !changes.last.contains(id),
        'a change event without the closed window',
      );
      expect(changes.last, contains(wm.windows.current));
      await expectLater(
        wm.windows.send(id, 'state'),
        platformError('window_not_found'),
      );
      await expectLater(
        wm.windows.close(id),
        platformError('window_not_found'),
      );
    },
    skip: unsupported,
  );

  testWidgets(
    'close is a request the target window can refuse',
    (tester) async {
      final id = await open();
      await wm.windows.send(id, <String, Object?>{'preventClose': true});
      await waitForState(id, (_) => true);

      await wm.windows.close(id);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(await wm.windows.list(), contains(id));

      await wm.windows.send(id, <String, Object?>{'preventClose': false});
      await waitForState(id, (_) => true);
      await wm.windows.close(id);
      await waitUntilClosed(id);
    },
    skip: unsupported,
  );

  testWidgets(
    'several windows can be open at once',
    (tester) async {
      final first = await open(arguments: 'one');
      final second = await open(arguments: 'two');

      expect(first, isNot(second));
      expect((await waitForState(first, (s) => true))['arguments'], 'one');
      expect((await waitForState(second, (s) => true))['arguments'], 'two');
      expect(await wm.windows.list(), containsAll(<WindowId>[first, second]));
    },
    skip: unsupported,
  );

  testWidgets(
    'create fails cleanly when the entrypoint does not exist',
    (tester) async {
      final before = await wm.windows.list();

      await expectLater(
        wm.windows.create(entrypoint: 'noSuchEntrypoint'),
        platformError('window_start_failed'),
      );

      expect(await wm.windows.list(), before);
    },
    skip: unsupported,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
