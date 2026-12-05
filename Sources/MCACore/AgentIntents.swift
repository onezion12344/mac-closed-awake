import Foundation

/// One agent-declared budget, written by the MCP server (or by hand) for the
/// app's next agent tick. A declaration is advisory except for `mode`: the app
/// can set a QoS bias, not a CPU quota, and `maxConcurrent` is a number the
/// harness promises to respect, not one macOS can enforce.
public struct AgentIntent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var harness: String?
    public var project: String?
    public var rootPid: pid_t?
    public var mode: RuleMode
    /// Advisory only. `nil` means the harness did not declare a worker count.
    public var maxConcurrent: Int?
    public var ttlSeconds: Int
    public var reason: String?
    /// Unix seconds. Kept as an integer so the MCP writer and the app never
    /// disagree about time-zone formatting.
    public var createdAt: Int64

    public var expiresAt: Int64 { createdAt + Int64(ttlSeconds) }

    public init(
        id: String,
        harness: String? = nil,
        project: String? = nil,
        rootPid: pid_t? = nil,
        mode: RuleMode,
        maxConcurrent: Int? = nil,
        ttlSeconds: Int,
        reason: String? = nil,
        createdAt: Int64
    ) {
        self.id = id
        self.harness = harness
        self.project = project
        self.rootPid = rootPid
        self.mode = mode
        self.maxConcurrent = maxConcurrent
        self.ttlSeconds = ttlSeconds
        self.reason = reason
        self.createdAt = createdAt
    }

    public func isExpired(now: Int64) -> Bool {
        expiresAt <= now
    }

    public func remainingSeconds(now: Date = Date()) -> Int {
        max(0, Int(expiresAt - Int64(now.timeIntervalSince1970)))
    }

    public var targetSummary: String {
        if let project, !project.isEmpty { return AgentProjectPath.name(for: project) }
        if let harness, !harness.isEmpty {
            return AgentHarness(rawValue: harness)?.displayName ?? harness
        }
        if let rootPid { return "pid \(rootPid)" }
        return "—"
    }
}

/// Defensive reader for `agent-intents.json`. The file is written by another
/// process (the MCP server), so a malformed entry is dropped individually
/// rather than making the whole file unusable. `createdAt` is required: the
/// file's own mtime would make every intent expire together whenever another
/// agent added one.
public enum AgentIntentDocument {
    public static let minTTL: Int = 60
    public static let maxTTL: Int = 604_800
    public static let maxIntents: Int = 64

    public static func load(from url: URL, now: Date = Date()) -> [AgentIntent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return decode(data, now: Int64(now.timeIntervalSince1970))
    }

    public static func decode(_ data: Data, now: Int64) -> [AgentIntent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        let rawIntents: [Any]
        if let object = root as? [String: Any],
           let intents = object["intents"] as? [Any] {
            rawIntents = intents
        } else if let intents = root as? [Any] {
            rawIntents = intents
        } else {
            return []
        }

        var byID: [String: AgentIntent] = [:]
        for raw in rawIntents {
            guard let object = raw as? [String: Any],
                  let intent = parse(object),
                  !intent.isExpired(now: now)
            else { continue }
            // Last declaration with the same id wins; the writer replaces by
            // id, so a duplicate here is a hand-edited file.
            byID[intent.id] = intent
        }
        return byID.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
    }

    private static func parse(_ object: [String: Any]) -> AgentIntent? {
        guard let id = (object["id"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !id.isEmpty,
            id.count <= 80
        else { return nil }

        guard let modeText = object["mode"] as? String,
              let mode = RuleMode(rawValue: modeText.lowercased()),
              mode == .eco || mode == .full
        else { return nil }

        let ttl = integer(object["ttlSeconds"]) ?? -1
        guard ttl >= minTTL, ttl <= maxTTL else { return nil }
        guard let createdAt = epoch(object["createdAt"]) else { return nil }

        var harness: String?
        if let raw = object["harness"] as? String, !raw.isEmpty {
            let name = raw.lowercased()
            guard let parsed = AgentHarness(rawValue: name), parsed != .unknown else {
                return nil
            }
            harness = name
        }

        var project: String?
        if let raw = object["project"] as? String, !raw.isEmpty {
            let canonical = AgentProjectPath.canonical(raw)
            guard !canonical.isEmpty else { return nil }
            project = canonical
        }

        var rootPid: pid_t?
        if let number = integer(object["rootPid"]) {
            guard number > 1, number <= Int(Int32.max) else { return nil }
            rootPid = pid_t(number)
        }

        // At least one target. An intent with none cannot match anything and
        // would only make the UI look like it did something.
        guard project != nil || harness != nil || rootPid != nil else { return nil }

        var maxConcurrent: Int?
        if let number = integer(object["maxConcurrent"]), number > 0 {
            maxConcurrent = min(number, 64)
        }

        let reason = (object["reason"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(200)

        return AgentIntent(
            id: id,
            harness: harness,
            project: project,
            rootPid: rootPid,
            mode: mode,
            maxConcurrent: maxConcurrent,
            ttlSeconds: ttl,
            reason: reason.map(String.init),
            createdAt: createdAt
        )
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let text = value as? String, let number = Int(text) {
            return number
        }
        return nil
    }

    /// Accepts Unix seconds (number), Unix milliseconds (a large number), or
    /// an ISO-8601 string. The MCP writer uses seconds; the string form keeps
    /// a hand-written intent readable.
    private static func epoch(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            let raw = number.int64Value
            guard raw > 0 else { return nil }
            return raw > 10_000_000_000 ? raw / 1000 : raw
        }
        if let text = value as? String {
            if let raw = Int64(text), raw > 0 {
                return raw > 10_000_000_000 ? raw / 1000 : raw
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) {
                return Int64(date.timeIntervalSince1970)
            }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) {
                return Int64(date.timeIntervalSince1970)
            }
        }
        return nil
    }
}
