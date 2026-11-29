// Copyright 2026 icefelix.com. BSD-3-Clause.

import Cocoa
import FlutterMacOS

/// One window known to the hub: either a window the host app created itself
/// (typically the main window) or one created through `WindowGroup.create`.
private final class WindowEntry {
  let id: Int
  let channel: FlutterMethodChannel
  let arguments: String?
  weak var registrar: FlutterPluginRegistrar?

  /// Set only for windows the hub created. The hub owns their engine, view
  /// controller and NSWindow for as long as the window is open.
  var engine: FlutterEngine?
  var controller: FlutterViewController?
  var ownedWindow: NSWindow?

  /// True once the window's Dart side called `getContext`, which means its
  /// method-call handler is installed and messages can be delivered.
  var isReady = false
  var pendingMessages: [[String: Any?]] = []
  var closeObserver: NSObjectProtocol?

  /// Tells this window's plugin instance to stop talking to its engine.
  var onClosed: (() -> Void)?

  /// Pending `create` call waiting for this window's Dart side to start.
  var startResult: FlutterResult?
  var startTimeout: DispatchWorkItem?

  init(id: Int, channel: FlutterMethodChannel, arguments: String?) {
    self.id = id
    self.channel = channel
    self.arguments = arguments
  }

  var isOwned: Bool { engine != nil }
  var window: NSWindow? { ownedWindow ?? registrar?.view?.window }
}

/// Process-wide registry behind `WindowManager.instance.windows`.
///
/// Every window runs its own Flutter engine, so each one registers its own
/// plugin instance. The hub gives each instance an id, creates additional
/// windows, relays messages between them and keeps docked windows together.
/// Main thread only.
final class WindowGroupHub {
  static let shared = WindowGroupHub()

  static let channelName = "icefelix_window_manager/windows"

  /// How long `create` waits for the new window's Dart side to call
  /// `WindowManager.instance.ensureInitialized()` before giving up.
  private static let startTimeoutSeconds: TimeInterval = 10

  private static let defaultSize = NSSize(width: 800, height: 600)

  private var entries: [Int: WindowEntry] = [:]
  private var nextId = 1

  /// Id and launch arguments reserved by an in-flight `create`, consumed by
  /// the plugin registration that the creation triggers.
  private var pendingCreation: (id: Int, arguments: String?)?

  private init() {}

  // ============ REGISTRATION ============

