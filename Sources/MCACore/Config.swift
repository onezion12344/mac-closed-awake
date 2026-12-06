import Foundation

public struct WindowBounds: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}


/// How the ice layer looks over a frozen app.
public enum FrostEffect: String, Codable, CaseIterable, Sendable {
    case off
    case frost
    case edge
    case glass

    public var title: String {
        switch self {
        case .off: return "Off"
        case .frost: return "Frost"
        case .edge: return "Edge"
        case .glass: return "Glass"
        }
    }

    public var detail: String {
        switch self {
        case .off: return "No overlay; freezing still stops the app."
        case .frost: return "Full ice with crystals, cracks and a melting unfreeze."
        case .edge: return "Icy edges with a clear centre."
        case .glass: return "Clean tinted glass with a soft sheen."
        }
    }
}

/// When the overlay is allowed on screen.
public enum FrostVisibility: String, Codable, CaseIterable, Sendable {
    case frontmost
    case always

    public var title: String {
        switch self {
        case .frontmost: return "Front only"
        case .always: return "All windows"
        }
    }

    public var detail: String {
        switch self {
        case .frontmost:
            return "Ice appears only while the frozen app is the active window."
        case .always:
            return "Ice stays on every visible window, even when another app is in front."
        }
    }
}

/// The unfreeze animation.
public enum FrostAnimation: String, Codable, CaseIterable, Sendable {
    case melt
    case fade
    case none

    public var title: String {
        switch self {
        case .melt: return "Melt"
        case .fade: return "Fade"
        case .none: return "None"
        }
    }

    public var detail: String {
        switch self {
        case .melt:
            return "Ice melts outward from the Unfreeze button; shards fall and droplets run."
        case .fade:
            return "The ice fades out in place."
        case .none:
            return "The ice disappears immediately."
        }
    }
}

// MARK: - Setup, language and writing style

/// The language chosen in Setup. `.system` keeps whatever macOS is using;
/// the other cases are written to `AppleLanguages` on the next launch.
public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case english = "en"
    case chinese = "zh-Hans"

    public var title: String {
        switch self {
        case .system: return "System"
        case .english: return "English"
        case .chinese: return "简体中文"
        }
    }

    /// The value written to `AppleLanguages`. Nil means "do not override".
    public var appleLanguageCode: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .chinese: return "zh-Hans"
        }
    }
}

/// How much explanation the app shows. The friendly style keeps labels short
/// and relies on icons and a legend; the technical style spells out the
/// kernel behaviour. It never changes what the controls do.
public enum UIWritingStyle: String, Codable, CaseIterable, Sendable {
    case friendly
    case technical

    public var title: String {
        switch self {
        case .friendly: return "Simple"
        case .technical: return "Technical"
        }
    }

    public var detail: String {
        switch self {
        case .friendly:
            return "Short labels, icons and a legend. Best if you just want the app to keep the Mac awake."
        case .technical:
            return "Explains the scheduler, the kernel readings and the limits of each control."
        }
    }
}

// MARK: - Backpack Mode

/// How eagerly Backpack Mode reacts. The numeric defaults are starting
/// points; the advanced panel can override either threshold.
public enum BackpackIntensity: String, Codable, CaseIterable, Sendable {
    case lenient
    case moderate
    case aggressive

    public var title: String {
        switch self {
        case .lenient: return "Lenient"
        case .moderate: return "Moderate"
        case .aggressive: return "Aggressive"
        }
    }

    public var detail: String {
        switch self {
        case .lenient:
            return "Acts only when the Mac is already hot. Least intrusive, warmest bag."
        case .moderate:
            return "Acts at the first sustained thermal warning. A sensible default."
        case .aggressive:
            return "Acts early and freezes more. Coolest bag, most apps paused."
        }
    }

    /// Celsius threshold used when a temperature sensor is available.
    public var temperatureC: Double {
        switch self {
        case .lenient: return 90
        case .moderate: return 82
        case .aggressive: return 74
        }
    }

    /// Percentage of all cores busy that counts as "too much work".
    public var workloadPercent: Double {
        switch self {
        case .lenient: return 90
        case .moderate: return 75
        case .aggressive: return 60
        }
    }

