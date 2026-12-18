import SwiftUI

struct AgentVoiceRecordingBanner: View {
    let statusLabel: String
    let elapsedText: String
    let waveformLevels: [CGFloat]
    let isFinalizing: Bool
    let onCancel: () -> Void
    let onFinish: () -> Void

    @State private var isPulsing = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(AppTheme.toggleTint)
                    .frame(width: 8, height: 8)
                    .scaleEffect(isPulsing ? 1.25 : 0.85)
                    .opacity(isPulsing ? 1.0 : 0.45)

                VStack(alignment: .leading, spacing: 1) {
                    Text(statusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    Text(elapsedText)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            HStack(alignment: .center, spacing: 2.5) {
                ForEach(Array(waveformLevels.enumerated()), id: \.offset) { _, level in
                    Capsule(style: .continuous)
                        .fill(AppTheme.toggleTint.opacity(0.88))
                        .frame(width: 2.5, height: max(4, min(18, 4 + level * 14)))
                }
            }
            .frame(height: 20)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.08), value: waveformLevels)

            HStack(spacing: 6) {
                Button("取消", action: onCancel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(AppTheme.unselectedFill)
                    .clipShape(Capsule())
                    .buttonStyle(.plain)

                Button("完成", action: onFinish)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.positiveText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AppTheme.softPillBackground)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.softPillBorder, lineWidth: 1)
                    )
                    .disabled(isFinalizing)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AppTheme.softPillBorder, lineWidth: 1)
        )
        .onAppear {
            isPulsing = false
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }
}

struct AgentVoicePermissionBanner: View {
    let issue: AgentVoicePermissionIssue
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.orange)

            Text(issue.message)
                .font(.caption)
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)

            Spacer(minLength: 4)

            if issue.canOpenSettings {
                Button("去设置", action: onOpenSettings)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(AppTheme.lemonBadgeBackground)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                    )
                    .buttonStyle(.plain)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭权限提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

struct AgentVoiceErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.orange)

            Text(message)
                .font(.caption)
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭语音提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}
