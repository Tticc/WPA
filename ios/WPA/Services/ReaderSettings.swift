import Foundation
import SwiftUI

final class ReaderSettings: ObservableObject {
    static let defaultServerURL = "https://dedirock-1027226087.tail4aa29a.ts.net"
    static let defaultDirectIPServerURL = "http://100.73.31.5:8090"
    static let defaultZLibraryURL = "https://zh.z-library.sk"

    @AppStorage("wpa_server_url") var serverURL: String = defaultServerURL
    @AppStorage("wpa_zlibrary_url") var zLibraryURL: String = defaultZLibraryURL
    @AppStorage("wpa_reader_theme") var themeRaw: String = ReaderTheme.parchment.rawValue
    @AppStorage("wpa_font_family") var fontFamilyRaw: String = ReaderFontFamily.system.rawValue
    @AppStorage("wpa_font_size") var fontSize: Double = 19.0
    @AppStorage("wpa_line_spacing") var lineSpacing: Double = 10.0
    @AppStorage("wpa_paragraph_spacing") var paragraphSpacing: Double = 14.0
    @AppStorage("wpa_horizontal_padding") var horizontalPadding: Double = 20.0
    @AppStorage("wpa_first_line_indent") var firstLineIndent: Bool = true
    @AppStorage("wpa_speech_rate") var speechRate: Double = 0.52
    @AppStorage("wpa_speech_voice_id") var speechVoiceIdentifier: String = ""
    @AppStorage("wpa_auto_prefetch") var autoPrefetchNext: Bool = true
    @AppStorage("wpa_prefetch_count") var prefetchCount: Int = 10
    @AppStorage("wpa_tap_to_page") var tapToPage: Bool = true
    @AppStorage("wpa_debug_enabled") var debugEnabled: Bool = false

    @AppStorage("wpa_vocab_notify_enabled") var vocabNotifyEnabled: Bool = false
    @AppStorage("wpa_vocab_morning_hour") var morningHour: Int = 8
    @AppStorage("wpa_vocab_morning_minute") var morningMinute: Int = 30
    @AppStorage("wpa_vocab_evening_hour") var eveningHour: Int = 21
    @AppStorage("wpa_vocab_evening_minute") var eveningMinute: Int = 0

    var theme: ReaderTheme {
        get { ReaderTheme(rawValue: themeRaw) ?? .parchment }
        set {
            themeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var fontFamily: ReaderFontFamily {
        get { ReaderFontFamily(rawValue: fontFamilyRaw) ?? .system }
        set {
            fontFamilyRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var normalizedBaseURL: String {
        var trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = Self.defaultServerURL
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    var normalizedZLibraryURL: String {
        var trimmed = zLibraryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = Self.defaultZLibraryURL
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