    /// Fallback when no numeric sensor can be read: which macOS thermal state
    /// triggers the guard. Lenient waits for critical, moderate for serious,
    /// aggressive acts on the first fair warning.
    public var thermalTrigger: ThermalLevel {
        switch self {
        case .lenient: return .critical
        case .moderate: return .serious
        case .aggressive: return .fair
        }
    }
}

public enum BackpackBasis: String, Codable, CaseIterable, Sendable {
    case temperature
    case workload

    public var title: String {
        switch self {
        case .temperature: return "Temperature"
        case .workload: return "Workload"
        }
    }
}

public enum BackpackFreezeOrder: String, Codable, CaseIterable, Sendable {
    case usage
    case importance
    case myList

    public var title: String {
        switch self {
        case .usage: return "By usage"
        case .importance: return "By importance"
        case .myList: return "My list"
        }
    }

    public var detail: String {
        switch self {
        case .usage:
            return "Freeze the biggest CPU and memory users first."
        case .importance:
            return "Freeze background helpers and bare binaries before the apps you are likely to return to."
        case .myList:
            return "Follow the order below; apps not on the list come last."
        }
    }
}

/// Everything Backpack Mode needs. Nested so a future schema can migrate it
/// without sprinkling ten more keys at the top level of `config.json`.
public struct BackpackSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var intensity: BackpackIntensity = .moderate
    public var basis: BackpackBasis = .temperature
    /// Custom thresholds; `nil` follows the intensity preset.
    public var temperatureThreshold: Double?
    public var workloadThreshold: Double?
    public var lowerPriority: Bool = true
    /// Auto-pause is experimental: a long-stopped GUI app can take seconds to
    /// wake and may hold a lock while it restarts. Off by default so the first
    /// experience is the reversible bias, not a frozen editor.
    public var freezeApps: Bool = false
    /// End the keep-awake session when the Mac is critically hot. This is the
    /// safe failure mode for a closed lid in a bag.
    public var restoreSleep: Bool = true
    /// Only act while the lid is closed. The Hall sensor (AppleClamshellState)
    /// is the difference between "in a bag" and "on a desk".
    public var onlyWhenLidClosed: Bool = true
    /// When the owner unfreezes an app by hand, leave it alone for a while so
    /// it is not immediately paused again by the next tick.
    public var respectManualThaw: Bool = true
    public var manualThawCooldownSeconds: Int = 300
    /// Auto-pause skips apps above the large-app threshold unless this is on.
    /// Notion and ChatGPT are exactly the apps that take seconds to wake; the
    /// safe default is to bias them, not to stop them.
    public var allowLargeAppFreeze: Bool = false
    public var freezeOrder: BackpackFreezeOrder = .usage
    /// Bundle ids that are never frozen or demoted.
    public var whitelist: [String] = []
    /// Bundle ids that are frozen first, whatever the order setting says.
    public var blacklist: [String] = []
    /// Freeze order for `.myList`.
    public var customOrder: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, intensity, basis, temperatureThreshold, workloadThreshold
        case lowerPriority, freezeApps, restoreSleep, freezeOrder
        case onlyWhenLidClosed, respectManualThaw, manualThawCooldownSeconds, allowLargeAppFreeze
        case whitelist, blacklist, customOrder
    }

    /// A partial object may come from MCP or a hand-edited config; every field
    /// falls back to the same default the UI shows rather than failing the
    /// whole load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        intensity = try c.decodeIfPresent(String.self, forKey: .intensity)
            .flatMap(BackpackIntensity.init(rawValue:)) ?? .moderate
        basis = try c.decodeIfPresent(String.self, forKey: .basis)
            .flatMap(BackpackBasis.init(rawValue:)) ?? .temperature
        temperatureThreshold = try c.decodeIfPresent(Double.self, forKey: .temperatureThreshold)
        workloadThreshold = try c.decodeIfPresent(Double.self, forKey: .workloadThreshold)
        lowerPriority = try c.decodeIfPresent(Bool.self, forKey: .lowerPriority) ?? true
        freezeApps = try c.decodeIfPresent(Bool.self, forKey: .freezeApps) ?? false
        restoreSleep = try c.decodeIfPresent(Bool.self, forKey: .restoreSleep) ?? true
        onlyWhenLidClosed = try c.decodeIfPresent(Bool.self, forKey: .onlyWhenLidClosed) ?? true
        respectManualThaw = try c.decodeIfPresent(Bool.self, forKey: .respectManualThaw) ?? true
        manualThawCooldownSeconds = try c.decodeIfPresent(
            Int.self,
            forKey: .manualThawCooldownSeconds
        ) ?? 300
        allowLargeAppFreeze = try c.decodeIfPresent(
            Bool.self,
            forKey: .allowLargeAppFreeze
        ) ?? false
        freezeOrder = try c.decodeIfPresent(String.self, forKey: .freezeOrder)
            .flatMap(BackpackFreezeOrder.init(rawValue:)) ?? .usage
        whitelist = try c.decodeIfPresent([String].self, forKey: .whitelist) ?? []
        blacklist = try c.decodeIfPresent([String].self, forKey: .blacklist) ?? []
        customOrder = try c.decodeIfPresent([String].self, forKey: .customOrder) ?? []
    }

    public var effectiveTemperature: Double {
        temperatureThreshold ?? intensity.temperatureC
    }

    public var effectiveWorkload: Double {
        workloadThreshold ?? intensity.workloadPercent
    }
}

