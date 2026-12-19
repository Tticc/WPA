import Foundation

enum AgentVoiceTranscriptComposer {
    /// 将本次听写结果安全拼接到原有输入框文本之后，保留原有草稿内容。
    static func merge(prefix: String, transcript: String) -> String {
        let spoken = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return spoken }

        if let last = prefix.last,
           let first = spoken.first,
           !last.isWhitespace,
           !last.isNewline,
           last.isASCII,
           first.isASCII,
           (last.isLetter || last.isNumber),
           (first.isLetter || first.isNumber) {
            return prefix + " " + spoken
        }
        return prefix + spoken
    }
}

struct AgentVoiceRecognitionSnapshot: Sendable {
    let transcript: String
    let isFinal: Bool
    let firstSegmentTimestamp: TimeInterval?
    let lastSegmentTimestamp: TimeInterval?
    let firstSegmentConfidence: Float?
    let speechStartTimestamp: TimeInterval?

    init(
        transcript: String,
        isFinal: Bool,
        firstSegmentTimestamp: TimeInterval? = nil,
        lastSegmentTimestamp: TimeInterval? = nil,
        firstSegmentConfidence: Float? = nil,
        speechStartTimestamp: TimeInterval? = nil
    ) {
        self.transcript = transcript
        self.isFinal = isFinal
        self.firstSegmentTimestamp = firstSegmentTimestamp
        self.lastSegmentTimestamp = lastSegmentTimestamp
        self.firstSegmentConfidence = firstSegmentConfidence
        self.speechStartTimestamp = speechStartTimestamp
    }
}

struct AgentVoiceTranscriptAccumulator: Sendable {
    private(set) var committedSegments: [String] = []
    private(set) var activeSegment: String = ""

    private var activeStartTimestamp: TimeInterval?
    private var activeLastTimestamp: TimeInterval?
    private var lastCommittedNormalized: String = ""

    var combinedTranscript: String {
        var result = ""
        for segment in committedSegments {
            result = AgentVoiceTranscriptComposer.merge(prefix: result, transcript: segment)
        }
        if !activeSegment.isEmpty {
            result = AgentVoiceTranscriptComposer.merge(prefix: result, transcript: activeSegment)
        }
        return result
    }

    func fullText(prefix: String) -> String {
        AgentVoiceTranscriptComposer.merge(prefix: prefix, transcript: combinedTranscript)
    }

    mutating func reset() {
        committedSegments.removeAll()
        activeSegment = ""
        activeStartTimestamp = nil
        activeLastTimestamp = nil
        lastCommittedNormalized = ""
    }

    /// 方案 1：加固 SFSpeechRecognizer 回调累积，拦截空串覆盖并在分句重置时固化前序段落。
    @discardableResult
    mutating func ingestLegacy(_ snapshot: AgentVoiceRecognitionSnapshot) -> String {
        let trimmed = snapshot.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if snapshot.isFinal {
                commitActiveSegment()
            }
            return combinedTranscript
        }

        let newNorm = Self.normalizedCore(trimmed)

        if activeSegment.isEmpty, !committedSegments.isEmpty {
            if !newNorm.isEmpty,
               (newNorm == lastCommittedNormalized
                || (!lastCommittedNormalized.isEmpty && newNorm.hasPrefix(lastCommittedNormalized))) {
                committedSegments[committedSegments.count - 1] = trimmed
                lastCommittedNormalized = newNorm
                return combinedTranscript
            }
        }

        let startTS = snapshot.speechStartTimestamp ?? snapshot.firstSegmentTimestamp

        if !activeSegment.isEmpty {
            let activeNorm = Self.normalizedCore(activeSegment)
            if shouldCommitBeforeApplying(
                activeNorm: activeNorm,
                newNorm: newNorm,
                startTS: startTS
            ) {
                commitActiveSegment()
            }
        }

        activeSegment = trimmed
        if let startTS {
            if let existingStart = activeStartTimestamp {
                activeStartTimestamp = min(existingStart, startTS)
            } else {
                activeStartTimestamp = startTS
            }
        }
        if let lastTS = snapshot.lastSegmentTimestamp {
            if let existingLast = activeLastTimestamp {
                activeLastTimestamp = max(existingLast, lastTS)
            } else {
                activeLastTimestamp = lastTS
            }
        }

