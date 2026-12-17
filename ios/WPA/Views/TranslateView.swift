import SwiftUI
import UIKit
#if canImport(Translation)
import Translation
#endif

struct TranslateView: View {
    var isActive: Bool = true

    var body: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            TranslateContentIOS18View(isActive: isActive)
        } else {
            iosUnsupportedView
        }
        #else
        iosUnsupportedView
        #endif
    }

    private var iosUnsupportedView: some View {
        NavigationStack {
            ContentUnavailableView(
                "需要 iOS 18.0 及以上系统",
                systemImage: "exclamationmark.triangle",
                description: Text("端侧离线中英互译依赖苹果 iOS 18 原生 Translation 框架，请升级系统后使用。")
            )
            .navigationTitle("离线翻译")
        }
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
@MainActor
private struct TranslateContentIOS18View: View {
    let isActive: Bool

    private struct TranslationChunk: Equatable, Sendable {
        let index: Int
        let text: String
    }

    private struct TranslationPass: Equatable, Sendable {
        let id: UUID
        let recordId: String
        let sourceId: String
        let targetId: String
        let chunks: [TranslationChunk]
        let prepareOnly: Bool
    }

    private struct SelectedWordHighlight: Equatable {
        let paragraphId: Int
        let isTranslation: Bool
        let range: NSRange
        let word: String
    }

    private struct PendingWordFallback: Sendable {
        let token: UUID
        let word: String
    }

    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var speech: SpeechManager

    @State private var inputText: String = ""
    @State private var direction: TranslationDirection = .auto
    @State private var displayMode: BilingualDisplayMode = .bilingual
    @State private var currentRecord: TranslationRecord?
    @State private var editingRecordId: String?

    @State private var isTranslating: Bool = false
    @State private var isPreparingPacks: Bool = false
    @State private var translatedDoneCount: Int = 0
    @State private var totalToTranslateCount: Int = 0
    @State private var errorBanner: String = ""
    @State private var toastText: String = ""
    @State private var toastTask: Task<Void, Never>?

    @State private var showHistorySheet: Bool = false
    @State private var enToZhStatus: LanguageAvailability.Status?
    @State private var zhToEnStatus: LanguageAvailability.Status?

    @State private var translationConfig: TranslationSession.Configuration?
    @State private var activePass: TranslationPass?
    @State private var queuedPasses: [TranslationPass] = []
    @State private var activeRunToken: UUID = UUID()

    @State private var selectedWord: SelectedWordHighlight?
    @State private var lookupResult: LocalDictLookupResult?
    @State private var isLookingUpWord: Bool = false
    @State private var fallbackWordTranslation: String = ""
    @State private var wordLookupConfig: TranslationSession.Configuration?
    @State private var pendingWordFallback: PendingWordFallback?

    private var bothPacksInstalled: Bool {
        enToZhStatus == .installed && zhToEnStatus == .installed
    }

    private var estimatedParagraphCount: Int {
        TranslationTextHelper.splitIntoParagraphs(inputText).count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if let record = currentRecord {
                    bilingualReaderView(record: record)
                } else {
                    editorHomeView
                }

                if !toastText.isEmpty {
                    VStack {
                        Spacer()
                        Text(toastText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.84))
                            .clipShape(Capsule())
                            .padding(.bottom, selectedWord == nil ? 22 : 246)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .navigationTitle(currentRecord == nil ? "离线翻译" : "双语阅读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    offlinePackStatusButton
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if currentRecord != nil {
                        Button {
                            openNewEditor()
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("新建翻译")
                    }
                    Button {
                        showHistorySheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                            if !localStore.translationHistory.isEmpty {
                                Text("\(localStore.translationHistory.count)")
                                    .font(.caption2.monospacedDigit())
                            }
                        }
                    }
                    .accessibilityLabel("翻译历史")
                }
            }
            .sheet(isPresented: $showHistorySheet) {
                TranslationHistorySheet { selected in
                    loadHistoryRecord(selected)
                }
            }
            .task {
                LocalDictionary.shared.preload()
                await refreshAvailability()
            }
            .translationTask(translationConfig) { session in
                let pass = await MainActor.run { self.activePass }
                guard let pass else { return }

                do {
                    try await session.prepareTranslation()
                    if pass.prepareOnly {
                        await self.refreshAvailability()
                        await MainActor.run {
                            guard self.activeRunToken == pass.id else { return }
                            if let next = self.dequeueNextPass() {
                                self.triggerPass(next)
                            } else {
                                self.isPreparingPacks = false
                                self.activePass = nil
                                self.showToast("中英离线语言包已就绪，可断网使用")
                            }
                        }
                        return
                    }

                    let requests = pass.chunks.map {
                        TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index))
                    }
                    var counter = 0
                    for try await response in session.translate(batch: requests) {
                        if Task.isCancelled { break }
                        let stillValid = await MainActor.run { self.activeRunToken == pass.id }
                        if !stillValid { break }
                        guard let idStr = response.clientIdentifier, let idx = Int(idStr) else { continue }
                        let translated = response.targetText
                        counter += 1
                        let shouldPersist = (counter % 5 == 0)
                        await MainActor.run {
                            self.applyTranslationResult(
                                recordId: pass.recordId,
                                paragraphIndex: idx,
                                translatedText: translated,
                                persistToDisk: shouldPersist
                            )
                        }
                    }

                    await self.refreshAvailability()
                    await MainActor.run {
                        guard self.activeRunToken == pass.id else { return }
                        self.persistCurrentRecord(recordId: pass.recordId)
                        if let next = self.dequeueNextPass() {
                            self.triggerPass(next)
                        } else {
                            self.isTranslating = false
                            self.activePass = nil
                            self.showToast("翻译完成")
                        }
                    }
                } catch is CancellationError {
                    await MainActor.run {
                        guard self.activeRunToken == pass.id else { return }
                        self.isTranslating = false
                        self.isPreparingPacks = false
                        self.activePass = nil
                        self.queuedPasses = []
                    }
                } catch {
                    let msg = error.localizedDescription
                    await self.refreshAvailability()
                    await MainActor.run {
                        guard self.activeRunToken == pass.id else { return }
                        if pass.prepareOnly {
                            self.isPreparingPacks = false
                            self.errorBanner = "离线语言包准备失败：\(msg)。请先联网并确认保留了系统「翻译」App。"
                        } else {
                            self.markChunksFailed(recordId: pass.recordId, indices: pass.chunks.map(\.index))
                            self.persistCurrentRecord(recordId: pass.recordId)
                            self.isTranslating = false
                            self.errorBanner = "离线翻译失败：\(msg)。首次使用需联网下载中英离线包，并确认保留系统「翻译」App。"
                        }
                        self.activePass = nil
                        self.queuedPasses = []
                    }
                }
            }
        }
    }

    // MARK: - 顶部离线包状态胶囊

    private var offlinePackStatusButton: some View {
        Button {
            prepareOfflinePacks()
        } label: {
            HStack(spacing: 5) {
                if isPreparingPacks {
                    ProgressView()
                        .controlSize(.mini)
                    Text("准备中")
                        .font(.caption.weight(.medium))
                } else if bothPacksInstalled {
                    Circle()
                        .fill(AppTheme.toggleTint)
                        .frame(width: 7, height: 7)
                    Text("离线就绪")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                } else {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                    Text("下载离线包")
                        .font(.caption.weight(.medium))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(AppTheme.cardBackground)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(AppTheme.cardBorder, lineWidth: 1)
            )
        }
        .disabled(isTranslating || isPreparingPacks)
    }

    // MARK: - 编辑输入首页

    private var editorHomeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !errorBanner.isEmpty {
                    errorBannerView
                }

                Picker("翻译方向", selection: $direction) {
                    ForEach(TranslationDirection.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    Button {
                        pasteAndTranslate()
                    } label: {
                        Label("粘贴并翻译", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(AppTheme.softPillBackground)
                            .foregroundStyle(AppTheme.primaryText)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(AppTheme.softPillBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isTranslating || isPreparingPacks)

                    Button {
                        startTranslation(rawText: inputText, existingRecordId: editingRecordId)
                    } label: {
                        Label("开始翻译", systemImage: "translate")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(AppTheme.cardBackground)
                            .foregroundStyle(AppTheme.primaryText)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(AppTheme.cardBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTranslating || isPreparingPacks)

                    if !inputText.isEmpty {
                        Button(role: .destructive) {
                            inputText = ""
                            editingRecordId = nil
                            errorBanner = ""
                        } label: {
                            Image(systemName: "trash")
                                .padding(9)
                                .background(AppTheme.cardBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空输入")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $inputText)
                            .font(.body)
                            .frame(minHeight: 220, maxHeight: 340)
                            .scrollContentBackground(.hidden)
                            .padding(8)

                        if inputText.isEmpty {
                            Text("粘贴或输入需要翻译的中/英文长文章，支持自动分段与中英双语对照阅读…")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(AppTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(AppTheme.cardBorder, lineWidth: 1)
                    )

                    HStack {
                        Text("字符数：\(inputText.count) · 预计分段：\(estimatedParagraphCount) 段")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("收起键盘") {
                            dismissKeyboard()
                        }
                        .font(.caption)
                    }
                }

                if !localStore.translationHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近翻译")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("查看全部 (\(localStore.translationHistory.count))") {
                                showHistorySheet = true
                            }
                            .font(.caption)
                        }

                        ForEach(Array(localStore.translationHistory.prefix(5))) { rec in
                            Button {
                                loadHistoryRecord(rec)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(rec.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        HStack(spacing: 8) {
                                            Text(rec.direction.title)
                                            Text("·")
                                            Text("\(rec.translatedCount)/\(rec.paragraphs.count) 段")
                                            Text("·")
                                            Text(rec.relativeTimeText)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .padding(.top, 4)
                                }
                                .padding(12)
                                .background(AppTheme.cardBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(AppTheme.cardBorder, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(16)
        }
        .background { SeaSaltBackgroundView() }
    }

    // MARK: - 双语对照阅读态

    private func bilingualReaderView(record: TranslationRecord) -> some View {
        let theme = settings.theme
        let bodySize = min(22, max(15, CGFloat(settings.fontSize)))
        let sidePadding = min(30, max(14, CGFloat(settings.horizontalPadding)))

        return VStack(spacing: 0) {
            // 顶部控制条
            VStack(spacing: 8) {
                Picker("显示模式", selection: $displayMode) {
                    ForEach(BilingualDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    Menu {
                        ForEach(TranslationDirection.allCases) { dir in
                            Button {
                                direction = dir
                                startTranslation(rawText: record.sourceText, existingRecordId: record.id)
                            } label: {
                                if record.direction == dir {
                                    Label(dir.title + "（重译）", systemImage: "checkmark")
                                } else {
                                    Text("切换为 " + dir.title)
                                }
                            }
                        }
                    } label: {
                        Label(record.direction.title, systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .disabled(isTranslating)

                    Button {
                        editSource(of: record)
                    } label: {
                        Label("编辑原文", systemImage: "pencil")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    Spacer()

                    Menu {
                        Button {
                            copyToClipboard(record.combinedBilingualText, tip: "已复制双语全文")
                        } label: {
                            Label("复制双语全文", systemImage: "doc.on.doc")
                        }
                        Button {
                            copyToClipboard(record.combinedTranslationText, tip: "已复制全部译文")
                        } label: {
                            Label("复制全部译文", systemImage: "text.quote")
                        }
                        Button {
                            copyToClipboard(record.sourceText, tip: "已复制原文")
                        } label: {
                            Label("复制原文", systemImage: "doc.plaintext")
                        }
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(AppTheme.readerAccent.opacity(0.16))
                            .clipShape(Capsule())
                    }
                }

                if isTranslating {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在离线翻译 \(translatedDoneCount) / \(max(1, totalToTranslateCount)) 段…")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                        Spacer()
                        Button("停止") {
                            stopActiveTranslation()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    }
                    .padding(.top, 2)
                }

                if !errorBanner.isEmpty {
                    errorBannerView
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(theme.barBackgroundColor)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text("\(record.paragraphs.count) 段 · \(record.sourceCharCount) 字符 · \(record.relativeTimeText)")
                        .font(.caption)
                        .foregroundStyle(theme.secondaryTextColor)

                    ForEach(record.paragraphs) { para in
                        paragraphCard(para: para, theme: theme, bodySize: bodySize)
                    }
                }
                .padding(.horizontal, sidePadding)
                .padding(.top, 16)
                .padding(.bottom, selectedWord == nil ? 20 : 250)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.backgroundColor)
            .overlay(alignment: .bottom) {
                if let sel = selectedWord {
                    wordLookupCard(selected: sel, theme: theme)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .preferredColorScheme(isActive ? theme.colorScheme : nil)
        .onChange(of: displayMode) { _, newMode in
            guard let sel = selectedWord else { return }
            if (newMode == .translationOnly && !sel.isTranslation) || (newMode == .sourceOnly && sel.isTranslation) {
                clearSelectedWord()
            }
        }
        .translationTask(wordLookupConfig) { session in
            let req = await MainActor.run { self.pendingWordFallback }
            guard let req else { return }
            do {
                let response = try await session.translate(req.word)
                await MainActor.run {
                    guard self.pendingWordFallback?.token == req.token else { return }
                    self.fallbackWordTranslation = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.isLookingUpWord = false
                }
            } catch {
                await MainActor.run {
                    guard self.pendingWordFallback?.token == req.token else { return }
                    self.isLookingUpWord = false
                }
            }
        }
    }

    @ViewBuilder
    private func paragraphCard(para: TranslatedParagraph, theme: ReaderTheme, bodySize: CGFloat) -> some View {
        let translatedTrimmed = para.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineSpacing = CGFloat(max(4, min(14, settings.lineSpacing * 0.75)))
        let sourceHasEnglish = Self.containsEnglishLetters(para.sourceText)
        let transHasEnglish = (para.directionTag == "zh->en") && Self.containsEnglishLetters(para.translatedText)

        VStack(alignment: .leading, spacing: 8) {
            if displayMode != .translationOnly {
                if sourceHasEnglish {
                    TappableWordTextView(
                        text: para.sourceText,
                        fontFamily: settings.fontFamily,
                        fontSize: bodySize,
                        lineSpacing: lineSpacing,
                        themeRaw: settings.themeRaw,
                        textColor: UIColor(theme.textColor),
                        highlightedRange: (selectedWord?.paragraphId == para.id && selectedWord?.isTranslation == false) ? selectedWord?.range : nil,
                        highlightColor: UIColor(AppTheme.readerAccent).withAlphaComponent(0.28)
                    ) { tappedWord, nsRange in
                        handleWordTap(paragraphId: para.id, isTranslation: false, word: tappedWord, range: nsRange)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(para.sourceText)
                        .font(settings.fontFamily.font(size: bodySize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(theme.textColor)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if displayMode != .sourceOnly {
                HStack(alignment: .top, spacing: 10) {
                    if displayMode == .bilingual {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(para.isFailed ? Color.red.opacity(0.7) : AppTheme.readerAccent.opacity(0.85))
                            .frame(width: 3)
                            .padding(.vertical, 2)
                    }

                    Group {
                        if !translatedTrimmed.isEmpty {
                            if transHasEnglish {
                                TappableWordTextView(
                                    text: para.translatedText,
                                    fontFamily: settings.fontFamily,
                                    fontSize: bodySize,
                                    lineSpacing: lineSpacing,
                                    themeRaw: settings.themeRaw,
                                    textColor: UIColor(displayMode == .bilingual ? theme.textColor.opacity(0.92) : theme.textColor),
                                    highlightedRange: (selectedWord?.paragraphId == para.id && selectedWord?.isTranslation == true) ? selectedWord?.range : nil,
                                    highlightColor: UIColor(AppTheme.readerAccent).withAlphaComponent(0.28)
                                ) { tappedWord, nsRange in
                                    handleWordTap(paragraphId: para.id, isTranslation: true, word: tappedWord, range: nsRange)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Text(para.translatedText)
                                    .font(settings.fontFamily.font(size: bodySize))
                                    .lineSpacing(lineSpacing)
                                    .foregroundStyle(displayMode == .bilingual ? theme.textColor.opacity(0.92) : theme.textColor)
                                    .textSelection(.enabled)
                            }
                        } else if para.isFailed {
                            Text("该段翻译未完成，可点击右上角方向菜单重译")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                        } else if isTranslating {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("正在翻译…")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                        } else {
                            Text("尚未翻译")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryTextColor)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, displayMode == .bilingual ? 8 : 0)
                .padding(.horizontal, displayMode == .bilingual ? 10 : 0)
                .background(
                    displayMode == .bilingual
                        ? theme.textColor.opacity(theme == .oledBlack ? 0.08 : 0.045)
                        : Color.clear
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .contextMenu {
            if !translatedTrimmed.isEmpty {
                Button {
                    copyToClipboard(para.translatedText, tip: "已复制该段译文")
                } label: {
                    Label("复制译文", systemImage: "text.quote")
                }
            }
            Button {
                copyToClipboard(para.sourceText, tip: "已复制该段原文")
            } label: {
                Label("复制原文", systemImage: "doc.plaintext")
            }
            if !translatedTrimmed.isEmpty {
                Button {
                    copyToClipboard("\(para.sourceText)\n\(para.translatedText)", tip: "已复制该段双语")
                } label: {
                    Label("复制本段双语", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var errorBannerView: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.subheadline)
            Text(errorBanner)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                errorBanner = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color.orange.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 逻辑控制

    private func pasteAndTranslate() {
        let clip = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clip.isEmpty else {
            showToast("剪贴板暂无文本")
            return
        }
        inputText = clip
        editingRecordId = nil
        startTranslation(rawText: clip, existingRecordId: nil)
    }

    private func startTranslation(rawText: String, existingRecordId: String?) {
        dismissKeyboard()
        clearSelectedWord()
        errorBanner = ""

        let parts = TranslationTextHelper.splitIntoParagraphs(rawText)
        guard !parts.isEmpty else {
            showToast("请先输入或粘贴要翻译的内容")
            return
        }

        var paragraphs: [TranslatedParagraph] = []
        var enChunks: [TranslationChunk] = []
        var zhChunks: [TranslationChunk] = []

        for (idx, part) in parts.enumerated() {
            if let resolved = TranslationTextHelper.resolvePair(for: part, mode: direction) {
                paragraphs.append(
                    TranslatedParagraph(
                        id: idx,
                        sourceText: part,
                        translatedText: "",
                        directionTag: resolved.tag
                    )
                )
                let chunk = TranslationChunk(index: idx, text: part)
                if resolved.tag == "en->zh" {
                    enChunks.append(chunk)
                } else {
                    zhChunks.append(chunk)
                }
            } else {
                paragraphs.append(
                    TranslatedParagraph(
                        id: idx,
                        sourceText: part,
                        translatedText: part,
                        directionTag: "passthrough"
                    )
                )
            }
        }

        let now = Date().timeIntervalSince1970
        let recId = existingRecordId ?? UUID().uuidString
        let existingCreatedAt = localStore.translationHistory.first(where: { $0.id == recId })?.createdAt ?? now
        let record = TranslationRecord(
            id: recId,
            title: TranslationTextHelper.extractTitle(from: rawText),
            sourceText: rawText,
            direction: direction,
            paragraphs: paragraphs,
            createdAt: existingCreatedAt,
            updatedAt: now
        )

        currentRecord = record
        editingRecordId = recId
        localStore.saveTranslationRecord(record)

        let totalNeeded = enChunks.count + zhChunks.count
        translatedDoneCount = 0
        totalToTranslateCount = totalNeeded

        guard totalNeeded > 0 else {
            isTranslating = false
            showToast("内容仅含数字或符号，已原样保留")
            return
        }

        let runId = UUID()
        activeRunToken = runId
        var passes: [TranslationPass] = []

        // 优先处理段落数较多的语种方向，混合文章时第二批紧接着串行执行
        if enChunks.count >= zhChunks.count {
            if !enChunks.isEmpty {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: recId,
                        sourceId: "en",
                        targetId: "zh-Hans",
                        chunks: enChunks,
                        prepareOnly: false
                    )
                )
            }
            if !zhChunks.isEmpty {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: recId,
                        sourceId: "zh-Hans",
                        targetId: "en",
                        chunks: zhChunks,
                        prepareOnly: false
                    )
                )
            }
        } else {
            if !zhChunks.isEmpty {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: recId,
                        sourceId: "zh-Hans",
                        targetId: "en",
                        chunks: zhChunks,
                        prepareOnly: false
                    )
                )
            }
            if !enChunks.isEmpty {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: recId,
                        sourceId: "en",
                        targetId: "zh-Hans",
                        chunks: enChunks,
                        prepareOnly: false
                    )
                )
            }
        }

        let first = passes.removeFirst()
        queuedPasses = passes
        isTranslating = true
        isPreparingPacks = false
        triggerPass(first)
    }

    private func prepareOfflinePacks() {
        Task {
            await refreshAvailability()
            if bothPacksInstalled {
                showToast("中英离线语言包已全部就绪，可断网使用")
                return
            }

            errorBanner = ""
            let runId = UUID()
            activeRunToken = runId
            var passes: [TranslationPass] = []
            if enToZhStatus != .installed {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: "",
                        sourceId: "en",
                        targetId: "zh-Hans",
                        chunks: [],
                        prepareOnly: true
                    )
                )
            }
            if zhToEnStatus != .installed {
                passes.append(
                    TranslationPass(
                        id: runId,
                        recordId: "",
                        sourceId: "zh-Hans",
                        targetId: "en",
                        chunks: [],
                        prepareOnly: true
                    )
                )
            }
            guard !passes.isEmpty else { return }
            let first = passes.removeFirst()
            queuedPasses = passes
            isPreparingPacks = true
            triggerPass(first)
        }
    }

    private func triggerPass(_ pass: TranslationPass) {
        activePass = pass
        let src = Locale.Language(identifier: pass.sourceId)
        let dst = Locale.Language(identifier: pass.targetId)
        if translationConfig?.source == src && translationConfig?.target == dst {
            translationConfig?.invalidate()
        } else {
            translationConfig = TranslationSession.Configuration(source: src, target: dst)
        }
    }

    private func dequeueNextPass() -> TranslationPass? {
        guard !queuedPasses.isEmpty else { return nil }
        return queuedPasses.removeFirst()
    }

    private func stopActiveTranslation() {
        activeRunToken = UUID()
        isTranslating = false
        isPreparingPacks = false
        activePass = nil
        queuedPasses = []
        if let rec = currentRecord {
            localStore.saveTranslationRecord(rec)
        }
        showToast("已停止翻译")
    }

    private func applyTranslationResult(
        recordId: String,
        paragraphIndex: Int,
        translatedText: String,
        persistToDisk: Bool
    ) {
        guard var rec = currentRecord, rec.id == recordId else { return }
        guard paragraphIndex >= 0 && paragraphIndex < rec.paragraphs.count else { return }
        rec.paragraphs[paragraphIndex].translatedText = translatedText
        rec.paragraphs[paragraphIndex].isFailed = false
        rec.updatedAt = Date().timeIntervalSince1970
        currentRecord = rec
        translatedDoneCount += 1
        if persistToDisk {
            localStore.saveTranslationRecord(rec)
        }
    }

    private func markChunksFailed(recordId: String, indices: [Int]) {
        guard var rec = currentRecord, rec.id == recordId else { return }
        for idx in indices where idx >= 0 && idx < rec.paragraphs.count {
            if rec.paragraphs[idx].translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rec.paragraphs[idx].isFailed = true
            }
        }
        rec.updatedAt = Date().timeIntervalSince1970
        currentRecord = rec
    }

    private func persistCurrentRecord(recordId: String) {
        guard let rec = currentRecord, rec.id == recordId else { return }
        localStore.saveTranslationRecord(rec)
    }

    private func refreshAvailability() async {
        let availability = LanguageAvailability()
        let enZh = await availability.status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "zh-Hans")
        )
        let zhEn = await availability.status(
            from: Locale.Language(identifier: "zh-Hans"),
            to: Locale.Language(identifier: "en")
        )
        enToZhStatus = enZh
        zhToEnStatus = zhEn
    }

    private func loadHistoryRecord(_ rec: TranslationRecord) {
        stopActiveTranslationIfRunning()
        clearSelectedWord()
        errorBanner = ""
        currentRecord = rec
        direction = rec.direction
        editingRecordId = rec.id
        inputText = rec.sourceText
    }

    private func openNewEditor() {
        stopActiveTranslationIfRunning()
        clearSelectedWord()
        errorBanner = ""
        currentRecord = nil
        editingRecordId = nil
        inputText = ""
    }

    private func editSource(of record: TranslationRecord) {
        stopActiveTranslationIfRunning()
        clearSelectedWord()
        errorBanner = ""
        inputText = record.sourceText
        direction = record.direction
        editingRecordId = record.id
        currentRecord = nil
    }

    private static func containsEnglishLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A) }
    }

    private func clearSelectedWord() {
        withAnimation(.easeInOut(duration: 0.16)) {
            selectedWord = nil
        }
        lookupResult = nil
        isLookingUpWord = false
        fallbackWordTranslation = ""
        pendingWordFallback = nil
    }

    private func handleWordTap(paragraphId: Int, isTranslation: Bool, word: String, range: NSRange) {
        let target = SelectedWordHighlight(
            paragraphId: paragraphId,
            isTranslation: isTranslation,
            range: range,
            word: word
        )
        if selectedWord == target {
            clearSelectedWord()
            return
        }

        withAnimation(.easeInOut(duration: 0.16)) {
            selectedWord = target
        }
        lookupResult = nil
        fallbackWordTranslation = ""
        isLookingUpWord = true

        let cleaned = LocalDictionary.cleanWord(word)
        let lookupWord = cleaned.isEmpty ? word : cleaned
        let reqToken = UUID()
        pendingWordFallback = PendingWordFallback(token: reqToken, word: lookupWord)

        Task {
            let res = await LocalDictionary.shared.lookup(lookupWord)
            await MainActor.run {
                guard self.selectedWord == target else { return }
                self.lookupResult = res
                if res.entry != nil {
                    self.isLookingUpWord = false
                } else {
                    let src = Locale.Language(identifier: "en")
                    let dst = Locale.Language(identifier: "zh-Hans")
                    if self.wordLookupConfig?.source == src && self.wordLookupConfig?.target == dst {
                        self.wordLookupConfig?.invalidate()
                    } else {
                        self.wordLookupConfig = TranslationSession.Configuration(source: src, target: dst)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func wordLookupCard(selected: SelectedWordHighlight, theme: ReaderTheme) -> some View {
        let entry = lookupResult?.entry
        let speakWord = entry?.word ?? LocalDictionary.cleanWord(selected.word)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(selected.word)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(theme.textColor)
                    .lineLimit(1)

                if let lemma = lookupResult?.matchedLemma, !lemma.isEmpty {
                    Text("原型 \(lemma)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.readerAccent.opacity(0.16))
                        .foregroundStyle(AppTheme.readerAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .lineLimit(1)
                }

                if let level = entry?.level, !level.isEmpty {
                    Text(level.uppercased())
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.14))
                        .foregroundStyle(.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    speech.speakEnglish(speakWord.isEmpty ? selected.word : speakWord)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill")
                        Text("发音")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(AppTheme.readerAccent.opacity(0.16))
                    .foregroundStyle(AppTheme.readerAccent)
                    .clipShape(Capsule())
                }
                .buttonStyle(.borderless)

                Button {
                    clearSelectedWord()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.secondaryTextColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭词卡")
            }

            if let phonetic = entry?.displayPhonetic, !phonetic.isEmpty {
                Text(phonetic)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryTextColor)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let entry {
                        if !entry.meanings.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(entry.meanings.enumerated()), id: \.offset) { _, m in
                                    Text(m.pos.isEmpty ? m.cn : "\(m.pos) \(m.cn)")
                                        .font(.subheadline)
                                        .foregroundStyle(theme.textColor)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        } else if !entry.summary.isEmpty {
                            Text(entry.summary)
                                .font(.subheadline)
                                .foregroundStyle(theme.textColor)
                        }

                        if !entry.exampleEn.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(entry.exampleEn)
                                        .font(.footnote.italic())
                                        .foregroundStyle(theme.textColor.opacity(0.9))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button {
                                        speech.speakEnglish(entry.exampleEn)
                                    } label: {
                                        Image(systemName: "speaker.wave.1")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.readerAccent)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                if !entry.exampleZh.isEmpty {
                                    Text(entry.exampleZh)
                                        .font(.caption)
                                        .foregroundStyle(theme.secondaryTextColor)
                                }
                            }
                            .padding(8)
                            .background(theme.textColor.opacity(theme == .oledBlack ? 0.08 : 0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    } else if isLookingUpWord {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在查询离线释义…")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryTextColor)
                        }
                    } else if !fallbackWordTranslation.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fallbackWordTranslation)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.textColor)
                            Text("系统离线词义（内置词库未收录音标）")
                                .font(.caption2)
                                .foregroundStyle(theme.secondaryTextColor)
                        }
                    } else {
                        Text("词库未收录该词，可点击右上角「发音」试听读音")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
        }
        .padding(14)
        .background(theme.barBackgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(theme.textColor.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(theme == .oledBlack ? 0.5 : 0.16), radius: 12, x: 0, y: 4)
    }

    private func stopActiveTranslationIfRunning() {
        guard isTranslating || isPreparingPacks else { return }
        activeRunToken = UUID()
        isTranslating = false
        isPreparingPacks = false
        activePass = nil
        queuedPasses = []
    }

    private func copyToClipboard(_ text: String, tip: String) {
        UIPasteboard.general.string = text
        showToast(tip)
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.16)) {
            toastText = text
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                toastText = ""
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

// MARK: - 历史记录弹窗

private struct TranslationHistorySheet: View {
    @EnvironmentObject private var localStore: LocalStore
    @Environment(\.dismiss) private var dismiss

    let onSelect: (TranslationRecord) -> Void

    @State private var searchText: String = ""
    @State private var showClearConfirm: Bool = false

    private var filteredRecords: [TranslationRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return localStore.translationHistory }
        return localStore.translationHistory.filter { rec in
            rec.title.localizedCaseInsensitiveContains(q) ||
            rec.sourceText.localizedCaseInsensitiveContains(q) ||
            rec.combinedTranslationText.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if localStore.translationHistory.isEmpty {
                    ContentUnavailableView(
                        "暂无翻译历史",
                        systemImage: "clock",
                        description: Text("翻译过的文章会自动保存在本机，断网也能随时重新打开对照阅读。")
                    )
                } else if filteredRecords.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filteredRecords) { rec in
                            Button {
                                onSelect(rec)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(rec.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)

                                    HStack(spacing: 8) {
                                        Text(rec.direction.title)
                                        Text("·")
                                        Text("\(rec.translatedCount)/\(rec.paragraphs.count) 段")
                                        Text("·")
                                        Text("\(rec.sourceCharCount) 字")
                                        Spacer()
                                        Text(rec.relativeTimeText)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            let toDelete = offsets.map { filteredRecords[$0].id }
                            for id in toDelete {
                                localStore.deleteTranslationRecord(id: id)
                            }
                        }
                        .listRowBackground(AppTheme.cardBackground)
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background { SeaSaltBackgroundView() }
                }
            }
            .navigationTitle("翻译历史 (\(localStore.translationHistory.count))")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索标题、原文或译文")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !localStore.translationHistory.isEmpty {
                        Button("清空", role: .destructive) {
                            showClearConfirm = true
                        }
                        .foregroundStyle(.red)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("确认清空全部翻译历史？", isPresented: $showClearConfirm) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    localStore.clearTranslationHistory()
                }
            } message: {
                Text("本地保存的所有翻译记录将被删除。")
            }
        }
    }
}
#endif

// MARK: - 可点词高亮文本视图

private struct TappableWordTextView: UIViewRepresentable {
    let text: String
    let fontFamily: ReaderFontFamily
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let themeRaw: String
    let textColor: UIColor
    let highlightedRange: NSRange?
    let highlightColor: UIColor
    let onTapWord: (String, NSRange) -> Void

    struct Signature: Equatable {
        let text: String
        let fontFamilyRaw: String
        let fontSize: CGFloat
        let lineSpacing: CGFloat
        let themeRaw: String
        let highlightLocation: Int
        let highlightLength: Int
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapWord: onTapWord)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tv.addGestureRecognizer(tap)
        context.coordinator.textView = tv
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.textView = uiView
        context.coordinator.onTapWord = onTapWord

        let sig = Signature(
            text: text,
            fontFamilyRaw: fontFamily.rawValue,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            themeRaw: themeRaw,
            highlightLocation: highlightedRange?.location ?? -1,
            highlightLength: highlightedRange?.length ?? 0
        )
        guard context.coordinator.lastSignature != sig else { return }
        context.coordinator.lastSignature = sig

        let pStyle = NSMutableParagraphStyle()
        pStyle.lineSpacing = lineSpacing
        let attr = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: fontFamily.uiFont(size: fontSize, weight: .regular),
                .foregroundColor: textColor,
                .paragraphStyle: pStyle
            ]
        )
        if let hr = highlightedRange,
           hr.location != NSNotFound,
           hr.location >= 0,
           hr.location + hr.length <= attr.length {
            attr.addAttribute(.backgroundColor, value: highlightColor, range: hr)
        }
        uiView.attributedText = attr
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let targetWidth = proposal.width ?? UIScreen.main.bounds.width
        if abs(uiView.textContainer.size.width - targetWidth) > 0.5 {
            uiView.textContainer.size = CGSize(width: targetWidth, height: .greatestFiniteMagnitude)
        }
        uiView.layoutManager.ensureLayout(for: uiView.textContainer)
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: ceil(fitted.height))
    }

    final class Coordinator: NSObject {
        weak var textView: UITextView?
        var onTapWord: (String, NSRange) -> Void
        var lastSignature: Signature?

        init(onTapWord: @escaping (String, NSRange) -> Void) {
            self.onTapWord = onTapWord
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let tv = textView else { return }
            let nsText = (tv.text ?? "") as NSString
            guard nsText.length > 0 else { return }

            var pt = gesture.location(in: tv)
            pt.x -= tv.textContainerInset.left
            pt.y -= tv.textContainerInset.top
            tv.layoutManager.ensureLayout(for: tv.textContainer)

            var fraction: CGFloat = 0
            let charIdx = tv.layoutManager.characterIndex(
                for: pt,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: &fraction
            )
            guard charIdx >= 0 && charIdx < nsText.length else { return }

            let glyphIdx = tv.layoutManager.glyphIndexForCharacter(at: charIdx)
            let glyphRect = tv.layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIdx, length: 1),
                in: tv.textContainer
            )
            guard glyphRect.insetBy(dx: -6, dy: -6).contains(pt) else { return }

            guard let tokenRange = englishWordRange(in: nsText, around: charIdx) else { return }
            let word = nsText.substring(with: tokenRange)
            onTapWord(word, tokenRange)
        }

        private func isAsciiLetter(_ code: unichar) -> Bool {
            (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
        }

        private func isJoiner(_ code: unichar) -> Bool {
            code == 39 || code == 8217 || code == 45
        }

        private func englishWordRange(in nsText: NSString, around index: Int) -> NSRange? {
            let len = nsText.length
            var anchor = index
            if !isAsciiLetter(nsText.character(at: anchor)) {
                if anchor > 0 && isAsciiLetter(nsText.character(at: anchor - 1)) {
                    anchor -= 1
                } else if anchor + 1 < len && isAsciiLetter(nsText.character(at: anchor + 1)) {
                    anchor += 1
                } else {
                    return nil
                }
            }

            var start = anchor
            while start > 0 {
                let prev = nsText.character(at: start - 1)
                if isAsciiLetter(prev) {
                    start -= 1
                } else if isJoiner(prev) && start - 2 >= 0 && isAsciiLetter(nsText.character(at: start - 2)) {
                    start -= 1
                } else {
                    break
                }
            }

            var end = anchor + 1
            while end < len {
                let cur = nsText.character(at: end)
                if isAsciiLetter(cur) {
                    end += 1
                } else if isJoiner(cur) && end + 1 < len && isAsciiLetter(nsText.character(at: end + 1)) {
                    end += 1
                } else {
                    break
                }
            }

            while start < end && !isAsciiLetter(nsText.character(at: start)) {
                start += 1
            }
            while end > start && !isAsciiLetter(nsText.character(at: end - 1)) {
                end -= 1
            }

            guard end > start else { return nil }
            return NSRange(location: start, length: end - start)
        }
    }
}
