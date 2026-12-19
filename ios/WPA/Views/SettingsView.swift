import SwiftUI
import UIKit

struct SettingsView: View {
    let zlibService: ZLibraryWebService
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var debugLogs = DebugLogStore.shared

    @State private var debugCopiedTip: String = ""

    @State private var healthResult: String = ""
    @State private var isTestingHealth: Bool = false
    @State private var showClearAlert: Bool = false

    @State private var barkServer: String = "https://api.day.app"
    @State private var barkKeyInput: String = ""
    @State private var barkMaskedKey: String = ""
    @State private var barkEnabled: Bool = true
    @State private var barkStatusText: String = ""
    @State private var isBusyBark: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("VPS 书架服务地址", text: $settings.serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    HStack(spacing: 10) {
                        let isDomain = settings.normalizedBaseURL == ReaderSettings.defaultServerURL
                        let directIP = ReaderSettings.defaultDirectIPServerURL
                        let isDirectIP = settings.normalizedBaseURL == directIP

                        Button {
                            switchServerURL(ReaderSettings.defaultServerURL)
                        } label: {
                            Text("Tailscale HTTPS 域名")
                                .font(.caption.weight(isDomain ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(isDomain ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                                .foregroundStyle(isDomain ? AppTheme.primaryText : AppTheme.secondaryText)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isDomain ? AppTheme.softPillBorder : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.borderless)

                        Button {
                            switchServerURL(directIP)
                        } label: {
                            Text("内网直连 IP")
                                .font(.caption.weight(isDirectIP ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(isDirectIP ? AppTheme.softPillBackground : AppTheme.unselectedFill)
                                .foregroundStyle(isDirectIP ? AppTheme.primaryText : AppTheme.secondaryText)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isDirectIP ? AppTheme.softPillBorder : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.borderless)
                    }

                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("测试服务器连通性")
                            Spacer()
                            if isTestingHealth {
                                ProgressView()
                            } else if !healthResult.isEmpty {
                                Text(healthResult)
                                    .font(.caption)
                                    .foregroundStyle(healthResult.contains("成功") ? AppTheme.positiveText : .red)
                            }
                        }
                    }
                } header: {
                    Text("VPS 书架连接")
                } footer: {
                    Text("默认通过 Tailscale MagicDNS HTTPS（\(ReaderSettings.defaultServerURL)）访问，也可切换为 Tailscale 内网直连 HTTP。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    TextField("Z-Library 镜像域名", text: $settings.zLibraryURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("恢复默认域名 (\(ReaderSettings.defaultZLibraryURL))") {
                        settings.zLibraryURL = ReaderSettings.defaultZLibraryURL
                    }
                    .font(.caption)
                } header: {
                    Text("Z-Library 搜书域名")
                } footer: {
                    Text("书架按键盘右下角「搜索」键时通过内置浏览器检索 Z-Library，并将下载的 EPUB/TXT 传至 VPS 拆章入库。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    HStack {
                        Text("服务端状态")
                        Spacer()
                        if isBusyBark {
                            ProgressView()
                        } else if !barkMaskedKey.isEmpty {
                            Text(barkEnabled ? "已开启 (\(barkMaskedKey))" : "已暂停 (\(barkMaskedKey))")
                                .font(.caption)
                                .foregroundStyle(barkEnabled ? AppTheme.positiveText : .orange)
                        } else {
                            Text("未配置")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }

                    TextField("Bark 服务器地址", text: $barkServer)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField("Bark Device Key（或整条推送 URL）", text: $barkKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle("启用 Bark 推送", isOn: $barkEnabled)
                        .tint(AppTheme.toggleTint)

                    Button("保存 Bark 配置到 VPS") {
                        Task { await saveBarkConfig() }
                    }
                    .disabled(isBusyBark)

                    Button("发送 Bark 测试通知（点击跳回本 App）") {
                        Task { await sendBarkTest() }
                    }
                    .disabled(isBusyBark)

                    Button("立即推送一次今日英语单词") {
                        Task { await triggerVocabPushNow() }
                    }
                    .disabled(isBusyBark)

                    if !barkStatusText.isEmpty {
                        Text(barkStatusText)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                } header: {
                    Text("Bark 实时推送（VPS）")
                } footer: {
                    Text("使用官方 api.day.app 推送到你的 iPhone；点击 Bark 通知会通过 wpa:// 直接跳回本 App。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("本机永久离线缓存") {
                    HStack {
                        Text("已占用存储空间")
                        Spacer()
                        Text(localStore.formattedDiskSize)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Button("刷新存储统计") {
                        localStore.refreshStorageStats()
                    }
                    Button("清空所有本机离线小说缓存", role: .destructive) {
                        showClearAlert = true
                    }
                    DownloadCleanupRow(service: zlibService)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    LabeledContent("当前版本", value: updater.currentVersionDescription)

                    if let localSize = updater.localIPASizeBytes {
                        let timeText = updater.localIPAModifiedAt.map(AppUpdater.formatDate) ?? ""
                        LabeledContent("本机安装包", value: "\(AppUpdater.formatBytes(localSize)) · \(timeText)")
                    } else {
                        LabeledContent("本机安装包", value: "未下载")
                    }

                    if let remoteTime = updater.remoteUpdatedAt {
                        LabeledContent("云端最新包", value: "\(AppUpdater.formatBytes(updater.remoteSizeBytes)) · \(AppUpdater.formatDate(remoteTime))")
                    }

                    Button {
                        Task { await updater.checkLatestRelease() }
                    } label: {
                        HStack {
                            Label("检查云端最新包", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if updater.isChecking {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(updater.isChecking || updater.isDownloading)

                    if updater.isDownloading {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: updater.progress)
                            HStack {
                                Text(updater.statusMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("取消", role: .destructive) {
                                    updater.cancelDownload()
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 2)
                    } else {
                        Button {
                            updater.downloadAndOverwriteIPA()
                        } label: {
                            Label(
                                updater.localIPASizeBytes == nil ? "下载最新安装包 (.ipa)" : "下载并覆盖本地旧安装包 (.ipa)",
                                systemImage: "arrow.down.doc.fill"
                            )
                        }
                    }

                    if updater.localIPASizeBytes != nil {
                        Button {
                            updater.openSideStoreApp()
                        } label: {
                            Label("打开 SideStore 去安装", systemImage: "arrow.up.forward.app.fill")
                        }
                    }

                    Button {
                        updater.installViaSideStoreURL()
                    } label: {
                        Label("SideStore 在线直装（免存文件）", systemImage: "bolt.horizontal.circle")
                    }
                    .disabled(updater.isDownloading)

                    if !updater.statusMessage.isEmpty && !updater.isDownloading {
                        Text(updater.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !updater.errorMessage.isEmpty {
                        Text(updater.errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("应用更新（自动覆盖旧包）")
                } footer: {
                    Text("下载后会自动覆盖「文件 → 我的 iPhone → WPA → WPA.ipa」，不会生成 WPA 2.ipa，也无需手动删除旧文件；打开 SideStore 点左上角 + 选该文件即可安装。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("关于 WPA (Wenc's Personal Agent)") {
                    LabeledContent("当前版本", value: updater.currentVersionDescription)
                    LabeledContent("抓源方式", value: "iPhone Safari + Userscripts")
                    LabeledContent("后端服务", value: "VPS WPA Server + SQLite")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Toggle("开启 Debug 诊断模式", isOn: $settings.debugEnabled)
                        .tint(AppTheme.toggleTint)

                    if settings.debugEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前网络路径")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(debugLogs.networkSummary)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)

                        Button {
                            Task {
                                await debugLogs.runOneClickProbe(currentServerURL: settings.normalizedBaseURL)
                            }
                        } label: {
                            HStack {
                                Label("一键网络诊断（域名 vs 直连IP测速）", systemImage: "stethoscope")
                                Spacer()
                                if debugLogs.isProbing {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(debugLogs.isProbing)

                        if !debugLogs.probeReport.isEmpty {
                            Text(debugLogs.probeReport)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(.vertical, 2)
                        }

                        Button {
                            UIPasteboard.general.string = debugLogs.buildClipboardReport(currentServerURL: settings.normalizedBaseURL)
                            debugCopiedTip = "已复制 \(debugLogs.logs.count) 条日志，可直接粘贴发给我"
                        } label: {
                            Label("复制完整 Debug 日志", systemImage: "doc.on.doc")
                        }

                        if !debugCopiedTip.isEmpty {
                            Text(debugCopiedTip)
                                .font(.caption)
                                .foregroundStyle(AppTheme.positiveText)
                        }

                        Button("清空日志", role: .destructive) {
                            debugLogs.clearLogs()
                            debugCopiedTip = ""
                        }

                        if !debugLogs.logs.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("最近日志（共 \(debugLogs.logs.count) 条，显示最新 30 条）")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                ForEach(Array(debugLogs.logs.suffix(30).reversed().enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("诊断与调试 (Debug)")
                } footer: {
                    Text("开启后可查看每次请求耗时、错误码、前后台切换与 Tailscale VPN 隧道状态，并支持一键复制诊断报告。")
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .background { SeaSaltBackgroundView() }
            .navigationTitle("设置")
            .alert("确认清空本机全部离线章节？", isPresented: $showClearAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    localStore.clearAllLocalCache()
                }
            } message: {
                Text("仅删除手机本地离线文件，不会删除你 VPS 书架里的数据。")
            }
            .onAppear {
                Task { await loadBarkConfig() }
            }
        }
    }

    private func switchServerURL(_ target: String) {
        settings.serverURL = target
        healthResult = ""
        barkStatusText = ""
        Task { await loadBarkConfig() }
    }

    private func loadBarkConfig() async {
        do {
            let cfg = try await APIClient.shared.fetchBarkConfig(baseURL: settings.normalizedBaseURL)
            barkServer = cfg.barkServer
            barkMaskedKey = cfg.barkKeyMasked
            barkEnabled = cfg.enabled
        } catch {
            // 静默忽略离线状态加载失败
        }
    }

    private func saveBarkConfig() async {
        isBusyBark = true
        defer { isBusyBark = false }
        do {
            let res = try await APIClient.shared.saveBarkConfig(
                baseURL: settings.normalizedBaseURL,
                barkServer: barkServer,
                barkKey: barkKeyInput,
                enabled: barkEnabled
            )
            barkServer = res.barkServer
            barkMaskedKey = res.barkKeyMasked
            barkEnabled = res.enabled
            barkKeyInput = ""
            barkStatusText = res.active ? "已保存，Bark 推送已就绪" : "已保存"
        } catch {
            barkStatusText = "保存失败：\(error.localizedDescription)"
        }
    }

    private func sendBarkTest() async {
        isBusyBark = true
        defer { isBusyBark = false }
        do {
            let res = try await APIClient.shared.testBarkPush(baseURL: settings.normalizedBaseURL)
            barkStatusText = res.ok ? "测试通知已发送，请点击锁屏/横幅验证跳转" : (res.error ?? "发送失败")
        } catch {
            barkStatusText = "测试失败：\(error.localizedDescription)"
        }
    }

    private func triggerVocabPushNow() async {
        isBusyBark = true
        defer { isBusyBark = false }
        do {
            let res = try await APIClient.shared.triggerVocabPushNow(baseURL: settings.normalizedBaseURL)
            if let w = res.newWord ?? res.word {
                barkStatusText = "已推送单词：\(w.word)"
            } else {
                barkStatusText = res.ok ? "已触发单词推送，请查收 Bark 通知" : "触发失败"
            }
        } catch {
            barkStatusText = "推送失败：\(error.localizedDescription)"
        }
    }

    private func testConnection() async {
        isTestingHealth = true
        defer { isTestingHealth = false }
        let start = Date()
        let ok = await APIClient.shared.healthCheck(baseURL: settings.normalizedBaseURL)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        healthResult = ok ? "连接成功 (\(ms) ms)" : "连接失败，请检查 Tailscale"
        if ok {
            await loadBarkConfig()
        }
    }
}

private struct DownloadCleanupRow: View {
    @ObservedObject var service: ZLibraryWebService
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("清理下载残留") {
                Task { await clean() }
            }
            .disabled(service.downloadFilesBusy)
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: service.isDownloadingAny) { _, downloading in
            if downloading { message = "" }
        }
    }

    private var status: String {
        if service.isCleaningDownloads { return "正在清理…" }
        if service.isDownloadingAny { return "Z-Library 正在导入书籍，请稍后再清理。" }
        return message.isEmpty ? "仅删除 Z-Library 临时原文件，不影响离线章节和 VPS 书架。" : message
    }

    private func clean() async {
        do {
            let result = try await service.cleanDownloadResidue()
            if result.removed == 0 && result.failed == 0 {
                message = "未发现下载残留。"
                return
            }
            let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
            message = "已清理 \(result.removed) 个文件，共 \(size)。"
            if result.failed > 0 { message += "另有 \(result.failed) 个文件清理失败，请重试。" }
        } catch {
            message = "清理失败，请稍后重试。"
        }
    }
}
