import UIKit
import RNNoiseDenoiser
import WDSPDenoiser
import ShackCore

/// The iPad app: UIKit with XIBs, no storyboard. The window is made in
/// code by `SceneDelegate`.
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
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Main", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}
