import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let camera = SonyCamera()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let preview = NSImageView()
    let status = NSTextField(labelWithString: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.black.cgColor
        preview.setAccessibilityLabel("Camera live view")
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let shoot = NSButton(title: "Take Photo", target: self, action: #selector(takePhoto))
        shoot.keyEquivalent = " "
        let bar = NSStackView(views: [status, shoot])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let root = NSStackView(views: [preview, bar])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        preview.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        window.title = "A7iii"
        window.contentView = root
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        camera.onStatus = { [status] in status.stringValue = $0; print($0) }
        camera.onFrame = { [preview] in preview.image = $0 }
        camera.onNotFound = { [status] in
            status.stringValue = "No camera found. Quit, connect the camera by USB (PC Remote) or join its Wi-Fi, then open the app again."
        }
        camera.start()
    }

    @objc func takePhoto() { camera.shoot() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { camera.stop() }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
