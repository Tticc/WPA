import SwiftUI

@main
struct WPAApp: App {
    @StateObject private var settings = ReaderSettings()
    @StateObject private var localStore = LocalStore.shared
    @StateObject private var epubStore = EpubLocalStore.shared
    @StateObject private var speech = SpeechManager.shared
    @StateObject private var notifier = NotificationManager.shared
    @StateObject private var debugLogs = DebugLogStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(localStore)
                .environmentObject(epubStore)
                .environmentObject(speech)
                .environmentObject(notifier)
                .onOpenURL { url in
                    notifier.handleIncomingURL(url)
                }
        }
    }
}
