import Foundation

/// 同一压缩操作的分块、归并、参数降级、重试和备用模型共享额度。
actor AgentSummaryBudget {
    static let limit = 12
    private(set) var count = 0

    func claim() throws {
        try Task.checkCancellation()
        guard count < Self.limit else { throw AgentSummaryError.exhausted }
        count += 1
    }
}

enum AgentSummaryError: LocalizedError {
    case exhausted, invalid, tooLarge, noGain, unsplittable, saveFailed

    var errorDescription: String? {
        switch self {
        case .exhausted: return "已达到 \(AgentSummaryBudget.limit) 次摘要请求上限"
        case .invalid: return "摘要不完整、格式无效或超出摘要预算"
        case .tooLarge: return "固定内容和最近一轮已超过 120K，请缩短输入或新建会话"
        case .noGain: return "压缩后未缩小输入或仍超过 120K"
        case .unsplittable: return "模型窗口过小，无法继续拆分或合并摘要"
        case .saveFailed: return "无法保存摘要，请检查存储空间"
        }
    }
}
