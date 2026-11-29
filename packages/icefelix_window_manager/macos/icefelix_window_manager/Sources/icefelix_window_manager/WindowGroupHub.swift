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

  /// True while a window the app created itself is closed. Such a window can
  /// be shown again by the app, so its entry is kept and revived on its next
  /// call instead of being removed.
  var isClosed = false

  /// Whether `create` was asked to show the window once it is ready.
  var showWhenReady = false

  var pendingMessages: [[String: Any?]] = []
  var observers: [NSObjectProtocol] = []

  /// Tells this window's plugin instance that the hub put it on screen.
  var onShown: (() -> Void)?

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

  /// Listed by `list` and `changes`, and counted as an open window.
  var isListed: Bool { isReady && !isClosed }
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

  /// Largest window dimension and coordinate `create` accepts. AppKit raises
  /// an uncatchable exception for frames far outside the screen space.
  private static let maxDimension: Double = 100_000
  private static let maxCoordinate: Double = 10_000_000

  /// Messages kept for a window that is not ready yet; older ones are dropped
  /// beyond this.
  private static let maxPendingMessages = 1000

  private var entries: [Int: WindowEntry] = [:]
  private var nextId = 1

  /// Docking requested through `attach`: child id → parent id. Kept by the
  /// hub because AppKit forgets a child window as soon as it is hidden.
  private var dockParent: [Int: Int] = [:]

  /// Id and launch arguments reserved by an in-flight `create`, consumed by
  /// the plugin registration that the creation triggers.
  private var pendingCreation: (id: Int, arguments: String?)?

  private var lastNotifiedIds: [Int] = []

  private init() {}

  // ============ REGISTRATION ============

  func register(
    registrar: FlutterPluginRegistrar,
    onShown: @escaping () -> Void,
    onClosed: @escaping () -> Void
  ) {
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
    entry.onShown = onShown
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
    if caller.isClosed {
      // The app showed one of its own windows again after closing it.
      caller.isClosed = false
      notifyWindowsChanged()
    }
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getContext":
      result(["id": caller.id, "arguments": caller.arguments])
      markReady(caller)
    case "list":
      result(listedIds())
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
      if dockParent[child.id] == caller.id {
        undock(child)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Resolves the target of a call. Only windows that other windows can see
  /// (see `WindowEntry.isListed`) or that are still starting can be addressed.
  private func entry(_ rawId: Any?, result: FlutterResult) -> WindowEntry? {
    guard let id = rawId as? Int, let found = entries[id], !found.isClosed,
      found.isReady || found.isOwned
    else {
      result(error("window_not_found", "No open window has id \(rawId ?? "null")."))
      return nil
    }
    return found
  }

  private func error(_ code: String, _ message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private func listedIds() -> [Int] {
    entries.values.filter { $0.isListed }.map { $0.id }.sorted()
  }

  // ============ READY + MESSAGES ============

  private func markReady(_ entry: WindowEntry) {
    installObserversIfNeeded(entry)
    guard !entry.isReady else { return }
    entry.isReady = true

    entry.startTimeout?.cancel()
    entry.startTimeout = nil
    if entry.showWhenReady {
      entry.showWhenReady = false
      entry.window?.makeKeyAndOrderFront(nil)
      entry.onShown?()
      if let window = entry.window { windowDidShow(window) }
    }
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
      return
    }
    target.pendingMessages.append(message)
    if target.pendingMessages.count > WindowGroupHub.maxPendingMessages {
      target.pendingMessages.removeFirst()
    }
  }

  private func notifyWindowsChanged() {
    let ids = listedIds()
    guard ids != lastNotifiedIds else { return }
    lastNotifiedIds = ids
    for entry in entries.values where entry.isListed {
      entry.channel.invokeMethod("onWindowsChanged", arguments: ids)
    }
  }

  // ============ CREATE ============

  private func create(args: [String: Any], result: @escaping FlutterResult) {
    guard let entrypoint = args["entrypoint"] as? String, !entrypoint.isEmpty else {
      result(error("invalid_argument", "entrypoint must not be empty."))
      return
    }
    let width = args["width"] as? Double ?? Double(WindowGroupHub.defaultSize.width)
    let height = args["height"] as? Double ?? Double(WindowGroupHub.defaultSize.height)
    let x = args["x"] as? Double
    let y = args["y"] as? Double
    let dimensions = 1...WindowGroupHub.maxDimension
    let coordinates = -WindowGroupHub.maxCoordinate...WindowGroupHub.maxCoordinate
    guard dimensions.contains(width), dimensions.contains(height),
      coordinates.contains(x ?? 0), coordinates.contains(y ?? 0)
    else {
      result(
        error(
          "invalid_argument",
          "Window size must be between 1 and \(Int(WindowGroupHub.maxDimension)) and "
            + "its position within ±\(Int(WindowGroupHub.maxCoordinate))."))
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

    let size = NSSize(width: width, height: height)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = ProcessInfo.processInfo.processName
    window.contentViewController = controller
    if let x = x, let y = y {
      window.setFrameFromFlutterCoords(NSRect(x: x, y: y, width: width, height: height))
    } else {
      window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
      window.center()
    }

    entry.engine = engine
    entry.controller = controller
    entry.ownedWindow = window
    // Shown only once its Dart side is running, so a window whose entrypoint
    // cannot start never appears as an empty frame.
    entry.showWhenReady = args["visible"] as? Bool ?? true
    installObserversIfNeeded(entry)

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
            + "function declared in the same file as main, annotated with "
            + "@pragma('vm:entry-point'), that calls "
            + "WindowManager.instance.ensureInitialized()."))
    }
    entry.startTimeout = timeout
    DispatchQueue.main.asyncAfter(
      deadline: .now() + WindowGroupHub.startTimeoutSeconds, execute: timeout)
  }

  // ============ ATTACH ============

  private func attach(child: WindowEntry, to parent: WindowEntry, result: FlutterResult) {
    guard child.id != parent.id else {
      result(error("invalid_argument", "A window cannot be attached to itself."))
      return
    }
    var ancestor = dockParent[parent.id]
    while let current = ancestor {
      if current == child.id {
        result(
          error(
            "invalid_argument",
            "Window \(child.id) is already an ancestor of window \(parent.id)."))
        return
      }
      ancestor = dockParent[current]
    }
    if dockParent[child.id] != parent.id {
      undock(child)
      dockParent[child.id] = parent.id
    }
    applyDocking(for: child)
    result(nil)
  }

  /// Makes AppKit's child-window relation match `dockParent` for `child`.
  ///
  /// `addChildWindow` puts a hidden child on screen, and AppKit drops the
  /// relation when a child is hidden. So the relation is only established
  /// while both windows are visible, and re-established when they are again
  /// (see `installObserversIfNeeded`).
  private func applyDocking(for child: WindowEntry) {
    guard let parentId = dockParent[child.id], let parent = entries[parentId],
      let childWindow = child.window, let parentWindow = parent.window,
      childWindow.isVisible, parentWindow.isVisible, childWindow.parent !== parentWindow
    else { return }
    childWindow.parent?.removeChildWindow(childWindow)
    parentWindow.addChildWindow(childWindow, ordered: .above)
  }

  private func undock(_ child: WindowEntry) {
    guard let parentId = dockParent.removeValue(forKey: child.id) else { return }
    if let childWindow = child.window, let parentWindow = entries[parentId]?.window,
      childWindow.parent === parentWindow
    {
      parentWindow.removeChildWindow(childWindow)
    }
  }

  /// Ends every docking that involves `entry`, as parent or as child.
  private func undockAll(involving entry: WindowEntry) {
    undock(entry)
    for (childId, parentId) in dockParent where parentId == entry.id {
      if let child = entries[childId] {
        undock(child)
      }
    }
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

  private func installObserversIfNeeded(_ entry: WindowEntry) {
    guard entry.observers.isEmpty, let window = entry.window else { return }
    let center = NotificationCenter.default
    entry.observers.append(
      center.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { [weak self, weak entry] _ in
        guard let self = self, let entry = entry else { return }
        self.windowWillClose(entry)
      })
    // Fires when the window is shown or hidden: the moment to restore a
    // docking that AppKit dropped, on either side of it. It does not fire
    // while the window stays occluded (screen locked, another Space), so
    // `windowDidShow` covers explicit shows as well.
    entry.observers.append(
      center.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
      ) { [weak self, weak entry] _ in
        guard let self = self, let entry = entry else { return }
        self.applyDockingAround(entry)
      })
  }

  /// Restores the docking of [entry] and of the windows docked to it.
  private func applyDockingAround(_ entry: WindowEntry) {
    applyDocking(for: entry)
    for (childId, parentId) in dockParent where parentId == entry.id {
      if let child = entries[childId] {
        applyDocking(for: child)
      }
    }
  }

  /// Called after [window] was put on screen by `WindowManager.show()` or by
  /// `create`, whether or not it is actually visible to the user right now.
  func windowDidShow(_ window: NSWindow) {
    guard let entry = entries.values.first(where: { $0.window === window }) else {
      return
    }
    applyDockingAround(entry)
  }

  private func windowWillClose(_ entry: WindowEntry) {
    if entry.isOwned {
      remove(entry, closeWindow: false)
      return
    }
    // A window the app created itself may be shown again later, so its entry
    // stays; it just stops being listed until its Dart side calls in again.
    undockAll(involving: entry)
    entry.isClosed = true
    closeOwnedWindowsIfNoAppWindowIsOpen()
    notifyWindowsChanged()
  }

  /// The windows this plugin created do not keep the app alive on their own:
  /// once the last window the app created itself is closed, they close too.
  /// This is a forced close, like `WindowManager.destroy()`.
  private func closeOwnedWindowsIfNoAppWindowIsOpen() {
    guard !entries.values.contains(where: { !$0.isOwned && $0.isListed }) else { return }
    for owned in entries.values where owned.isOwned {
      remove(owned, closeWindow: true)
    }
  }

  /// Forgets a window the hub created and releases what it owns for it.
  /// Called when the window is closing, or with `closeWindow: true` to close
  /// it as well.
  private func remove(_ entry: WindowEntry, closeWindow: Bool) {
    guard entries[entry.id] === entry else { return }
    undockAll(involving: entry)
    entries[entry.id] = nil
    entry.startTimeout?.cancel()
    entry.startTimeout = nil
    entry.observers.forEach { NotificationCenter.default.removeObserver($0) }
    entry.observers = []
    if let startResult = entry.startResult {
      entry.startResult = nil
      startResult(error("window_start_failed", "The window was closed before it started."))
    }
    if closeWindow {
      entry.window?.close()
    }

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
      // The view controller goes first: it still talks to its engine while
      // it is being torn down.
      window?.contentViewController = nil
      controller = nil
      engine?.shutDownEngine()
    }
    notifyWindowsChanged()
  }
}
