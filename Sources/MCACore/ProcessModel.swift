import Darwin
import Foundation
import IOKit.pwr_mgt

public struct ProcessRecord: Equatable, Sendable {
    public let pid: pid_t
    public let path: String
    public let footprintBytes: UInt64
    public let residentBytes: UInt64
    /// Absolute CPU time in nanoseconds (mach timebase already applied).
    public let cpuTimeNanos: UInt64
    /// BSD status: 2 = SRUN, 4 = SSTOP.
    public let status: Int32
    /// `pti_priority`: 4 under PRIO_DARWIN_BG, ~25-31 normally, -1 unknown.
    public let priority: Int32
    public let startedAt: Date?

    public init(
        pid: pid_t,
        path: String,
        footprintBytes: UInt64,
        residentBytes: UInt64,
        cpuTimeNanos: UInt64,
        status: Int32,
        priority: Int32,
        startedAt: Date?
    ) {
        self.pid = pid
        self.path = path
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
        self.cpuTimeNanos = cpuTimeNanos
        self.status = status
        self.priority = priority
        self.startedAt = startedAt
    }
}

public protocol ProcessListing: Sendable {
    func allPids() -> [pid_t]
    func record(for pid: pid_t) -> ProcessRecord?
    func parent(of pid: pid_t) -> pid_t?
}

/// Direct libproc sampling. No helper binary, no `ps` parse, no `top`.
public struct LibprocProcessListing: ProcessListing {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public init() {}

    public func allPids() -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &buffer,
            Int32(buffer.count * MemoryLayout<pid_t>.size)
        )
        guard bytes > 0 else { return [] }
        let count = Int(bytes) / MemoryLayout<pid_t>.size
        return buffer.prefix(count).filter { $0 > 1 }
    }

    public func record(for pid: pid_t) -> ProcessRecord? {
        guard pid > 1 else { return nil }

        var usage = rusage_info_v4()
        // `proc_pid_rusage`'s header declares `rusage_info_t *buffer`, but the
        // kernel treats the argument as the destination address itself — the
        // same cast Apple's samples use, `(rusage_info_t *)&usage`. Passing the
        // address of a separate pointer variable lets the kernel write 296
        // bytes over the stack and trips the stack canary.
        let usageResult = withUnsafeMutablePointer(to: &usage) { pointer in
            proc_pid_rusage(
                pid,
                RUSAGE_INFO_V4,
                UnsafeMutablePointer<rusage_info_t?>(OpaquePointer(pointer))
            )
        }
        guard usageResult == 0 else { return nil }

        var task = proc_taskinfo()
        let taskResult = proc_pidinfo(
            pid,
            PROC_PIDTASKINFO,
            0,
            &task,
            Int32(MemoryLayout<proc_taskinfo>.size)
        )
        guard taskResult == Int32(MemoryLayout<proc_taskinfo>.size) else { return nil }

        var short = proc_bsdshortinfo()
        let shortResult = proc_pidinfo(
            pid,
            PROC_PIDT_SHORTBSDINFO,
            0,
            &short,
            Int32(MemoryLayout<proc_bsdshortinfo>.size)
        )

        var bsd = proc_bsdinfo()
        let bsdResult = proc_pidinfo(
            pid,
            PROC_PIDTBSDINFO,
            0,
            &bsd,
            Int32(MemoryLayout<proc_bsdinfo>.size)
        )

        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = pathLength > 0 ? String(cString: pathBuffer) : ""

        let timebase = Self.timebase
        let ticks = task.pti_total_user + task.pti_total_system
        let nanos: UInt64
        if timebase.denom == 0 {
            nanos = ticks
        } else {
            nanos = ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
        }

        let startedAt: Date?
        if bsdResult == Int32(MemoryLayout<proc_bsdinfo>.size) {
            startedAt = Date(
                timeIntervalSince1970:
                    TimeInterval(bsd.pbi_start_tvsec) + TimeInterval(bsd.pbi_start_tvusec) / 1_000_000
            )
        } else {
            startedAt = nil
        }

        return ProcessRecord(
            pid: pid,
            path: path,
            footprintBytes: usage.ri_phys_footprint,
            residentBytes: usage.ri_resident_size,
            cpuTimeNanos: nanos,
            status: shortResult == Int32(MemoryLayout<proc_bsdshortinfo>.size)
                ? Int32(short.pbsi_status) : 0,
            priority: task.pti_priority,
            startedAt: startedAt
        )
    }

    public func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}

