import SwiftUI

@main
struct WPAApp: App {
    @StateObject private var settings = ReaderSettings()
    @StateObject private var localStore = LocalStore.shared
    @StateObject private var epubStore = EpubLocalStore.shared
    @StateObject private var speech = SpeechManager.shared
    @StateObject private var notifier = NotificationManager.shared
    @StateObject private var debugLogs = DebugLogStore.shared
    @StateObject private var readingTracker = ReadingTimeTracker.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(localStore)
                .environmentObject(epubStore)
                .environmentObject(speech)
                .environmentObject(notifier)
                .environmentObject(readingTracker)
                .onAppear {
                    readingTracker.configure(baseURL: settings.normalizedBaseURL)
                }
                .onChange(of: settings.serverURL) { _, _ in
                    readingTracker.configure(baseURL: settings.normalizedBaseURL)
                }
                .onOpenURL { url in
                    notifier.handleIncomingURL(url)
                }
        }
    }
}
