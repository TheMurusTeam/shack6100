import UIKit
import ShackCore
import X6100Kit

/// One window, made in code, always dark as the radio and the iPad app.
/// It shows the connect screen (the iPad's `ConnectViewController` with
/// the iPhone's XIB), then the main screen once the radio is connected
/// and its firmware is 1KO125, and the connect screen again when the
/// connection ends. Another firmware: disconnected, with an alert.
@MainActor
final class PocketSceneDelegate: UIResponder, UIWindowSceneDelegate, RadioObserver {
    var window: UIWindow?

    private var model: AppModel { .shared }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        window.rootViewController = Self.makeConnectScreen()
        window.makeKeyAndVisible()
        self.window = window
        model.radio.addObserver(self)
    }

    /// In the background the app keeps receiving, but never transmits.
    func sceneDidEnterBackground(_ scene: UIScene) {
        model.prepareForSleep()
    }

    private static func makeConnectScreen() -> ConnectViewController {
        ConnectViewController(nibName: "PocketConnectViewController", bundle: nil)
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        switch state {
        case .connected:
            firmwareKnown()
        case .disconnected, .failed:
            AudioSession.deactivate()
            (window?.rootViewController as? PocketMainViewController)?.closeApp()
            if !(window?.rootViewController is ConnectViewController) { show(Self.makeConnectScreen()) }
        case .connecting:
            break
        }
    }

    func radioDidCheckFirmware(_ radio: Radio) { firmwareKnown() }

    /// Connected, firmware known: 1KO125 on to the main screen; another
    /// firmware disconnected, with an alert.
    private func firmwareKnown() {
        let radio = model.radio
        guard window?.rootViewController is ConnectViewController, radio.state.isConnected,
              let ok = radio.supportsBusy else { return }
        if ok {
            show(PocketMainViewController())
            return
        }
        model.disconnect()
        (window?.rootViewController as? ConnectViewController)?.showIncompatibleFirmware()
    }

    private func show(_ controller: UIViewController) {
        guard let window else { return }
        window.rootViewController = controller
        UIView.transition(with: window, duration: 0.25, options: .transitionCrossDissolve, animations: nil)
    }
}