public struct ProcessLabel: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case app
        case binary = "bin"
    }

    public let name: String
    public let kind: Kind

    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }
}

/// The 1.12 visibility rules: system paths and Apple bundles stay out of the
/// list, and the outermost `.app` wins so an app's helpers become one row.
public enum ProcessFilter {
    public static let hiddenPrefixes = [
        "/System/Library", "/usr/", "/bin/", "/sbin", "/Library/Apple", "/private/",
    ]

    public static let neverNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Dock",
        "Finder", "SystemUIServer", "ControlCenter", "Spotlight",
        "MacClosedAwake", "Electron",
    ]

    public static func label(forPath path: String) -> ProcessLabel? {
        guard path.hasPrefix("/") else { return nil }
        for prefix in hiddenPrefixes where path.hasPrefix(prefix) { return nil }
        if path.contains("/com.apple.") { return nil }

        let components = path.split(separator: "/")
        if let app = components.first(where: { $0.hasSuffix(".app") }) {
            let name = String(app.dropLast(4))
            guard !name.isEmpty, !neverNames.contains(name) else { return nil }
            return ProcessLabel(name: name, kind: .app)
        }
        guard let base = components.last else { return nil }
        let name = String(base)
        guard !name.isEmpty, !neverNames.contains(name) else { return nil }
        return ProcessLabel(name: name, kind: .binary)
    }
}

/// Resolves a process path to the bundle identifier of its outermost `.app`.
/// Display names are not identity: "Docker Desktop" can ship as `Docker`, and
/// iTerm2's bundle is `iTerm`. Rules and the front app are keyed by bundle id,
/// so anything that compares app identity must use this, not `localizedName`.
public struct BundleMetadata: Equatable, Sendable {
    public let identifier: String?
    public let executable: String?

    public init(identifier: String?, executable: String?) {
        self.identifier = identifier
        self.executable = executable
    }
}

public enum BundleIdentity {
    public static func bundlePath(forProcessPath path: String) -> String? {
        let components = path.split(separator: "/")
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else {
            return nil
        }
        return "/" + components[...index].joined(separator: "/")
    }

