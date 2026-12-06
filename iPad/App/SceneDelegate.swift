import UIKit
import ShackCore
import X6100Kit

/// One window, made in code. It shows the connect screen, then the main screen once
/// the radio is connected and its firmware is 1KO125 (the CAT extensions
/// answer, 7E 05), and the connect screen again when the connection ends.
/// Another firmware: the connection is closed and the connect screen says
/// why (2026-12-06, as the Mac).
@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate, RadioObserver {
    var window: UIWindow?

    private var model: AppModel { .shared }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark      // always dark, as the radio
        window.backgroundColor = .black
        window.rootViewController = ConnectViewController(nibName: "ConnectViewController", bundle: nil)
        window.makeKeyAndVisible()
        self.window = window
        model.radio.addObserver(self)
    }

    /// In the background the app keeps receiving, but never transmits.
    func sceneDidEnterBackground(_ scene: UIScene) {
        model.prepareForSleep()
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        let showsMain = window?.rootViewController is MainViewController
        switch state {
        case .connected:
            firmwareKnown()
        case .disconnected, .failed:
            AudioSession.deactivate()
            (window?.rootViewController as? MainViewController)?.closeApp()
            if showsMain { show(ConnectViewController(nibName: "ConnectViewController", bundle: nil)) }
        case .connecting:
            break
        }
    }

    func radioDidCheckFirmware(_ radio: Radio) { firmwareKnown() }

    /// Connected, firmware known: 1KO125 on to the main screen; another
    /// firmware disconnected, with an alert.
    private func firmwareKnown() {
        let radio = model.radio
        guard !(window?.rootViewController is MainViewController), radio.state.isConnected,
              let ok = radio.supportsBusy else { return }
        if ok {
            show(MainViewController(nibName: "MainViewController", bundle: nil))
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