        if snapshot.isFinal {
            commitActiveSegment()
        }

        return combinedTranscript
    }

    /// 方案 2：接入 SpeechAnalyzer / SpeechTranscriber 原生 final + volatile 流式结果。
    @discardableResult
    mutating func ingestModern(text: String, isFinal: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if isFinal {
            if !trimmed.isEmpty {
                let newNorm = Self.normalizedCore(trimmed)
                if !committedSegments.isEmpty,
                   !newNorm.isEmpty,
                   !lastCommittedNormalized.isEmpty,
                   (newNorm == lastCommittedNormalized || newNorm.hasPrefix(lastCommittedNormalized)) {
                    committedSegments[committedSegments.count - 1] = trimmed
                    lastCommittedNormalized = newNorm
                } else {
                    committedSegments.append(trimmed)
                    lastCommittedNormalized = newNorm
                }
                activeSegment = ""
                activeStartTimestamp = nil
                activeLastTimestamp = nil
            } else if !activeSegment.isEmpty {
                commitActiveSegment()
            }
            return combinedTranscript
        }

        if !trimmed.isEmpty {
            activeSegment = trimmed
        }
        return combinedTranscript
    }

    // MARK: - 内部判定与固化

    private mutating func commitActiveSegment() {
        let trimmed = activeSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activeSegment = ""
            activeStartTimestamp = nil
            activeLastTimestamp = nil
            return
        }

        let norm = Self.normalizedCore(trimmed)
        if !committedSegments.isEmpty,
           !norm.isEmpty,
           !lastCommittedNormalized.isEmpty,
           (norm == lastCommittedNormalized || norm.hasPrefix(lastCommittedNormalized)) {
            committedSegments[committedSegments.count - 1] = trimmed
            lastCommittedNormalized = norm
        } else {
            committedSegments.append(trimmed)
            lastCommittedNormalized = norm
        }

        activeSegment = ""
        activeStartTimestamp = nil
        activeLastTimestamp = nil
    }

    private func shouldCommitBeforeApplying(
        activeNorm: String,
        newNorm: String,
        startTS: TimeInterval?
    ) -> Bool {
        if activeNorm.isEmpty || newNorm.isEmpty {
            return false
        }
        if newNorm.hasPrefix(activeNorm) {
            return false
        }

        let prefixMatches = Self.commonPrefixCount(activeNorm, newNorm)

        // 条件 A：分段起始时间戳明显后跃
        if let prevStart = activeStartTimestamp, let s = startTS, s > prevStart + 0.6 {
            let lowPrefixMatch = prefixMatches < min(3, activeNorm.count)
            let jumpsPastLast = activeLastTimestamp.map { s >= $0 - 0.15 } ?? false
            if lowPrefixMatch || jumpsPastLast {
                return true
            }
        }

        // 条件 B：分段起始时间戳大幅回退归零（引擎重置时间轴）
        if let prevStart = activeStartTimestamp, let s = startTS, prevStart >= 1.5, s < prevStart - 1.0 {
            if prefixMatches < min(3, activeNorm.count) {
                return true
            }
        }

        // 条件 C：文本长度骤缩（非同句前缀缩短）
        if activeNorm.count >= 4,
           newNorm.count <= activeNorm.count / 2,
           (activeNorm.count - newNorm.count) >= 4,
           !activeNorm.hasPrefix(newNorm) {
            return true
        }

        // 条件 D：前缀完全断裂且无互含关键子串的新句子替换
        if activeNorm.count >= 6,
           newNorm.count >= 4,
           prefixMatches == 0 {
            let activeHead = String(activeNorm.prefix(4))
            let newHead = String(newNorm.prefix(4))
            if !newNorm.contains(activeHead) && !activeNorm.contains(newHead) {
                return true
            }
        }

        return false
    }

    static func normalizedCore(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar) {
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    static func commonPrefixCount(_ a: String, _ b: String) -> Int {
        var count = 0
        var ia = a.startIndex
        var ib = b.startIndex
        while ia < a.endIndex, ib < b.endIndex, a[ia] == b[ib] {
            count += 1
            ia = a.index(after: ia)
            ib = b.index(after: ib)
        }
        return count
    }
}
