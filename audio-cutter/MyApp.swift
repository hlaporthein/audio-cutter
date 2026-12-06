import SwiftUI

@main
struct AudioCutterApp: App {
    var body: some Scene {
        WindowGroup("Audio Cutter") {
            #if os(macOS)
            ContentView()
                .frame(minWidth: 430, minHeight: 500)
            #else
            NavigationStack {
                ContentView()
                    .navigationBarTitleDisplayMode(.inline)
            }
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 790, height: 700)
        .windowResizability(.contentMinSize)
        #endif
    }
}