/// The on-disk configuration shared with the Electron 1.12 app.
///
/// Defaults here are the values `loadConfig()` produced for a fresh install in
/// 1.12 — not "zero values". Unknown keys are deliberately carried through a
/// load/save cycle: an older or newer build may own a setting this version does
/// not know about yet, and saving must not silently delete it.
public struct AppConfig: Codable, Equatable {
    public var agentNativeRules: Bool = false
    public var animationPolicy: String = "strict"
    public var batteryProtect: Bool = true
    /// Send low-battery notifications while a session is active.
    public var batteryNotify: Bool = true
    /// Extra early-warning thresholds; the 2% critical alert is always sent.
    public var batteryWarnPercents: [Int] = [3]
    public var forceSleep: Bool = false
    /// While macOS Low Power Mode is on, render this app's UI without glass
    /// blur or spring animations. The app is not itself in Low Power Mode, so
    /// the preference is explicit; macOS reports the system state and the app
    /// responds. Defaults to on: Low Power Mode is already a request to spend
    /// less on background UI work.
    public var lowMotionInLowPower: Bool = true
    /// How the ice layer looks over a frozen app. `.off` keeps freezing
    /// silent; `.frost` is the full crystals-and-cracks layer; `.edge` keeps
    /// the icy border with a clear centre; `.glass` is a clean tinted sheen.
    public var frostEffect: FrostEffect = .frost
    /// Whether the overlay only appears while the frozen app is frontmost or
    /// also on its visible background windows.
    public var frostVisibility: FrostVisibility = .always
    /// The unfreeze animation: the full radial melt, a plain fade, or none.
    public var frostAnimation: FrostAnimation = .melt
    /// First-run Setup. Fresh installs start false; a config written by an
    /// older build decodes as true so an upgrade never repeats onboarding.
    public var setupCompleted: Bool = false
    public var language: AppLanguage = .system
    public var uiStyle: UIWritingStyle = .friendly
    public var backpack: BackpackSettings = BackpackSettings()

    /// Backwards-compatible boolean view of `frostEffect`.
    public var frostOverlay: Bool {
        get { frostEffect != .off }
        set { frostEffect = newValue ? .frost : .off }
    }
    public var isAwake: Bool = false
    public var isPro: Bool = false
    public var keepDisplayAwake: Bool = true
    public var licenseKey: String = ""
    public var nuclearSudoInstalled: Bool = false
    public var proEmail: String = ""
    /// Millisecond epoch when the 3-month Pro trial started. Nil on older configs.
    public var trialStartedAt: Int64?
    public var remaining: Int = 0
    public var restoreWindow: Bool = true
    /// Keep the dashboard above other windows (the pin on the Timer page).
    public var pinWindow: Bool = false
    public var sleepGrace: Bool = true
    public var thermalGuard: Bool = true
    public var totalDuration: Int = 0
    public var windowBounds: WindowBounds?
    public var helperInstalled: Bool = false

