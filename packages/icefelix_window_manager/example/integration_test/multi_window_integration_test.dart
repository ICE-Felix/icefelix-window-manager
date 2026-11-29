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
  final supported = defaultTargetPlatform == TargetPlatform.macOS;
  final inbox = StreamController<WindowMessage>.broadcast();
  final opened = <WindowId>[];

  setUpAll(() async {
    await wm.ensureInitialized();
    runApp(const MaterialApp(home: Scaffold(body: SizedBox.shrink())));
    wm.windows.messages.listen(inbox.add);
  });

  tearDown(() async {
    final open = (await wm.windows.list()).toSet();
    for (final id in opened.where(open.contains)) {
      await wm.windows.close(id);
    }
    opened.clear();
  });

  Future<WindowId> open({String? arguments, WindowBounds? bounds}) async {
    final id = await wm.windows.create(
      entrypoint: _entrypoint,
      arguments: arguments,
      bounds: bounds,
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
          .firstWhere((m) => m.from == id && m.data is Map)
          .timeout(const Duration(seconds: 2));
      await wm.windows.send(id, 'state');
      last = (await reply).data! as Map<Object?, Object?>;
      if (predicate(last)) return last;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('State predicate not satisfied within $timeout. Last state: $last');
  }

  Future<void> waitForMainPosition(Offset position) async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (DateTime.now().isBefore(deadline)) {
      await wm.refreshSnapshot();
      if (wm.snapshot.value.bounds.position == position) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('Main window did not reach $position: ${wm.snapshot.value.bounds}');
  }

  Matcher platformError(String code) =>
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

  testWidgets('the first window is supported and listed', (tester) async {
    if (!supported) return;
    expect(wm.windows.isSupported, isTrue);
    expect(wm.windows.arguments, isNull);
    expect(await wm.windows.list(), contains(wm.windows.current));
  });

  testWidgets('create opens a window with its own id, arguments and bounds',
      (tester) async {
    if (!supported) return;
    final id = await open(
      arguments: 'playlist',
      bounds: const WindowBounds(
        position: Offset(120, 140),
        size: Size(320, 240),
      ),
    );

    expect(id, isNot(wm.windows.current));
    expect(await wm.windows.list(), contains(id));
    final state = await waitForState(id, (s) => s['width'] == 320.0);
    expect(state['id'], id.value);
    expect(state['arguments'], 'playlist');
    expect(state['height'], 240.0);
    expect(state['x'], 120.0);
    expect(state['y'], 140.0);
  });

  testWidgets('each window controls only itself', (tester) async {
    if (!supported) return;
    await wm.setTitle('first window');
    await wm.setSize(const Size(640, 480));
    final id = await open(bounds: const WindowBounds(size: Size(300, 200)));

    await wm.windows.send(id, <String, Object?>{'setTitle': 'second window'});
    final state = await waitForState(id, (s) => s['title'] == 'second window');

    expect(state['width'], 300.0);
    expect(state['height'], 200.0);
    await wm.refreshSnapshot();
    expect(wm.snapshot.value.title, 'first window');
    expect(wm.snapshot.value.bounds.size, const Size(640, 480));
  });

  testWidgets('an attached window follows this window, a detached one stays',
      (tester) async {
    if (!supported) return;
    await wm.setBounds(
      const WindowBounds(position: Offset(100, 100), size: Size(400, 300)),
    );
    await waitForMainPosition(const Offset(100, 100));
    final id = await open(
      bounds: const WindowBounds(
        position: Offset(100, 420),
        size: Size(400, 150),
      ),
    );
    await waitForState(id, (s) => s['x'] == 100.0 && s['y'] == 420.0);

    await wm.windows.attach(id);
    await wm.setPosition(const Offset(180, 130));
    await waitForMainPosition(const Offset(180, 130));
    final followed =
        await waitForState(id, (s) => s['x'] == 180.0 && s['y'] == 450.0);
    expect(followed['width'], 400.0);

    await wm.windows.detach(id);
    await wm.setPosition(const Offset(100, 100));
    await waitForMainPosition(const Offset(100, 100));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await waitForState(id, (s) => s['x'] == 180.0 && s['y'] == 450.0);
  });

  testWidgets('attach rejects this window itself', (tester) async {
    if (!supported) return;
    await expectLater(
      wm.windows.attach(wm.windows.current),
      platformError('invalid_argument'),
    );
  });

  testWidgets('close removes the window and reports the change',
      (tester) async {
    if (!supported) return;
    final id = await open();
    final change = wm.windows.changes
        .firstWhere((ids) => !ids.contains(id))
        .timeout(const Duration(seconds: 5));

    await wm.windows.close(id);

    expect(await change, contains(wm.windows.current));
    expect(await wm.windows.list(), isNot(contains(id)));
    await expectLater(
        wm.windows.send(id, 'state'), platformError('window_not_found'));
    await expectLater(wm.windows.close(id), platformError('window_not_found'));
  });

  testWidgets('several windows can be open at once', (tester) async {
    if (!supported) return;
    final first = await open(arguments: 'one');
    final second = await open(arguments: 'two');

    expect(first, isNot(second));
    expect((await waitForState(first, (s) => true))['arguments'], 'one');
    expect((await waitForState(second, (s) => true))['arguments'], 'two');
    expect(await wm.windows.list(), containsAll(<WindowId>[first, second]));
  });

  testWidgets(
    'create fails cleanly when the entrypoint does not exist',
    (tester) async {
      if (!supported) return;
      final before = await wm.windows.list();

      await expectLater(
        wm.windows.create(entrypoint: 'noSuchEntrypoint'),
        platformError('window_start_failed'),
      );

      expect(await wm.windows.list(), before);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