    public static func metadata(bundlePath: String) -> BundleMetadata {
        let plist = URL(fileURLWithPath: bundlePath)
            .appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(
                  from: data,
                  format: nil
              ) as? [String: Any]
        else { return BundleMetadata(identifier: nil, executable: nil) }
        let identifier = (object["CFBundleIdentifier"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        }
        let executable = (object["CFBundleExecutable"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        }
        return BundleMetadata(identifier: identifier, executable: executable)
    }

    public static func bundleId(bundlePath: String) -> String? {
        metadata(bundlePath: bundlePath).identifier
    }

    public static func bundleId(forProcessPath path: String) -> String? {
        guard let bundlePath = bundlePath(forProcessPath: path) else { return nil }
        return bundleId(bundlePath: bundlePath)
    }
}

public enum SelfProtection {
    /// Our pid plus every ancestor. Freezing the app that can thaw — or the
    /// shell that launched it — is how a machine becomes unrecoverable.
    public static func pids(listing: ProcessListing) -> Set<pid_t> {
        var result: Set<pid_t> = [getpid()]
        var pid = getpid()
        for _ in 0 ..< 24 {
            guard let parent = listing.parent(of: pid), parent > 1, !result.contains(parent) else { break }
            result.insert(parent)
            pid = parent
        }
        return result
    }
}

public struct VMMetrics: Equatable, Sendable {
    public let wiredMB: Int
    public let compressorMB: Int
    public let activeMB: Int
    public let inactiveMB: Int
    public let unusedMB: Int
    public let usedMB: Int
}

public struct SwapMetrics: Equatable, Sendable {
    public let usedMB: Int
    public let totalMB: Int
}

public struct DiskUsage: Equatable, Sendable {
    public let totalGB: Double
    public let freeGB: Double
    public let usedPct: Int
}

public struct SystemMetrics: Equatable, Sendable {
    public let totalRAMMB: Int
    public let pressureFreePct: Double?
    public let swap: SwapMetrics?
    public let disk: DiskUsage?
    public let vm: VMMetrics?
}

public protocol SystemMetricsReading: Sendable {
    func metrics() -> SystemMetrics
}

public struct NativeSystemMetrics: SystemMetricsReading {
    public init() {}

    public func metrics() -> SystemMetrics {
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        return SystemMetrics(
            totalRAMMB: Int(totalBytes / 1_048_576),
            pressureFreePct: Self.pressureFreePercent(),
            swap: Self.swap(),
            disk: Self.disk(),
            vm: Self.vm()
        )
    }

    public static func vm() -> VMMetrics? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return nil }
        let pageMB = Double(pageSize) / 1_048_576
        func mb(_ pages: UInt64) -> Int { Int((Double(pages) * pageMB).rounded()) }

        let wired = mb(UInt64(stats.wire_count))
        let active = mb(UInt64(stats.active_count))
        let compressed = mb(UInt64(stats.compressor_page_count))
        return VMMetrics(
            wiredMB: wired,
            compressorMB: compressed,
            activeMB: active,
            inactiveMB: mb(UInt64(stats.inactive_count)),
            unusedMB: mb(UInt64(stats.free_count)),
            usedMB: wired + active + compressed
        )
    }

    public static func swap() -> SwapMetrics? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapMetrics(
            usedMB: Int(usage.xsu_used / 1_048_576),
            totalMB: Int(usage.xsu_total / 1_048_576)
        )
    }

    public static func disk() -> DiskUsage? {
        var stats = statfs()
        guard statfs("/System/Volumes/Data", &stats) == 0 else { return nil }
        let total = Double(stats.f_blocks) * Double(stats.f_bsize)
        let free = Double(stats.f_bavail) * Double(stats.f_bsize)
        guard total > 0 else { return nil }
        return DiskUsage(
            totalGB: (total / 1_073_741_824 * 10).rounded() / 10,
            freeGB: (free / 1_073_741_824 * 10).rounded() / 10,
            usedPct: Int(((1 - free / total) * 100).rounded())
        )
    }

    public static func pressureFreePercent() -> Double? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/memory_pressure")
        process.arguments = ["-Q"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self)
            guard let range = output.range(
                of: #"free percentage:\s*([\d.]+)"#,
                options: .regularExpression
            ) else { return nil }
            let token = output[range]
                .split(whereSeparator: { !$0.isNumber && $0 != "." })
                .last
            return token.flatMap { Double($0) }
        } catch {
            return nil
        }
    }
}

public struct SleepAssertion: Identifiable, Equatable, Sendable {
    public let pid: pid_t
    public let name: String
    public let held: String
    public let kind: String
    public let reason: String

    public var id: String { "\(pid):\(kind)" }

    public init(pid: pid_t, name: String, held: String, kind: String, reason: String) {
        self.pid = pid
        self.name = name
        self.held = held
        self.kind = kind
        self.reason = reason
    }
}

/// Executable path for a live pid, read from the kernel rather than from the
/// assertion text. A pid can be recycled between two `pmset -g assertions`
/// reads, so anything that signals a pid must re-identify it first.
public func executablePath(of pid: pid_t) -> String? {
    guard pid > 1 else { return nil }
    var buffer = [CChar](repeating: 0, count: 4096)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    return String(cString: buffer)
}

public protocol SleepAssertionReading: Sendable {
    func assertions() -> [SleepAssertion]
}