    /// Top-level keys this build does not model. Internal on purpose: callers
    /// should add a typed property instead of poking at the bag.
    private var unknown: [String: JSONValue] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case agentNativeRules
        case animationPolicy, batteryProtect, batteryNotify, batteryWarnPercents,
             forceSleep, lowMotionInLowPower, frostOverlay, frostEffect,
             frostVisibility, frostAnimation, setupCompleted, language,
             uiStyle, backpack, isAwake, isPro,
             keepDisplayAwake, licenseKey, nuclearSudoInstalled, proEmail, trialStartedAt,
             remaining, restoreWindow, pinWindow, sleepGrace, thermalGuard, totalDuration,
             windowBounds, helperInstalled
    }

    public init(from decoder: Decoder) throws {
        let known = try decoder.container(keyedBy: CodingKeys.self)
        agentNativeRules = try known.decodeIfPresent(Bool.self, forKey: .agentNativeRules) ?? false
        animationPolicy = try known.decodeIfPresent(String.self, forKey: .animationPolicy) ?? "strict"
        batteryProtect = try known.decodeIfPresent(Bool.self, forKey: .batteryProtect) ?? true
        batteryNotify = try known.decodeIfPresent(Bool.self, forKey: .batteryNotify) ?? true
        batteryWarnPercents = try known.decodeIfPresent([Int].self, forKey: .batteryWarnPercents) ?? [3]
        forceSleep = try known.decodeIfPresent(Bool.self, forKey: .forceSleep) ?? false
        lowMotionInLowPower = try known.decodeIfPresent(Bool.self, forKey: .lowMotionInLowPower) ?? true
        // Migrate the old boolean to the effect enum: false meant no overlay.
        let legacyOverlay = try known.decodeIfPresent(Bool.self, forKey: .frostOverlay)
        let effectRaw = try known.decodeIfPresent(String.self, forKey: .frostEffect)
        frostEffect = effectRaw.flatMap(FrostEffect.init(rawValue:))
            ?? (legacyOverlay == false ? .off : .frost)
        let visibilityRaw = try known.decodeIfPresent(String.self, forKey: .frostVisibility)
        frostVisibility = visibilityRaw.flatMap(FrostVisibility.init(rawValue:)) ?? .always
        let animationRaw = try known.decodeIfPresent(String.self, forKey: .frostAnimation)
        frostAnimation = animationRaw.flatMap(FrostAnimation.init(rawValue:)) ?? .melt
        // A config that already exists predates Setup; do not show onboarding
        // to an upgrade. Only a genuinely fresh AppConfig() starts at false.
        setupCompleted = try known.decodeIfPresent(Bool.self, forKey: .setupCompleted) ?? true
        let languageRaw = try known.decodeIfPresent(String.self, forKey: .language)
        language = languageRaw.flatMap(AppLanguage.init(rawValue:)) ?? .system
        let styleRaw = try known.decodeIfPresent(String.self, forKey: .uiStyle)
        uiStyle = styleRaw.flatMap(UIWritingStyle.init(rawValue:)) ?? .friendly
        backpack = try known.decodeIfPresent(BackpackSettings.self, forKey: .backpack)
            ?? BackpackSettings()
        isAwake = try known.decodeIfPresent(Bool.self, forKey: .isAwake) ?? false
        isPro = try known.decodeIfPresent(Bool.self, forKey: .isPro) ?? false
        keepDisplayAwake = try known.decodeIfPresent(Bool.self, forKey: .keepDisplayAwake) ?? true
        licenseKey = try known.decodeIfPresent(String.self, forKey: .licenseKey) ?? ""
        nuclearSudoInstalled = try known.decodeIfPresent(Bool.self, forKey: .nuclearSudoInstalled) ?? false
        proEmail = try known.decodeIfPresent(String.self, forKey: .proEmail) ?? ""
        trialStartedAt = try known.decodeIfPresent(Int64.self, forKey: .trialStartedAt)
        remaining = try known.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
        restoreWindow = try known.decodeIfPresent(Bool.self, forKey: .restoreWindow) ?? true
        pinWindow = try known.decodeIfPresent(Bool.self, forKey: .pinWindow) ?? false
        sleepGrace = try known.decodeIfPresent(Bool.self, forKey: .sleepGrace) ?? true
        thermalGuard = try known.decodeIfPresent(Bool.self, forKey: .thermalGuard) ?? true
        totalDuration = try known.decodeIfPresent(Int.self, forKey: .totalDuration) ?? 0
        windowBounds = try known.decodeIfPresent(WindowBounds.self, forKey: .windowBounds)
        helperInstalled = try known.decodeIfPresent(Bool.self, forKey: .helperInstalled) ?? false

        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        let knownNames = Set(CodingKeys.allCases.map(\.rawValue))
        var extras: [String: JSONValue] = [:]
        for key in all.allKeys where !knownNames.contains(key.stringValue) {
            extras[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        unknown = extras
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        try c.encode(agentNativeRules, forKey: AnyCodingKey("agentNativeRules"))
        try c.encode(animationPolicy, forKey: AnyCodingKey("animationPolicy"))
        try c.encode(batteryProtect, forKey: AnyCodingKey("batteryProtect"))
        try c.encode(batteryNotify, forKey: AnyCodingKey("batteryNotify"))
        try c.encode(batteryWarnPercents, forKey: AnyCodingKey("batteryWarnPercents"))
        try c.encode(forceSleep, forKey: AnyCodingKey("forceSleep"))
        try c.encode(lowMotionInLowPower, forKey: AnyCodingKey("lowMotionInLowPower"))
        // Keep the boolean for older builds; the enum is the source of truth.
        try c.encode(frostEffect != .off, forKey: AnyCodingKey("frostOverlay"))
        try c.encode(frostEffect.rawValue, forKey: AnyCodingKey("frostEffect"))
        try c.encode(frostVisibility.rawValue, forKey: AnyCodingKey("frostVisibility"))
        try c.encode(frostAnimation.rawValue, forKey: AnyCodingKey("frostAnimation"))
        try c.encode(setupCompleted, forKey: AnyCodingKey("setupCompleted"))
        try c.encode(language.rawValue, forKey: AnyCodingKey("language"))
        try c.encode(uiStyle.rawValue, forKey: AnyCodingKey("uiStyle"))
        try c.encode(backpack, forKey: AnyCodingKey("backpack"))
        try c.encode(isAwake, forKey: AnyCodingKey("isAwake"))
        try c.encode(isPro, forKey: AnyCodingKey("isPro"))
        try c.encode(keepDisplayAwake, forKey: AnyCodingKey("keepDisplayAwake"))
        try c.encode(licenseKey, forKey: AnyCodingKey("licenseKey"))
        try c.encode(nuclearSudoInstalled, forKey: AnyCodingKey("nuclearSudoInstalled"))
        try c.encode(proEmail, forKey: AnyCodingKey("proEmail"))
        try c.encodeIfPresent(trialStartedAt, forKey: AnyCodingKey("trialStartedAt"))
        try c.encode(remaining, forKey: AnyCodingKey("remaining"))
        try c.encode(restoreWindow, forKey: AnyCodingKey("restoreWindow"))
        try c.encode(pinWindow, forKey: AnyCodingKey("pinWindow"))
        try c.encode(sleepGrace, forKey: AnyCodingKey("sleepGrace"))
        try c.encode(thermalGuard, forKey: AnyCodingKey("thermalGuard"))
        try c.encode(totalDuration, forKey: AnyCodingKey("totalDuration"))
        if let windowBounds {
            try c.encode(windowBounds, forKey: AnyCodingKey("windowBounds"))
        } else {
            try c.encodeNil(forKey: AnyCodingKey("windowBounds"))
        }
        try c.encode(helperInstalled, forKey: AnyCodingKey("helperInstalled"))
        for (name, value) in unknown {
            try c.encode(value, forKey: AnyCodingKey(name))
        }
    }

    public static func defaultStoreURL() -> URL {
        // Development and smoke tests must never touch the live install's
        // session, licence or rule files. An explicit directory override is
        // the only supported way to redirect them.
        if let override = ProcessInfo.processInfo.environment["MCA_CONFIG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("config.json", isDirectory: false)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/mac-closed-awake", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load(from url: URL) throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppConfig() }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(AppConfig.self, from: data)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        // `.atomic` writes a sibling temp file and renames it, so a crash can
        // never leave a half-written config for the next launch to read.
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Preserving unmodelled data

private struct AnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(_ string: String) {
        stringValue = string
        intValue = nil
    }

    init?(stringValue: String) {
        self.init(stringValue)
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// A minimal JSON tree used only to round-trip unknown config keys.
private enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? single.decode(Double.self) {
            self = .number(value)
        } else if let value = try? single.decode(String.self) {
            self = .string(value)
        } else if let value = try? single.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try single.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .null: try single.encodeNil()
        case .bool(let value): try single.encode(value)
        case .number(let value): try single.encode(value)
        case .string(let value): try single.encode(value)
        case .array(let value): try single.encode(value)
        case .object(let value): try single.encode(value)
        }
    }
}
