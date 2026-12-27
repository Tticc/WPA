import SwiftUI

struct BookshelfFilterBar: View {
    @Binding var selectedTab: BookshelfTab

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Spacing.lg) {
                ForEach(BookshelfTab.allCases) { tab in
                    let isSelected = (tab == selectedTab)
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: AppTheme.Spacing.xxs) {
                            Text(tab.label)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Capsule()
                                .fill(isSelected ? AppTheme.positiveText : Color.clear)
                                .frame(width: 18, height: 2.5)
                        }
                        .frame(minHeight: AppTheme.ControlSize.compact)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
        }
    }
}