public enum SleepAssertionParser {
    public static let acceptedKinds = [
        "PreventUserIdleSystemSleep",
        "PreventUserIdleDisplaySleep",
        "PreventSystemSleep",
        "NoIdleSleepAssertion",
    ]

    public static func parse(pmset output: String) -> [SleepAssertion] {
        let pattern = #"^\s*pid\s+(\d+)\(([^)]*)\):\s+\[[^\]]*\]\s+(\d+:\d+:\d+)\s+(PreventUserIdleSystemSleep|PreventUserIdleDisplaySleep|PreventSystemSleep|NoIdleSleepAssertion)\s+named:\s+"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }
        let range = NSRange(output.startIndex..., in: output)
        var seen: Set<String> = []
        var result: [SleepAssertion] = []
        for match in regex.matches(in: output, range: range) {
            guard match.numberOfRanges == 6,
                  let pidRange = Range(match.range(at: 1), in: output),
                  let nameRange = Range(match.range(at: 2), in: output),
                  let heldRange = Range(match.range(at: 3), in: output),
                  let kindRange = Range(match.range(at: 4), in: output),
                  let reasonRange = Range(match.range(at: 5), in: output),
                  let pid = pid_t(output[pidRange])
            else { continue }
            let kind = String(output[kindRange])
            let key = "\(pid):\(kind)"
            guard seen.insert(key).inserted else { continue }
            result.append(
                SleepAssertion(
                    pid: pid,
                    name: String(output[nameRange]),
                    held: String(output[heldRange]),
                    kind: kind,
                    reason: String(output[reasonRange])
                )
            )
        }
        return result
    }

    public static func heldDescription(since: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        return String(
            format: "%d:%02d:%02d",
            seconds / 3600,
            (seconds % 3600) / 60,
            seconds % 60
        )
    }

    public static func parse(iokit dictionary: [String: Any], now: Date = Date()) -> [SleepAssertion] {
        var seen: Set<String> = []
        var result: [SleepAssertion] = []
        for (key, value) in dictionary {
            let pidValue = Int32(key) ?? -1
            guard pidValue > 1,
                  let entries = value as? [[String: Any]]
            else { continue }
            let outerPid = pidValue
            for entry in entries {
                guard let kind = entry["AssertType"] as? String,
                      acceptedKinds.contains(kind)
                else { continue }
                let pid = (entry["AssertPID"] as? NSNumber)?.int32Value ?? outerPid
                let dedupKey = "\(pid):\(kind)"
                guard seen.insert(dedupKey).inserted else { continue }
                let name = (entry["Process Name"] as? String)
                    ?? (entry["AssertName"] as? String)
                    ?? "pid \(pid)"
                let reason = (entry["AssertName"] as? String)
                    ?? (entry["HumanReadableReason"] as? String)
                    ?? (entry["Details"] as? String)
                    ?? ""
                let held: String
                if let started = entry["AssertStartWhen"] as? Date {
                    held = heldDescription(since: started, now: now)
                } else {
                    held = "—"
                }
                result.append(
                    SleepAssertion(pid: pid, name: name, held: held, kind: kind, reason: reason)
                )
            }
        }
        return result.sorted { $0.pid < $1.pid }
    }
}

public struct IOKitSleepAssertionReader: SleepAssertionReading {
    public init() {}

    public func assertions() -> [SleepAssertion] {
        var unmanaged: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&unmanaged)
        if status == kIOReturnSuccess, let dictionary = unmanaged?.takeRetainedValue() {
            let raw = dictionary as NSDictionary
            var bridged: [String: Any] = [:]
            for (key, value) in raw {
                if let number = key as? NSNumber {
                    bridged[number.stringValue] = value
                } else if let text = key as? String {
                    bridged[text] = value
                }
            }
            return SleepAssertionParser.parse(iokit: bridged)
        }
        return Self.pmsetFallback()
    }

    private static func pmsetFallback() -> [SleepAssertion] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return SleepAssertionParser.parse(pmset: String(decoding: data, as: UTF8.self))
        } catch {
            return []
        }
    }
}
