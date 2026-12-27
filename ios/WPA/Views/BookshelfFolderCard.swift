import SwiftUI

/// 三级真实封面叠层卡片（对齐微信读书：1 本无叠层 / 2 本右露 1 层 / ≥3 本右露 2 层）。
struct BookshelfFolderCard: View {
    let group: BookshelfGroup

    private var covers: [Book] { group.coverBooks }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs + 2) {
            GeometryReader { geo in
                let totalW = geo.size.width
                let totalH = geo.size.height
                let step: CGFloat = covers.count >= 3 ? 10 : (covers.count == 2 ? 9 : 0)
                let layers = max(0, covers.count - 1)
                let frontW = max(1, totalW - step * CGFloat(layers))

                ZStack(alignment: .bottomLeading) {
                    if covers.count >= 3 {
                        BookCoverView(book: covers[2], cornerRadius: AppTheme.Radius.xs)
                            .frame(width: frontW * 0.90, height: totalH * 0.86)
                            .offset(x: totalW - frontW * 0.90, y: 0)
                            .opacity(0.92)
                    }
                    if covers.count >= 2 {
                        BookCoverView(book: covers[1], cornerRadius: AppTheme.Radius.xs)
                            .frame(width: frontW * 0.95, height: totalH * 0.93)
                            .offset(x: step, y: 0)
                            .opacity(0.97)
                    }
                    if let first = covers.first {
                        BookCoverView(book: first, cornerRadius: AppTheme.Radius.sm)
                            .frame(width: frontW, height: totalH)
                    }
                }
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fit)

            Text(group.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)

            Text(group.countText)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}
