import UIKit
import RNNoiseDenoiser
import WDSPDenoiser
import ShackCore

/// The iOS app, one for iPad and iPhone: UIKit with XIBs, no storyboard.
/// The window is made in code: on the iPad by `SceneDelegate` (this
/// folder), on the iPhone by `PocketSceneDelegate` (iPhone/, the iPhone's
/// own screens, which reuse the iPad's controllers with their own XIBs).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        AudioSession.configure()
        // AINR: WDSP's NNR, as on the Mac (an experiment: WDSP is GPL, see
        // COSE DA FARE before any App Store build). RNNoise stays ready to
        // compare: RNNoiseReducer(reductionDB:) in place of NeuralNoiseReducer.
        RNNoiseReducer.modelURL = Bundle.main.url(forResource: "rnnoise_weights", withExtension: "bin")
        AppModel.shared.makeNoiseReducer = { NeuralNoiseReducer(reductionDB: $0) }
        if Self.isPhone { PocketWatchLink.shared.activate() }   // the Apple Watch app
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Main", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = Self.isPhone ? PocketSceneDelegate.self : SceneDelegate.self
        return configuration
    }

    /// The iPhone's screens, else the iPad's.
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
}
