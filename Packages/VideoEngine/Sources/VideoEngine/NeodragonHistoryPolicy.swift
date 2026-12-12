/// Internal conditioning experiment for controlled Cloud comparisons.
/// The full output trajectory and continuous decoder are independent of this
/// selection. Bounded history is not an accepted quality improvement.
enum NeodragonHistoryPolicy: String, Sendable, Equatable {
    case fullHistory = "full-history-v1"
    case anchoredRecentSix = "anchored-recent6-v1"

    func historyIndices(count: Int) -> [Int] {
        precondition(count >= 0)
        guard self == .anchoredRecentSix, count > 6 else { return Array(0..<count) }
        // Retain the original image at temporal position zero. The five most
        // recent generated units occupy positions one through five; the current
        // noisy unit becomes position six in the existing attention layout.
        return [0] + Array((count - 5)..<count)
    }
}
