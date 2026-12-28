import SwiftUI

struct BookCoverView: View {
    let book: Book
    var cornerRadius: CGFloat = AppTheme.Radius.sm
    var showBadges: Bool = false
    var isOfflineReady: Bool = false

    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var epubStore: EpubLocalStore
    @ObservedObject private var coverCache = BookshelfCoverCache.shared

    private var palette: CoverPalette {
        CoverPalette.palette(for: book.bookKey)
    }

    var body: some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                if let uiImage = coverCache.image(for: book.bookKey) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholderCover
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if showBadges && book.isPinned {
                    Text("置顶")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, AppTheme.Spacing.xxs + 2)
                        .padding(.vertical, 2)
                        .background(AppTheme.barGlassBackground)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(AppTheme.softPillBorder, lineWidth: 1))
                        .padding(AppTheme.Spacing.xxs + 2)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if showBadges {
                    bottomLeadingBadge
                        .padding(AppTheme.Spacing.xxs + 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 4, x: 0, y: 2)
            .onAppear {
                if book.isEpub {
                    coverCache.requestCover(
                        for: book,
                        baseURL: settings.normalizedBaseURL,
                        epubStore: epubStore
                    )
                }
            }
    }

    private var placeholderCover: some View {
        ZStack(alignment: .leading) {
            LinearGradient(
                colors: [palette.top, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // 左侧书脊压痕
            Rectangle()
                .fill(Color.black.opacity(0.06))
                .frame(width: 6)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Spacer(minLength: AppTheme.Spacing.xxs)

                Text(book.bookTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                if !book.author.isEmpty {
                    coverFooterLabel(book.author, opacity: 0.72)
                } else if !book.siteName.isEmpty {
                    coverFooterLabel(book.siteName, opacity: 0.66)
                }
            }
            .padding(.leading, AppTheme.Spacing.sm)
            .padding(.trailing, AppTheme.Spacing.xs)
            .padding(.vertical, AppTheme.Spacing.sm)
        }
    }

    @ViewBuilder
    private var bottomLeadingBadge: some View {
        if book.isEpub || isOfflineReady {
            HStack(spacing: AppTheme.Spacing.xxs) {
                if isOfflineReady {
                    Image(systemName: "checkmark.icloud.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.positiveText)
                }
                if book.isEpub {
                    Text("EPUB")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.badgeText)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xxs + 2)
            .padding(.vertical, 3)
            .background(AppTheme.barGlassBackground)
            .clipShape(Capsule())
            .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(bottomLeadingAccessibilityLabel)
        }
    }

    private var bottomLeadingAccessibilityLabel: String {
        switch (book.isEpub, isOfflineReady) {
        case (true, true): return "EPUB，本机已离线"
        case (true, false): return "EPUB"
        case (false, true): return "本机已离线"
        case (false, false): return ""
        }
    }

    private func coverFooterLabel(_ text: String, opacity: Double) -> some View {
        let hasBottomLeadingBadge = showBadges && (isOfflineReady || book.isEpub)
        let leadingClearance: CGFloat = !hasBottomLeadingBadge
            ? 0
            : (book.isEpub ? AppTheme.Spacing.xxxl : AppTheme.Spacing.xl + AppTheme.Spacing.xs)
        return Text(text)
            .font(.caption2)
            .foregroundStyle(palette.ink.opacity(opacity))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: hasBottomLeadingBadge ? .trailing : .leading)
            .padding(.leading, leadingClearance)
    }
}

private struct CoverPalette {
    let top: Color
    let bottom: Color
    let ink: Color

    static let all: [CoverPalette] = [
        CoverPalette(top: Color(red: 0.89, green: 0.95, blue: 0.96), bottom: Color(red: 0.78, green: 0.89, blue: 0.91), ink: Color(red: 0.10, green: 0.24, blue: 0.27)),
        CoverPalette(top: Color(red: 0.96, green: 0.94, blue: 0.88), bottom: Color(red: 0.91, green: 0.86, blue: 0.76), ink: Color(red: 0.24, green: 0.19, blue: 0.12)),
        CoverPalette(top: Color(red: 0.92, green: 0.94, blue: 0.98), bottom: Color(red: 0.83, green: 0.87, blue: 0.95), ink: Color(red: 0.13, green: 0.18, blue: 0.30)),
        CoverPalette(top: Color(red: 0.90, green: 0.95, blue: 0.91), bottom: Color(red: 0.81, green: 0.89, blue: 0.82), ink: Color(red: 0.12, green: 0.24, blue: 0.16)),
        CoverPalette(top: Color(red: 0.97, green: 0.92, blue: 0.92), bottom: Color(red: 0.92, green: 0.83, blue: 0.83), ink: Color(red: 0.29, green: 0.15, blue: 0.15)),
        CoverPalette(top: Color(red: 0.94, green: 0.92, blue: 0.96), bottom: Color(red: 0.86, green: 0.82, blue: 0.91), ink: Color(red: 0.22, green: 0.16, blue: 0.29)),
    ]

    static func palette(for key: String) -> CoverPalette {
        var hash: UInt64 = 5381
        for byte in key.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        return all[Int(hash % UInt64(all.count))]
    }
}

struct BookshelfGridBookCard: View {
    let book: Book
    var subtitle: String? = nil
    var isOfflineReady: Bool = false
    var downloadText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs + 2) {
            BookCoverView(
                book: book,
                showBadges: true,
                isOfflineReady: isOfflineReady
            )
            .overlay(alignment: .bottom) {
                if let downloadText {
                    HStack(spacing: AppTheme.Spacing.xxs) {
                        ProgressView().scaleEffect(0.65)
                        Text(downloadText)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, AppTheme.Spacing.xxs + 2)
                    .padding(.vertical, AppTheme.Spacing.xxs)
                    .frame(maxWidth: .infinity)
                    .background(AppTheme.barGlassBackground)
                }
            }

            Text(book.bookTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }
}
