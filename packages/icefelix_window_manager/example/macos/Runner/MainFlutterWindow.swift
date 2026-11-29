import Cocoa
import FlutterMacOS
import icefelix_window_manager

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Windows opened with WindowManager.instance.windows.create() run their
    // own Flutter engine; give each of them the app's plugins too.
    IcefelixWindowManagerPlugin.onWindowCreated = { controller in
      RegisterGeneratedPlugins(registry: controller)
    }

    super.awakeFromNib()
  }
}
