import AppKit
import ShackCore
import WDSPDenoiser
import X6100Kit

/// Shows the connect window at launch; once the radio is connected it is
/// replaced by the main window, and an explicit disconnect brings it back.
/// (A short network drop does not: the transport reconnects by itself and
/// the main window stays.)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, RadioObserver {
    private var connectController: ConnectWindowController?
    private var mainController: MainWindowController?
    /// The "radio busy" alert is up (see updateBusyPause).
    private var busyAlertShown = false
    /// The firmware alert was shown for this connection (again after an
    /// explicit disconnect, not after a short network drop).
    private var firmwareAlertShown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        AppModel.shared.radio.addObserver(self)
        AppModel.shared.makeNoiseReducer = { NeuralNoiseReducer(reductionDB: $0) }   // AINR: WDSP
        _ = ChannelLibrary.shared          // channels and the EiBi schedule, read now
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppModel.shared.prepareForSleep() }
        }
        NotificationCenter.default.addObserver(forName: AppModel.filterFailed, object: nil, queue: .main) { [weak self] n in
            let low = n.userInfo?["low"] as? Int ?? 0, high = n.userInfo?["high"] as? Int ?? 0
            MainActor.assumeIsolated { self?.filterFailed(low: low, high: high) }
        }
        showConnectWindow()
        NSApp.activate()
    }

    /// The radio did not take the open app's filter (RadioSettingsSession
    /// tried several times): said once, without stopping anything.
    private func filterFailed(low: Int, high: Int) {
        guard let window = mainController?.window, window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Filter not set"
        alert.informativeText = "The radio did not take this app's filter (\(low)–\(high) Hz). "
            + "Reception works, but with the radio's filter: check it on the radio."
        alert.beginSheetModal(for: window)
    }

    private func showConnectWindow() {
        let controller = connectController ?? ConnectWindowController()
        if connectController == nil {
            controller.onConnected = { [weak self] in self?.showMainWindow() }
            connectController = controller
        }
        controller.prepareForReconnect()
        controller.showWindow(nil)
        firmwareAlertShown = false
        // Hidden rather than closed, so it can be shown again later.
        mainController?.returnToPhone()
        mainController?.window?.orderOut(nil)
    }

    private func showMainWindow() {
        let controller = mainController ?? MainWindowController()
        mainController = controller
        controller.showWindow(nil)
        connectController?.window?.orderOut(nil)
        updateBusyPause()
        showFirmwareAlertIfNeeded()
    }

    // MARK: Firmware

    func radioDidCheckFirmware(_ radio: Radio) {
        showFirmwareAlertIfNeeded()
    }

    /// Without the 1KO125 extensions: a sheet over the main window, once per
    /// connection.
    private func showFirmwareAlertIfNeeded() {
        let radio = AppModel.shared.radio
        guard !firmwareAlertShown, radio.state.isConnected, radio.supportsBusy == false,
              let w = mainController?.window, w.isVisible, w.attachedSheet == nil else { return }
        firmwareAlertShown = true
        FirmwareCheck.showAlert(over: w)
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        if case .disconnected = state, mainController?.window?.isVisible == true {
            showConnectWindow()
        }
        updateBusyPause()
    }

    // MARK: Radio busy

    func radioDidUpdateBusy(_ radio: Radio) {
        updateBusyPause()
    }

    /// Something is open on the radio (an app, Settings…, 7E 05): it may
    /// hold mode, filter and frequency, so the app pauses. Volume to 0, its
    /// transmission stopped (X6100Kit does it), back to PHONE without
    /// giving the digital app's settings back (the radio's app owns them
    /// now), and an app-modal alert that blocks the whole app until the
    /// radio is free again, with Disconnect as the way out.
    private func updateBusyPause() {
        let model = AppModel.shared
        let radio = model.radio
        let pause = radio.isBusy && radio.state.isConnected && mainController?.window?.isVisible == true
        if pause, !busyAlertShown {
            busyAlertShown = true
            radio.volume = 0
            model.session.abandon()
            mainController?.returnToPhone()
            // From the run loop, not from inside this callback: the alert's
            // modal loop must not nest in a main-queue job, or the radio's
            // later messages (the end of busy) would wait behind it.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated { self?.runBusyAlert() }
            }
        } else if !pause, busyAlertShown, NSApp.modalWindow != nil {
            NSApp.stopModal(withCode: .cancel)
            // stopModal acts on the next event: send one.
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil,
                                              subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
    }

    private func runBusyAlert() {
        let model = AppModel.shared
        let radio = model.radio
        guard radio.isBusy, radio.state.isConnected else {
            busyAlertShown = false
            radio.volume = model.volume
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The radio is busy"
        alert.informativeText = "An app or a menu is open on the radio. Close all apps on the radio to continue."
        alert.addButton(withTitle: "Disconnect")
        let response = alert.runModal()
        busyAlertShown = false
        radio.volume = model.volume
        if response == .alertFirstButtonReturn {
            model.disconnect()
        }
    }

    /// The station identity read from the radio (7E 03), logged so it can
    /// be checked in the console.
    func radioDidUpdateStation(_ radio: Radio) {
        if let station = radio.station {
            print("Station: \(station.logDescription)")
        } else if radio.supportsStation == false {
            print("Station: not supported by this firmware (no 7E 03)")
        }
    }

    /// Radio menu › Look Up Callsign… (⌘L): QRZ.COM.
    @IBAction func lookUpCallsign(_ sender: Any?) {
        QRZ.askAndShow()
    }

    /// App menu › About Shack 6100.
    @IBAction func showAbout(_ sender: Any?) {
        AboutWindowController.show()
    }

    /// Radio menu › Connect / Disconnect (⌘K) when no main window handles it.
    @IBAction func toggleConnection(_ sender: Any?) {
        if AppModel.shared.radio.isActive {
            AppModel.shared.disconnect()
        } else {
            showConnectWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Give the transport a moment to tell the radio we are leaving, so the
    /// firmware stops the scope stream instead of waiting for its timeout.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        guard model.radio.isActive else { return .terminateNow }
        let delay = 0.3 + model.disconnectDelay
        model.disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

enum MainMenu {
    @MainActor
    static func make() -> NSMenu {
        let appName = AppInfo.name
        let main = NSMenu()

        // Application menu
        let appMenu = NSMenu()
        _ = appMenu.addItem(withTitle: "About \(appName)",
                            action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        _ = appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others",
                                         action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        _ = appMenu.addItem(withTitle: "Show All",
                            action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        _ = appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, title: appName, to: main)

        // Edit menu: needed for copy/paste in the text fields.
        let editMenu = NSMenu(title: "Edit")
        _ = editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        _ = editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        _ = editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        _ = editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        _ = editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(editMenu, title: "Edit", to: main)

        // Radio menu
        let radioMenu = NSMenu(title: "Radio")
        _ = radioMenu.addItem(withTitle: "Connect / Disconnect",
                              action: #selector(AppDelegate.toggleConnection(_:)), keyEquivalent: "k")
        radioMenu.addItem(.separator())
        _ = radioMenu.addItem(withTitle: "Look Up Callsign…",
                              action: #selector(AppDelegate.lookUpCallsign(_:)), keyEquivalent: "l")
        add(radioMenu, title: "Radio", to: main)

        // Window menu
        let windowMenu = NSMenu(title: "Window")
        _ = windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        _ = windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        add(windowMenu, title: "Window", to: main)
        NSApp.windowsMenu = windowMenu

        return main
    }

    @MainActor
    private static func add(_ menu: NSMenu, title: String, to main: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
    }
}
