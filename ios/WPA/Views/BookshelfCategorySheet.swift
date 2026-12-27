import SwiftUI

struct BookshelfCategorySheet: View {
    let book: Book
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var customCategory: String

    private let columns = [
        GridItem(.adaptive(minimum: 84), spacing: AppTheme.Spacing.xs)
    ]

    init(book: Book, onSave: @escaping (String) -> Void) {
        self.book = book
        self.onSave = onSave
        _customCategory = State(initialValue: book.category)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text(book.bookTitle)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(2)

                        Text(sourceHint)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("自定义分类")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondaryText)

                        HStack(spacing: AppTheme.Spacing.xs) {
                            TextField("输入分类名，例如：历史", text: $customCategory)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.primaryText)
                                .padding(.horizontal, AppTheme.Spacing.sm)
                                .frame(minHeight: AppTheme.ControlSize.regular)
                                .background(AppTheme.cardBackground)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                                )

                            if !customCategory.isEmpty {
                                Button("清空") {
                                    customCategory = ""
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(minHeight: AppTheme.ControlSize.regular)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("常用分类")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondaryText)

                        LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            ForEach(BookshelfGrouper.presetCategories, id: \.self) { cat in
                                let selected = customCategory.trimmingCharacters(in: .whitespacesAndNewlines) == cat
                                Button {
                                    customCategory = cat
                                } label: {
                                    Text(cat)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? AppTheme.primaryText : AppTheme.badgeText)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.compact)
                                        .background(selected ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                                                .stroke(selected ? AppTheme.softPillBorder : AppTheme.cardBorder, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if book.categorySource == "manual" {
                        Button {
                            onSave("")
                            dismiss()
                        } label: {
                            Text("清除手动分类（恢复自动识别）")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(maxWidth: .infinity, minHeight: AppTheme.ControlSize.regular)
                                .background(AppTheme.unselectedFill)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(AppTheme.Spacing.md)
            }
            .background { SeaSaltBackgroundView() }
            .navigationTitle("修改分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(customCategory.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var sourceHint: String {
        switch book.categorySource {
        case "manual":
            return "当前为手动分类（不会被自动/AI 分类覆盖）：\(book.category)"
        case "ai":
            return "当前由 AI 自动分类：\(book.category)"
        case "epub":
            return "当前由 EPUB 元数据自动识别：\(book.category)"
        default:
            return "当前未分类，可手动选择或使用 AI 批量分类"
        }
    }
}
