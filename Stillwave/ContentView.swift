import SwiftUI

struct ContentView: View {
    @ObservedObject var engine: AppEngine

    var body: some View {
        ZStack {
            Color(red: 12.0 / 255.0, green: 14.0 / 255.0, blue: 18.0 / 255.0)
                .ignoresSafeArea()
            if let url = engine.url {
                WebView(url: url)
            }
        }
        .background(Color(red: 12.0 / 255.0, green: 14.0 / 255.0, blue: 18.0 / 255.0).ignoresSafeArea())
    }
}
