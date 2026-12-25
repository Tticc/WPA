import SwiftUI
import Charts

struct VPSMonitorView: View {
    let baseURL: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var metrics: VPSMetrics?
    @State private var lastRefresh: Date?
    @State private var failure: String?
    @State private var loading = false
    @State private var period = 7

    private let inbound = AppTheme.positiveText
    private let outbound = Color.blue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("VPS 监控").font(.title2.bold())
                    Spacer()
                    if let lastRefresh {
                        Text("更新于 \(lastRefresh.formatted(date: .omitted, time: .standard))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                if let failure {
                    Text(failure).font(.subheadline).foregroundStyle(AppTheme.secondaryText)
                }
                if let metrics {
                    if let traffic = metrics.traffic, traffic.quota > 0 {
                        overview(traffic)
                        trend(traffic)
                    } else {
                        card {
                            Text("流量统计暂不可用").font(.headline)
                            Text("请确认服务器已启用 vnStat，并等待首次采样。")
                                .font(.footnote).foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                    card {
                        Text("实时网速").font(.headline)
                        HStack {
                            metric("下载", value: VPSMetrics.size(metrics.download) + "/s", incoming: true)
                            metric("上传", value: VPSMetrics.size(metrics.upload) + "/s", incoming: false)
                        }
                    }
                    card {
                        Text("硬件监控").font(.headline)
                        gauge("CPU", metrics.cpu)
                        gauge("内存", metrics.memory)
                        gauge("磁盘", metrics.disk)
                    }
                } else if loading {
                    ProgressView("正在获取监控数据…").frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .frame(maxWidth: AppTheme.Layout.readableMaxWidth, alignment: .leading)
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.always)
        .foregroundStyle(AppTheme.primaryText)
        .background { SeaSaltBackgroundView() }
        .refreshable { await refresh() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                do {
                    try await Task.sleep(for: .seconds(failure == nil ? 4 : 15))
                } catch { return }
            }
        }
    }

    @MainActor
    private func refresh() async {
        guard !loading, scenePhase == .active, !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await APIClient.shared.fetchVPSMetrics(baseURL: baseURL)
            try Task.checkCancellation()
            metrics = result
            lastRefresh = Date()
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            metrics = nil
            failure = ((error as? APIError)?.localizedDescription ?? "连接失败，请检查书架地址与 Tailscale。")
                + " 下拉重试或等待自动刷新。"
        }
    }

    private func overview(_ traffic: VPSMetrics.Traffic) -> some View {
        card {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("本月流量").font(.headline)
                        Text("估算").font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(AppTheme.lemonBadgeBackground, in: Capsule())
                    }
                    Text(VPSMetrics.size(traffic.used))
                        .font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.65)
                    Text("共 \(VPSMetrics.size(traffic.quota)) · 剩余 \(VPSMetrics.size(traffic.remaining))")
                        .font(.footnote).foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()
                ZStack {
                    Circle().stroke(AppTheme.unselectedFill, lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(1, max(0, traffic.fraction))))
                        .stroke(inbound, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(traffic.fraction.formatted(.percent.precision(.fractionLength(0...1))))
                        .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(width: 88, height: 88).padding(6)
            }
            Divider()
            HStack {
                metric("入站", value: VPSMetrics.size(traffic.rx), incoming: true)
                metric("出站", value: VPSMetrics.size(traffic.tx), incoming: false)
            }
            let updated = Date(timeIntervalSince1970: traffic.updatedAt)
            Text("服务器自然月 · 双向合计 · \(updated.formatted(date: .numeric, time: .shortened))")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            if traffic.partial {
                Text("本月记录不完整，已用量仅含采集到的流量。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
    }

    private func trend(_ traffic: VPSMetrics.Traffic) -> some View {
        let days = Array(traffic.days.suffix(period))
        let labels = days.enumerated().compactMap { index, day in
            period == 7 || index % 6 == 0 || index == days.count - 1 ? day.label : nil
        }
        return card {
            HStack {
                Text("流量趋势").font(.headline)
                Spacer()
                Picker("天数", selection: $period) {
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                }
                .pickerStyle(.segmented).frame(width: 144)
            }
            Chart(days) { day in
                if let rx = day.rx, let tx = day.tx {
                    BarMark(x: .value("日期", day.label), y: .value("流量", rx))
                        .foregroundStyle(by: .value("方向", "入站"))
                    BarMark(x: .value("日期", day.label), y: .value("流量", tx))
                        .foregroundStyle(by: .value("方向", "出站"))
                }
            }
            .chartForegroundStyleScale(["入站": inbound, "出站": outbound])
            .chartXScale(domain: days.map(\.label))
            .chartXAxis {
                AxisMarks(values: labels) { _ in AxisValueLabel() }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { tick in
                    AxisGridLine()
                    AxisValueLabel {
                        if let bytes = tick.as(Double.self) { Text(VPSMetrics.size(bytes)) }
                    }
                }
            }
            .frame(height: 155)
            if days.contains(where: { $0.rx == nil || $0.tx == nil }) {
                Text("部分日期没有采集记录，图中留空。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
    }

    private func metric(_ title: String, value: String, incoming: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: incoming ? "arrow.down" : "arrow.up")
                .font(.subheadline).foregroundStyle(incoming ? inbound : outbound)
            Text(value).font(.title3.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gauge(_ title: String, _ percent: Double) -> some View {
        HStack {
            Text(title).frame(width: 44, alignment: .leading)
            ProgressView(value: min(max(percent, 0), 100), total: 100).tint(AppTheme.toggleTint)
            Text((percent / 100).formatted(.percent.precision(.fractionLength(1))))
                .monospacedDigit().frame(width: 68, alignment: .trailing)
        }
        .font(.subheadline)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppTheme.Spacing.md)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.lg, style: .continuous).stroke(AppTheme.cardBorder))
    }
}
