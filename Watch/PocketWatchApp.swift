import SwiftUI

/// The Apple Watch app of Shack 6100 Pocket: for now FT8's messages from
/// the iPhone, read only (WatchModel receives them).
@main
struct PocketWatch_Watch_AppApp: App {
    @StateObject private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
