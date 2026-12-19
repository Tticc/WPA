func expectEqual(_ actual: String, _ expected: String, _ label: String) {
    if actual != expected {
        fatalError("FAIL [\(label)]: expected '\(expected)', got '\(actual)'")
    }
}

func testSameUtteranceRefinementAndPunctuation() {
    var acc = AgentVoiceTranscriptAccumulator()
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: "今天下午",
            isFinal: false,
            firstSegmentTimestamp: 0.2,
            lastSegmentTimestamp: 0.8
        )),
        "今天下午",
        "step1"
    )
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: "今天下午我要",
            isFinal: false,
            firstSegmentTimestamp: 0.2,
            lastSegmentTimestamp: 1.5
        )),
        "今天下午我要",
        "step2"
    )
    // 同音字修正 + 加标点，不应重复拼接
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: "今天下午，我们要开会。",
            isFinal: true,
            firstSegmentTimestamp: 0.2,
            lastSegmentTimestamp: 2.6
        )),
        "今天下午，我们要开会。",
        "step3_final"
    )
}

func testTwentySecondPauseResetVariants() {
    let first = "今天下午我要安排一个会议，大概需要讨论三个需求点"
    let second = "从8:30开始，下一次是多少点？是多少点开始吧。"
    let expected = first + second

    // (a) 时间戳明显后跃
    do {
        var acc = AgentVoiceTranscriptAccumulator()
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: first,
            isFinal: false,
            firstSegmentTimestamp: 0.3,
            lastSegmentTimestamp: 14.5,
            speechStartTimestamp: 0.3
        ))
        let merged = acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: second,
            isFinal: false,
            firstSegmentTimestamp: 15.2,
            lastSegmentTimestamp: 19.8,
            speechStartTimestamp: 15.2
        ))
        expectEqual(merged, expected, "reset_timestamp_jump")
    }

    // (b) 时间戳大幅回退归零
    do {
        var acc = AgentVoiceTranscriptAccumulator()
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: first,
            isFinal: false,
            firstSegmentTimestamp: 6.0,
            lastSegmentTimestamp: 14.8,
            speechStartTimestamp: 6.0
        ))
        let merged = acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: second,
            isFinal: false,
            firstSegmentTimestamp: 0.1,
            lastSegmentTimestamp: 4.5,
            speechStartTimestamp: 0.1
        ))
        expectEqual(merged, expected, "reset_timestamp_rewind")
    }

    // (c) 无时间戳文本骤缩（先吐出短词再拉长）
    do {
        var acc = AgentVoiceTranscriptAccumulator()
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: first, isFinal: false))
        let mid = acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "从8", isFinal: false))
        expectEqual(mid, first + "从8", "reset_shrink_mid")
        let end = acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: second, isFinal: true))
        expectEqual(end, expected, "reset_shrink_end")
    }

    // (d) 无时间戳前缀完全断裂的新句子替换
    do {
        var acc = AgentVoiceTranscriptAccumulator()
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: first, isFinal: false))
        let merged = acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: second, isFinal: false))
        expectEqual(merged, expected, "reset_prefix_break")
    }
}

func testEmptyAndWhitespaceCallbacksNeverErase() {
    var acc = AgentVoiceTranscriptAccumulator()
    acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "第一句话已经上屏", isFinal: false))
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "", isFinal: false)),
        "第一句话已经上屏",
        "empty_partial"
    )
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "   \n\t ", isFinal: false)),
        "第一句话已经上屏",
        "whitespace_partial"
    )
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "", isFinal: true)),
        "第一句话已经上屏",
        "empty_final_commits"
    )
    expectEqual(acc.committedSegments.count, 1, "committed_count_placeholder")
}

