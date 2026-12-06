import Foundation

/// The app's name and version, from the bundle.
public enum AppInfo {
    public static let name = "Shack 6100"
    public static let tagline = "for the Xiegu X6100"

    public static var version: String {
        let i = Bundle.main.infoDictionary
        let v = i?["CFBundleShortVersionString"] as? String ?? "?"
        let b = i?["CFBundleVersion"] as? String ?? "?"
        return "Version \(v) (\(b))"
    }

    public static var copyright: String {
        Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
    }
}
