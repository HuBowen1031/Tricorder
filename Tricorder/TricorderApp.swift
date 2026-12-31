import SwiftUI

@main
struct TricorderApp: App {
    var body: some Scene {
        WindowGroup {
            ScannerView()
                .preferredColorScheme(.dark)
                #if os(macOS)
                .frame(minWidth: 365, minHeight: 420)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 440, height: 800)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}