func testDuplicateFinalizedCallbackDoesNotDoubleAppend() {
    var acc = AgentVoiceTranscriptAccumulator()
    acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
        transcript: "帮我查一下明天天气",
        isFinal: true,
        firstSegmentTimestamp: 0.1,
        lastSegmentTimestamp: 2.0
    ))
    // 紧跟一条补标点重复回调
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: "帮我查一下明天天气。",
            isFinal: false,
            firstSegmentTimestamp: 0.1,
            lastSegmentTimestamp: 2.0
        )),
        "帮我查一下明天天气。",
        "dedup_punctuation"
    )
    // 再紧跟一条扩展回调
    expectEqual(
        acc.ingestLegacy(AgentVoiceRecognitionSnapshot(
            transcript: "帮我查一下明天天气，顺便提醒我。",
            isFinal: true,
            firstSegmentTimestamp: 0.1,
            lastSegmentTimestamp: 3.5
        )),
        "帮我查一下明天天气，顺便提醒我。",
        "dedup_extension"
    )
}

func testDraftPrefixWithChineseAndEnglishSegments() {
    var acc = AgentVoiceTranscriptAccumulator()
    acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "今天下午要开会", isFinal: true))
    acc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "记得带上报告", isFinal: false))
    expectEqual(
        acc.fullText(prefix: "备注："),
        "备注：今天下午要开会记得带上报告",
        "zh_prefix"
    )

    var enAcc = AgentVoiceTranscriptAccumulator()
    enAcc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "check", isFinal: true))
    enAcc.ingestLegacy(AgentVoiceRecognitionSnapshot(transcript: "schedule", isFinal: true))
    expectEqual(
        enAcc.fullText(prefix: "please"),
        "please check schedule",
        "en_prefix"
    )
}

func testModernEngineFinalAndVolatileInterleaving() {
    var acc = AgentVoiceTranscriptAccumulator()
    expectEqual(acc.ingestModern(text: "第一", isFinal: false), "第一", "m1_v1")
    expectEqual(acc.ingestModern(text: "第一句", isFinal: false), "第一句", "m1_v2")
    expectEqual(acc.ingestModern(text: "", isFinal: false), "第一句", "m1_empty_volatile")
    expectEqual(acc.ingestModern(text: "第一句话。", isFinal: true), "第一句话。", "m1_final")
    expectEqual(acc.ingestModern(text: "第二", isFinal: false), "第一句话。第二", "m2_v1")
    expectEqual(acc.ingestModern(text: "第二句话，", isFinal: true), "第一句话。第二句话，", "m2_final")
    expectEqual(acc.ingestModern(text: "第三句正在说", isFinal: false), "第一句话。第二句话，第三句正在说", "m3_v1")
    expectEqual(acc.ingestModern(text: "", isFinal: true), "第一句话。第二句话，第三句正在说", "m3_empty_final_keeps_active")
    expectEqual(acc.ingestModern(text: "第一句话。", isFinal: true), "第一句话。第二句话，第三句正在说第一句话。", "m4_new_final")
}

func testModernEngineAdjacentDedup() {
    var acc = AgentVoiceTranscriptAccumulator()
    expectEqual(acc.ingestModern(text: "从8:30开始", isFinal: true), "从8:30开始", "md_1")
    expectEqual(acc.ingestModern(text: "从8:30开始，下一次是多少点？", isFinal: true), "从8:30开始，下一次是多少点？", "md_2")
}

func expectEqual(_ actual: Int, _ expected: Int, _ label: String) {
    if actual != expected {
        fatalError("FAIL [\(label)]: expected \(expected), got \(actual)")
    }
}

testSameUtteranceRefinementAndPunctuation()
testTwentySecondPauseResetVariants()
testEmptyAndWhitespaceCallbacksNeverErase()
testDuplicateFinalizedCallbackDoesNotDoubleAppend()
testDraftPrefixWithChineseAndEnglishSegments()
testModernEngineFinalAndVolatileInterleaving()
testModernEngineAdjacentDedup()
print("VOICE_ACCUMULATOR_TESTS_OK")