  func register(registrar: FlutterPluginRegistrar, onClosed: @escaping () -> Void) {
    let id: Int
    let arguments: String?
    if let pending = pendingCreation {
      id = pending.id
      arguments = pending.arguments
      pendingCreation = nil
    } else {
      id = nextId
      nextId += 1
      arguments = nil
    }
    let channel = FlutterMethodChannel(
      name: WindowGroupHub.channelName, binaryMessenger: registrar.messenger)
    let entry = WindowEntry(id: id, channel: channel, arguments: arguments)
    entry.registrar = registrar
    entry.onClosed = onClosed
    entries[id] = entry
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, from: id, result: result)
    }
  }

  // ============ METHOD CALLS ============

  private func handle(_ call: FlutterMethodCall, from id: Int, result: @escaping FlutterResult) {
    guard let caller = entries[id] else {
      result(error("window_not_found", "The calling window is closed."))
      return
    }
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getContext":
      result(["id": caller.id, "arguments": caller.arguments])
      markReady(caller)
    case "list":
      result(sortedIds())
    case "create":
      create(args: args, result: result)
    case "close":
      guard let target = entry(args["id"], result: result) else { return }
      closeWindow(of: target)
      result(nil)
    case "send":
      guard let target = entry(args["to"], result: result) else { return }
      deliver(["from": caller.id, "data": args["data"]], to: target)
      result(nil)
    case "attach":
      guard let child = entry(args["child"], result: result) else { return }
      attach(child: child, to: caller, result: result)
    case "detach":
      guard let child = entry(args["child"], result: result) else { return }
      if let childWindow = child.window, let parent = caller.window,
        childWindow.parent === parent
      {
        parent.removeChildWindow(childWindow)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func entry(_ rawId: Any?, result: FlutterResult) -> WindowEntry? {
    guard let id = rawId as? Int, let found = entries[id] else {
      result(error("window_not_found", "No open window has id \(rawId ?? "null")."))
      return nil
    }
    return found
  }

  private func error(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private func sortedIds() -> [Int] {
    entries.keys.sorted()
  }

  // ============ READY + MESSAGES ============

  private func markReady(_ entry: WindowEntry) {
    installCloseObserverIfNeeded(entry)
    guard !entry.isReady else { return }
    entry.isReady = true

    entry.startTimeout?.cancel()
    entry.startTimeout = nil
    if let startResult = entry.startResult {
      entry.startResult = nil
      startResult(entry.id)
    }

    let pending = entry.pendingMessages
    entry.pendingMessages = []
    for message in pending {
      entry.channel.invokeMethod("onMessage", arguments: message)
    }
    notifyWindowsChanged()
  }

  private func deliver(_ message: [String: Any?], to target: WindowEntry) {
    if target.isReady {
      target.channel.invokeMethod("onMessage", arguments: message)
    } else {
      target.pendingMessages.append(message)
    }
  }

  private func notifyWindowsChanged() {
    let ids = sortedIds()
    for entry in entries.values where entry.isReady {
      entry.channel.invokeMethod("onWindowsChanged", arguments: ids)
    }
  }

  // ============ CREATE ============

  private func create(args: [String: Any], result: @escaping FlutterResult) {
    guard let entrypoint = args["entrypoint"] as? String, !entrypoint.isEmpty else {
      result(error("invalid_argument", "entrypoint must not be empty."))
      return
    }
    let id = nextId
    nextId += 1

    let engine = FlutterEngine(
      name: "icefelix_window_manager.\(id)", project: nil, allowHeadlessExecution: true)
    // The engine must be running before a view controller attaches to it:
    // a controller that finds its engine stopped starts it on the default
    // `main` entrypoint instead of the requested one.
    guard engine.run(withEntrypoint: entrypoint) else {
      result(error("window_start_failed", "Could not start a Flutter engine for '\(entrypoint)'."))
      return
    }
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)

    pendingCreation = (id, args["arguments"] as? String)
    IcefelixWindowManagerPlugin.onWindowCreated?(controller)
    if pendingCreation != nil {
      // The host app did not register plugins for the new engine (or its
      // registrant does not include this plugin), so register just this one.
      IcefelixWindowManagerPlugin.register(
        with: controller.registrar(forPlugin: "IcefelixWindowManagerPlugin"))
    }
    pendingCreation = nil
    guard let entry = entries[id] else {
      engine.shutDownEngine()
      result(error("window_start_failed", "Plugin registration failed for the new window."))
      return
    }

    let size = NSSize(
      width: args["width"] as? Double ?? WindowGroupHub.defaultSize.width,
      height: args["height"] as? Double ?? WindowGroupHub.defaultSize.height)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = ProcessInfo.processInfo.processName
    window.contentViewController = controller
    if let x = args["x"] as? Double, let y = args["y"] as? Double {
      window.setFrameFromFlutterCoords(NSRect(x: x, y: y, width: size.width, height: size.height))
    } else {
      window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
      window.center()
    }

    entry.engine = engine
    entry.controller = controller
    entry.ownedWindow = window
    installCloseObserverIfNeeded(entry)

    entry.startResult = result
    let timeout = DispatchWorkItem { [weak self, weak entry] in
      guard let self = self, let entry = entry, let startResult = entry.startResult else { return }
      entry.startResult = nil
      self.remove(entry, closeWindow: true)
      startResult(
        self.error(
          "window_start_failed",
          "The window for '\(entrypoint)' did not start within "
            + "\(Int(WindowGroupHub.startTimeoutSeconds)) s. The entrypoint must be a top-level "
            + "function declared in the same file as main, annotated with @pragma('vm:entry-point'), that calls "
            + "WindowManager.instance.ensureInitialized()."))
    }
    entry.startTimeout = timeout
    DispatchQueue.main.asyncAfter(
      deadline: .now() + WindowGroupHub.startTimeoutSeconds, execute: timeout)

    if args["visible"] as? Bool ?? true {
      window.makeKeyAndOrderFront(nil)
    }
  }

  // ============ ATTACH ============

  private func attach(child: WindowEntry, to parent: WindowEntry, result: FlutterResult) {
    guard child.id != parent.id else {
      result(error("invalid_argument", "A window cannot be attached to itself."))
      return
    }
    guard let parentWindow = parent.window, let childWindow = child.window else {
      result(error("no_window", "The window is not on screen yet."))
      return
    }
    var ancestor = parentWindow.parent
    while let current = ancestor {
      if current === childWindow {
        result(
          error(
            "invalid_argument",
            "Window \(child.id) is already an ancestor of window \(parent.id)."))
        return
      }
      ancestor = current.parent
    }
    if let previous = childWindow.parent, previous !== parentWindow {
      previous.removeChildWindow(childWindow)
    }
    if childWindow.parent == nil {
      parentWindow.addChildWindow(childWindow, ordered: .above)
    }
    result(nil)
  }

  // ============ CLOSE ============

  private func closeWindow(of entry: WindowEntry) {
    guard let window = entry.window else { return }
    // Same contract as WindowManager.close(): the window's delegate (which
    // honors preventClose) decides.
    if window.delegate?.windowShouldClose?(window) ?? true {
      window.close()
    }
  }

  private func installCloseObserverIfNeeded(_ entry: WindowEntry) {
    guard entry.closeObserver == nil, let window = entry.window else { return }
    entry.closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self, weak entry] _ in
      guard let self = self, let entry = entry else { return }
      self.remove(entry, closeWindow: false)
    }
  }

  /// Forgets `entry` and releases what the hub owns for it. Called when its
  /// window is closing, or with `closeWindow: true` to close it as well.
  private func remove(_ entry: WindowEntry, closeWindow: Bool) {
    guard entries[entry.id] === entry else { return }
    entries[entry.id] = nil
    entry.startTimeout?.cancel()
    entry.startTimeout = nil
    if let observer = entry.closeObserver {
      NotificationCenter.default.removeObserver(observer)
      entry.closeObserver = nil
    }
    if let startResult = entry.startResult {
      entry.startResult = nil
      startResult(error("window_start_failed", "The window was closed before it started."))
    }

    if let window = entry.window {
      // Docked windows outlive the window they were docked to.
      for child in window.childWindows ?? [] {
        window.removeChildWindow(child)
      }
      window.parent?.removeChildWindow(window)
      if closeWindow {
        window.close()
      }
    }

    if entry.isOwned {
      let engine = entry.engine
      var controller = entry.controller
      let window = entry.ownedWindow
      entry.engine = nil
      entry.controller = nil
      entry.ownedWindow = nil
      entry.channel.setMethodCallHandler(nil)
      entry.onClosed?()
      // Release after the current close notification has been delivered.
      DispatchQueue.main.async {
        // The view controller goes first: it still talks to its engine
        // while it is being torn down.
        window?.contentViewController = nil
        controller = nil
        engine?.shutDownEngine()
      }
    } else if !entries.values.contains(where: { !$0.isOwned }) {
      // The last window created by the app itself is gone: the windows this
      // plugin created do not keep the app alive on their own.
      for owned in entries.values where owned.isOwned {
        remove(owned, closeWindow: true)
      }
    }
    notifyWindowsChanged()
  }
}
