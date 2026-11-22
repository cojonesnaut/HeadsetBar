import AppKit
import SwiftUI

@main
struct HeadsetBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // The menu bar item and its panel are managed by StatusPanelController.
    var body: some Scene {
        SwiftUI.Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusPanel: StatusPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusPanel = StatusPanelController(model: model)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}
