// Copyright 2026 icefelix.com. BSD-3-Clause.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:icefelix_window_manager/icefelix_window_manager.dart';

/// Body of the secondary window opened by the testbed. Each secondary window
/// runs in its own Flutter engine and starts at an entrypoint declared next
/// to `main`, which calls this.
///
/// It answers a few messages, which the testbed and the integration tests
/// use:
/// - `'state'`: replies with this window's id, arguments, title, state and
///   bounds;
/// - `{'setTitle': String}`: changes this window's title;
/// - `{'visible': bool}`: shows or hides this window;
/// - `{'preventClose': bool}`: makes this window refuse close requests;
/// - `{'attach': int}`: docks that window to this one and replies with
///   `{'attachResult': 'ok'}` or the error code.
Future<void> runSecondaryWindow() async {
  WidgetsFlutterBinding.ensureInitialized();
  final wm = WindowManager.instance;
  await wm.ensureInitialized();

  // A window that refuses to close simply ignores the request.
  wm.events.listen((event) {
    if (event is WindowCloseRequestEvent) event.preventDefault();
  });

  wm.windows.messages.listen((message) async {
    final data = message.data;
    if (data == 'state') {
      final snapshot = wm.snapshot.value;
      await wm.windows.send(message.from, <String, Object?>{
        'id': wm.windows.current.value,
        'arguments': wm.windows.arguments,
        'title': snapshot.title,
        'state': snapshot.state.name,
        'x': snapshot.bounds.position?.dx,
        'y': snapshot.bounds.position?.dy,
        'width': snapshot.bounds.size.width,
        'height': snapshot.bounds.size.height,
      });
    } else if (data is Map && data['setTitle'] is String) {
      await wm.setTitle(data['setTitle'] as String);
    } else if (data is Map && data['visible'] is bool) {
      await (data['visible'] as bool ? wm.show() : wm.hide());
    } else if (data is Map && data['preventClose'] is bool) {
      await wm.setPreventClose(data['preventClose'] as bool);
    } else if (data is Map && data['attach'] is int) {
      String result;
      try {
        await wm.windows.attach(WindowId(data['attach'] as int));
        result = 'ok';
      } on PlatformException catch (error) {
        result = error.code;
      }
      await wm.windows.send(message.from, <String, Object?>{
        'attachResult': result,
      });
    }
  });

  runApp(const _SecondaryApp());
}

class _SecondaryApp extends StatelessWidget {
  const _SecondaryApp();

  @override
  Widget build(BuildContext context) {
    final windows = WindowManager.instance.windows;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Window ${windows.current.value}',
                style: const TextStyle(fontSize: 22),
              ),
              Text('arguments: ${windows.arguments ?? "none"}'),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: () => WindowManager.instance.close(),
                child: const Text('Close this window'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
