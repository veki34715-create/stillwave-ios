import SwiftUI
import AVFoundation

@main
struct StillwaveApp: App {
    @StateObject private var engine = AppEngine()

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
                .preferredColorScheme(.dark)
        }
    }
}

final class AppEngine: ObservableObject {
    @Published var url: URL?

    init() {
        PlayerBridge.shared.activate()
        let port = LocalServer.shared.start()
        if port > 0 {
            url = URL(string: "http://127.0.0.1:\(port)/")
        }
        DispatchQueue.global(qos: .utility).async {
            _ = try? YT.home()
        }
    }
}
