import Foundation

/// The three ways Workload can order its one table. Kept in MCACore so the
/// ordering rules are testable without a SwiftUI view.
public enum WorkloadSort: String, CaseIterable, Sendable {
    case ram
    case cpu
    case eco

    public var title: String {
        switch self {
        case .ram: return "By RAM"
        case .cpu: return "By CPU"
        case .eco: return "By Eco"
        }
    }
}

public enum WorkloadOrdering {
    /// Auto first, then Eco, then Full, then no rule. This is the order the
    /// owner asked for: the most interesting scheduler state at the top, the
    /// unconfigured default at the bottom.
    public static func ruleRank(_ rule: RuleMode?) -> Int {
        switch rule {
        case .auto: return 0
        case .eco: return 1
        case .full: return 2
        case .boost: return 3
        case nil: return 4
        }
    }

    /// Generic over the row type so the view can sort its private `Row`
    /// without exporting it. Missing samples (a configured app that is not
    /// running) sort last in both numeric modes.
    public static func sorted<T>(
        _ items: [T],
        by sort: WorkloadSort,
        name: (T) -> String,
        memoryMB: (T) -> Int?,
        cpu: (T) -> Double?,
        rule: (T) -> RuleMode?
    ) -> [T] {
        items.sorted { lhs, rhs in
            switch sort {
            case .ram:
                let left = memoryMB(lhs) ?? -1
                let right = memoryMB(rhs) ?? -1
                if left != right { return left > right }
            case .cpu:
                let left = cpu(lhs) ?? -1
                let right = cpu(rhs) ?? -1
                if left != right { return left > right }
            case .eco:
                let left = ruleRank(rule(lhs))
                let right = ruleRank(rule(rhs))
                if left != right { return left < right }
                // Inside a rule group the biggest memory user is the one the
                // owner is most likely looking for.
                let leftMemory = memoryMB(lhs) ?? -1
                let rightMemory = memoryMB(rhs) ?? -1
                if leftMemory != rightMemory { return leftMemory > rightMemory }
            }
            return name(lhs).localizedStandardCompare(name(rhs)) == .orderedAscending
        }
    }
}
