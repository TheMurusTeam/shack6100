import AppKit

// The app is built in code (no storyboard or nib), so the entry point
// creates NSApplication and its delegate by hand.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
