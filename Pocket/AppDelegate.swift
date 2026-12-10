import UIKit
import RNNoiseDenoiser
import WDSPDenoiser
import ShackCore

/// The iPhone app ("Pocket"): voice and FT8 only, UIKit with XIBs, no
/// storyboard, as the iPad. The window is made in code by
/// `PocketSceneDelegate`. Its own classes are prefixed "Pocket" so they
/// never clash with the iPad's should the two targets be merged one day;
/// iPad files it shares keep their names.
@main
final class PocketAppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        AudioSession.configure()
        // AINR as on the iPad: WDSP's NNR; RNNoise stays ready to compare.
        RNNoiseReducer.modelURL = Bundle.main.url(forResource: "rnnoise_weights", withExtension: "bin")
        AppModel.shared.makeNoiseReducer = { NeuralNoiseReducer(reductionDB: $0) }
        PocketWatchLink.shared.activate()       // the Apple Watch app
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Main", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = PocketSceneDelegate.self
        return configuration
    }
}
