// Copyright 2026 icefelix.com. BSD-3-Clause.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:icefelix_window_manager/icefelix_window_manager.dart';

/// Body of the secondary window opened by the testbed. Each secondary window
/// runs in its own Flutter engine and starts at an entrypoint declared next
/// to `main`, which calls this.
///
/// It answers two messages, which the testbed and the integration tests use:
/// - `'state'`: replies with this window's id, arguments, title and bounds;
/// - `{'setTitle': String}`: changes this window's title.
Future<void> runSecondaryWindow() async {
  WidgetsFlutterBinding.ensureInitialized();
  final wm = WindowManager.instance;
  await wm.ensureInitialized();

  wm.windows.messages.listen((message) async {
    final data = message.data;
    if (data == 'state') {
      final snapshot = wm.snapshot.value;
      await wm.windows.send(message.from, <String, Object?>{
        'id': wm.windows.current.value,
        'arguments': wm.windows.arguments,
        'title': snapshot.title,
        'x': snapshot.bounds.position?.dx,
        'y': snapshot.bounds.position?.dy,
        'width': snapshot.bounds.size.width,
        'height': snapshot.bounds.size.height,
      });
    } else if (data is Map && data['setTitle'] is String) {
      await wm.setTitle(data['setTitle'] as String);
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
