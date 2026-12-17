import SwiftUI

struct VocabView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var localStore: LocalStore
    @EnvironmentObject private var speech: SpeechManager
    @EnvironmentObject private var notifier: NotificationManager

    private let pageSize: Int = 20

    @State private var words: [VocabWord] = []
    @State private var cachedWords: [VocabWord] = []
    @State private var stats: VocabStats?
    @State private var expandedWordId: Int?
    @State private var searchText: String = ""
    @State private var lastSearchText: String = ""
    @State private var filterMode: String = "all"
    @State private var lastFilterMode: String = "all"
    @State private var currentPage: Int = 1
    @State private var totalPages: Int = 1
    @State private var totalItems: Int = 0
    @State private var isOfflineFallback: Bool = false
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var isLoading: Bool = false
    @State private var statusText: String = ""

    private var offlineFilteredWords: [VocabWord] {
        var list = cachedWords
        if filterMode == "unmastered" {
            list = list.filter { !$0.isMastered }
        } else if filterMode == "mastered" {
            list = list.filter { $0.isMastered }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.word.localizedCaseInsensitiveContains(q) ||
                $0.summary.localizedCaseInsensitiveContains(q)
            }
        }
        return list
    }

    private var effectiveTotalCount: Int {
        isOfflineFallback ? offlineFilteredWords.count : totalItems
    }

    private var effectiveTotalPages: Int {
        if isOfflineFallback {
            return max(1, (offlineFilteredWords.count + pageSize - 1) / pageSize)
        }
        return max(1, totalPages)
    }

    private var safeCurrentPage: Int {
        min(max(1, currentPage), effectiveTotalPages)
    }

    private var displayedWords: [VocabWord] {
        if !isOfflineFallback {
            return words
        }
        let list = offlineFilteredWords
        guard !list.isEmpty else { return [] }
        let start = (safeCurrentPage - 1) * pageSize
        guard start < list.count else { return [] }
        let end = min(start + pageSize, list.count)
        return Array(list[start..<end])
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if let stats {
                        Section {
                            HStack {
                                statBadge(title: "总词库", value: "\(stats.totalWords)")
                                Spacer()
                                statBadge(title: "已学习", value: "\(stats.learnedCount)")
                                Spacer()
                                statBadge(title: "已掌握", value: "\(stats.masteredCount)")
                                Spacer()
                                statBadge(title: "未学", value: "\(stats.unlearnedCount)")
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(AppTheme.cardBackground)
                    }

                    if !statusText.isEmpty {
                        Section {
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        .listRowBackground(AppTheme.cardBackground)
                    }

                    Section {
                        Picker("筛选", selection: $filterMode) {
                            Text("全部").tag("all")
                            Text("待复习").tag("unmastered")
                            Text("已掌握").tag("mastered")
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .id("vocab-list-top")

                        if displayedWords.isEmpty && !isLoading {
                            Text("暂无匹配的单词")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(displayedWords) { item in
                                wordAccordionRow(item)
                                    .id(item.id)
                            }
                        }

                        if effectiveTotalPages > 1 {
                            paginationBar(scrollProxy: proxy)
                        }
                    } header: {
                        Text("已学词本 (\(effectiveTotalCount)) · 第 \(safeCurrentPage)/\(effectiveTotalPages) 页 · 点击单词展开详情")
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background { SeaSaltBackgroundView() }
                .navigationTitle("四六级·托福词本")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $searchText, prompt: "搜索单词或释义")
                .refreshable {
                    await refreshVocab(page: safeCurrentPage, scrollProxy: proxy)
                }
                .onChange(of: filterMode) { _, newValue in
                    guard newValue != lastFilterMode else { return }
                    lastFilterMode = newValue
                    expandedWordId = nil
                    currentPage = 1
                    if !isOfflineFallback {
                        Task { await refreshVocab(page: 1, scrollProxy: proxy) }
                    }
                }
                .onChange(of: searchText) { _, newValue in
                    guard newValue != lastSearchText else { return }
                    lastSearchText = newValue
                    expandedWordId = nil
                    currentPage = 1
                    guard !isOfflineFallback else { return }
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        await refreshVocab(page: 1, scrollProxy: proxy)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task {
                                if let drawn = await drawWord() {
                                    expandedWordId = drawn.id
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        proxy.scrollTo(drawn.id, anchor: .top)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if isLoading {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.positiveText)
                                }
                                Text("抽新词")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 4)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .disabled(isLoading)
                    }
                }
                .onChange(of: notifier.pendingOpenWordId) { _, wordId in
                    guard wordId != nil else { return }
                    Task {
                        await openPendingWordIfNeeded(scrollProxy: proxy)
                    }
                }
                .onChange(of: notifier.pendingOpenWordSeq) { _, seq in
                    guard seq != nil else { return }
                    Task {
                        await openPendingWordIfNeeded(scrollProxy: proxy)
                    }
                }
                .task {
                    if cachedWords.isEmpty {
                        let cached = localStore.loadVocabCache()
                        if !cached.isEmpty {
                            cachedWords = cached
                            isOfflineFallback = true
                        }
                    }
                    await refreshVocab(page: 1, scrollProxy: proxy)
                    await openPendingWordIfNeeded(scrollProxy: proxy)
                }
            }
        }
    }

    @ViewBuilder
    private func statBadge(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func wordAccordionRow(_ item: VocabWord) -> some View {
        let isExpanded = (expandedWordId == item.id)

        VStack(alignment: .leading, spacing: 10) {
            // 固定头部布局：展开/收起时不增删头部元素，避免单词位置跳动
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.word)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !item.level.isEmpty {
                            Text(item.level.uppercased())
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(AppTheme.lemonBadgeBackground)
                                .foregroundStyle(AppTheme.badgeText)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .lineLimit(1)
                        }
                    }
                    Text(item.summary)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Image(systemName: item.isMastered ? "checkmark.seal.fill" : "circle")
                    .foregroundStyle(item.isMastered ? AppTheme.toggleTint : AppTheme.secondaryText)

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    expandedWordId = isExpanded ? nil : item.id
                }
            }

            // 就地展开的详情区
            if isExpanded {
                Divider()

                if !item.displayPhonetic.isEmpty {
                    Text(item.displayPhonetic)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !item.meanings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(item.meanings.enumerated()), id: \.offset) { _, m in
                            Text("\(m.pos) \(m.cn)")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                        }
                    }
                } else {
                    Text(item.summary)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }

                if !item.exampleEn.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(item.exampleEn)
                                .font(.footnote.italic())
                                .foregroundStyle(.primary)
                            Spacer()
                            Button {
                                speech.speakEnglish(item.exampleEn)
                            } label: {
                                Image(systemName: "speaker.wave.1")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.primaryText)
                            }
                            .buttonStyle(.borderless)
                        }
                        if !item.exampleZh.isEmpty {
                            Text(item.exampleZh)
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                    .padding(10)
                    .background(AppTheme.unselectedFill)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await toggleMastered(item) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.isMastered ? "arrow.uturn.backward" : "checkmark.circle.fill")
                            Text(item.isMastered ? "取消掌握" : "标记已掌握")
                        }
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(item.isMastered ? AppTheme.secondaryText : AppTheme.primaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(item.isMastered ? AppTheme.unselectedFill : AppTheme.softPillBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(item.isMastered ? Color.clear : AppTheme.softPillBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.borderless)

                    Button {
                        speech.speakEnglish(item.word)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "speaker.wave.2")
                            Text("发音")
                        }
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(AppTheme.unselectedFill)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func paginationBar(scrollProxy: ScrollViewProxy) -> some View {
        HStack(spacing: 12) {
            Button {
                goToPage(safeCurrentPage - 1, scrollProxy: scrollProxy)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("上一页")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(safeCurrentPage <= 1 ? AppTheme.secondaryText : AppTheme.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(AppTheme.unselectedFill)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.borderless)
            .disabled(safeCurrentPage <= 1 || isLoading)

            Spacer()

            Text("第 \(safeCurrentPage) / \(effectiveTotalPages) 页")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(AppTheme.secondaryText)

            Spacer()

            Button {
                goToPage(safeCurrentPage + 1, scrollProxy: scrollProxy)
            } label: {
                HStack(spacing: 4) {
                    Text("下一页")
                    Image(systemName: "chevron.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(safeCurrentPage >= effectiveTotalPages ? AppTheme.secondaryText : AppTheme.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(AppTheme.unselectedFill)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.borderless)
            .disabled(safeCurrentPage >= effectiveTotalPages || isLoading)
        }
        .padding(.vertical, 4)
    }

    private func goToPage(_ targetPage: Int, scrollProxy: ScrollViewProxy) {
        let clamped = min(max(1, targetPage), effectiveTotalPages)
        guard clamped != safeCurrentPage else { return }
        expandedWordId = nil
        currentPage = clamped
        if isOfflineFallback {
            withAnimation {
                scrollProxy.scrollTo("vocab-list-top", anchor: .top)
            }
        } else {
            Task {
                await refreshVocab(page: clamped, scrollProxy: scrollProxy)
                withAnimation {
                    scrollProxy.scrollTo("vocab-list-top", anchor: .top)
                }
            }
        }
    }

    private func applySchedule() async {
        let source = cachedWords.isEmpty ? words : cachedWords
        await notifier.scheduleVocabReminders(
            words: source,
            enabled: settings.vocabNotifyEnabled,
            morningHour: settings.morningHour,
            morningMinute: settings.morningMinute,
            eveningHour: settings.eveningHour,
            eveningMinute: settings.eveningMinute
        )
    }

    private func mergeCache(with pageItems: [VocabWord]) {
        var seen = Set<Int>()
        var merged: [VocabWord] = []
        for item in pageItems + cachedWords {
            if seen.insert(item.id).inserted {
                merged.append(item)
            }
            if merged.count >= 200 {
                break
            }
        }
        cachedWords = merged
        localStore.saveVocabCache(merged)
    }

    private func refreshVocab(page: Int? = nil, scrollProxy: ScrollViewProxy? = nil) async {
        let targetPage = max(1, page ?? currentPage)
        isLoading = true
        defer { isLoading = false }
        do {
            let res = try await APIClient.shared.fetchVocabList(
                baseURL: settings.normalizedBaseURL,
                page: targetPage,
                size: pageSize,
                desc: true,
                query: searchText,
                filter: filterMode
            )
            isOfflineFallback = false
            stats = res.stats
            words = res.listData.items
            totalItems = res.listData.total
            totalPages = max(1, res.listData.totalPages)
            currentPage = min(max(1, res.listData.page), totalPages)
            if currentPage == 1,
               filterMode == "all",
               searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                mergeCache(with: res.listData.items)
            }
            if let openId = notifier.pendingOpenWordId,
               res.listData.items.contains(where: { $0.id == openId }) {
                focusWord(id: openId, scrollProxy: scrollProxy)
            }
            statusText = ""
            if settings.vocabNotifyEnabled {
                await applySchedule()
            }
        } catch {
            isOfflineFallback = true
            if cachedWords.isEmpty {
                statusText = "连接 VPS 词库失败：\(error.localizedDescription)"
            } else {
                statusText = "离线状态 · 已加载本地词库缓存"
            }
        }
    }

    private func openPendingWordIfNeeded(scrollProxy: ScrollViewProxy? = nil) async {
        let targetId = notifier.pendingOpenWordId
        let targetSeq = notifier.pendingOpenWordSeq
        guard targetId != nil || targetSeq != nil else { return }

        func findLocal(in list: [VocabWord]) -> VocabWord? {
            if let targetId, let w = list.first(where: { $0.id == targetId }) {
                return w
            }
            if let targetSeq, let w = list.first(where: { $0.learnSeq == targetSeq }) {
                return w
            }
            return nil
        }

        if let localMatch = findLocal(in: words) ?? findLocal(in: cachedWords) {
            focusWord(id: localMatch.id, scrollProxy: scrollProxy)
            return
        }

        // 若本地尚未包含（如 VPS 刚推送的新词或超出前 1 页的历史复习词），先向 VPS 精准查询并补充
        do {
            let res = try await APIClient.shared.fetchVocabWord(
                baseURL: settings.normalizedBaseURL,
                wordId: targetId,
                seq: targetSeq
            )
            if let fetched = res.word {
                if !words.contains(where: { $0.id == fetched.id }) {
                    words.insert(fetched, at: 0)
                }
                mergeCache(with: [fetched])
                focusWord(id: fetched.id, scrollProxy: scrollProxy)
                return
            }
        } catch {
            // 回退到刷新列表再查找
        }

        await refreshVocab(page: 1, scrollProxy: nil)
        if let afterRefresh = findLocal(in: words) ?? findLocal(in: cachedWords) {
            focusWord(id: afterRefresh.id, scrollProxy: scrollProxy)
        } else {
            notifier.pendingOpenWordId = nil
            notifier.pendingOpenWordSeq = nil
            notifier.pendingReviewMode = false
        }
    }

    private func focusWord(id: Int, scrollProxy: ScrollViewProxy?) {
        lastFilterMode = "all"
        filterMode = "all"
        lastSearchText = ""
        searchText = ""
        currentPage = 1
        if !isOfflineFallback,
           !words.contains(where: { $0.id == id }),
           let cachedMatch = cachedWords.first(where: { $0.id == id }) {
            words.insert(cachedMatch, at: 0)
        }
        expandedWordId = id
        if notifier.pendingReviewMode,
           let matched = (words + cachedWords).first(where: { $0.id == id }) {
            statusText = "复习打卡：\(matched.word)"
        }
        notifier.pendingOpenWordId = nil
        notifier.pendingOpenWordSeq = nil
        notifier.pendingReviewMode = false
        if let proxy = scrollProxy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private func drawWord() async -> VocabWord? {
        isLoading = true
        defer { isLoading = false }
        do {
            let wasDefaultPage1 = !isOfflineFallback &&
                currentPage == 1 &&
                filterMode == "all" &&
                searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let res = try await APIClient.shared.drawNewWord(baseURL: settings.normalizedBaseURL)
            if let s = res.stats { stats = s }
            if let w = res.word {
                isOfflineFallback = false
                lastFilterMode = "all"
                filterMode = "all"
                lastSearchText = ""
                searchText = ""
                currentPage = 1
                mergeCache(with: [w])
                if wasDefaultPage1 {
                    if !words.contains(where: { $0.id == w.id }) {
                        words.insert(w, at: 0)
                        if words.count > pageSize {
                            words = Array(words.prefix(pageSize))
                        }
                        totalItems += 1
                        totalPages = max(1, (totalItems + pageSize - 1) / pageSize)
                    }
                } else {
                    await refreshVocab(page: 1)
                    if !words.contains(where: { $0.id == w.id }) {
                        words.insert(w, at: 0)
                    }
                }
                return w
            }
        } catch {
            statusText = "抽词失败：\(error.localizedDescription)"
        }
        return nil
    }

    private func toggleMastered(_ w: VocabWord) async {
        do {
            let res = try await APIClient.shared.setWordMastered(
                baseURL: settings.normalizedBaseURL,
                wordId: w.id,
                mastered: !w.isMastered
            )
            if let s = res.stats { stats = s }
            if let updated = res.word {
                if let idx = words.firstIndex(where: { $0.id == updated.id }) {
                    words[idx] = updated
                }
                if let cIdx = cachedWords.firstIndex(where: { $0.id == updated.id }) {
                    cachedWords[cIdx] = updated
                    localStore.saveVocabCache(cachedWords)
                }
            }
        } catch {
            statusText = "更新状态失败：\(error.localizedDescription)"
        }
    }
}
