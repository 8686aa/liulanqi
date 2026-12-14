import SwiftUI

@main
struct iBrowserApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            UrlEntryView()
                .preferredColorScheme(nil)
        }
    }
}
