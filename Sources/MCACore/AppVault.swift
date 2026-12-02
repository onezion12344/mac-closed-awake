import Foundation

/// One bundle that was moved into the vault.
public struct VaultEntry: Codable, Equatable, Sendable {
    public var bundleId: String
    public var name: String
    public var originalPath: String
    public var vaultPath: String
    public var hiddenAt: Date

    public init(
        bundleId: String,
        name: String,
        originalPath: String,
        vaultPath: String,
        hiddenAt: Date
    ) {
        self.bundleId = bundleId
        self.name = name
        self.originalPath = originalPath
        self.vaultPath = vaultPath
        self.hiddenAt = hiddenAt
    }
}

public enum VaultEligibility: Equatable, Sendable {
    case eligible
    case systemApp
    case outsideApplications
    case missing
}

public enum VaultError: Error, Equatable, LocalizedError {
    case invalidBundleId(String)
    case ineligible(VaultEligibility)
    case alreadyVaulted(String)
    case destinationOccupied(String)
    case notVaulted(String)
    case vaultedBundleMissing(String)
    case originalPathOccupied(String)
    case invalidVaultPath(String)
    case manifestNotLoaded(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBundleId(let id):
            return "\(id) is not a usable bundle identifier."
        case .ineligible(.systemApp):
            return "Apple and system apps cannot be vaulted."
        case .ineligible(.outsideApplications):
            return "Only apps in /Applications or ~/Applications can be vaulted."
        case .ineligible(.missing):
            return "The app bundle no longer exists."
        case .ineligible(.eligible):
            return "The app bundle is eligible."
        case .alreadyVaulted(let id):
            return "\(id) is already in the vault."
        case .destinationOccupied(let path):
            return "The vault already contains an item at \(path)."
        case .notVaulted(let id):
            return "\(id) is not in the vault."
        case .vaultedBundleMissing(let path):
            return "The vaulted bundle is missing at \(path)."
        case .originalPathOccupied(let path):
            return "The original location is occupied: \(path)."
        case .invalidVaultPath(let path):
            return "The manifest points outside the vault: \(path)."
        case .manifestNotLoaded(let path):
            return "The vault manifest at \(path) was not loaded; refusing to overwrite it."
        }
    }
}

/// Reversible bundle hiding: moves a user-installed `.app` into a vault
/// directory and records where it came from.
///
/// Safety rules, enforced here rather than in the UI:
/// - never deletes a bundle; every operation is a move
/// - refuses anything under `/System/Applications` and every `com.apple.*` id
/// - refuses paths outside `/Applications` or `~/Applications`
/// - only accepts a strict descendant that is an existing `.app` directory,
///   never the application root itself and never a path inside another bundle
/// - resolves symlinks for every containment check, so a symlinked parent
///   cannot smuggle a bundle out of the roots
/// - validates manifest paths before restoring, so a hand-edited manifest
///   cannot make the vault move a bundle from an arbitrary location
/// - refuses to write a manifest that this instance never loaded, so an
///   unknown existing manifest cannot be replaced and orphan its entries
///
/// It performs file I/O only. Quitting the target app and re-registering it
/// with Launch Services (`lsregister`) are the app controller's job, so the
/// core never spawns a process and tests never touch the real `/Applications`.
public final class AppVault {
    public let manifestURL: URL
    public let vaultDir: URL
    public private(set) var entries: [VaultEntry] = []

    private let applicationRoots: [String]
    /// True once the in-memory `entries` are known to mirror the complete
    /// on-disk manifest: after a successful `load()` (including the
    /// missing-file case) or a successful `save()` (which writes them wholesale).
    private var manifestSynchronized = false

    public static func defaultApplicationRoots() -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    /// `applicationRoots` is injectable so tests can use a temp
    /// `/Applications`-like directory instead of the real one.
    public init(
        manifestURL: URL,
        vaultDir: URL,
        applicationRoots: [URL] = AppVault.defaultApplicationRoots()
    ) {
        self.manifestURL = manifestURL
        self.vaultDir = vaultDir
        self.applicationRoots = applicationRoots.map {
            Self.resolvedExistingPath(Self.normalizedPath($0.path))
        }
    }

    // MARK: - Eligibility

    /// Order matters: system ownership is decided before existence, so a
    /// `com.apple.*` id or `/System/Applications` path is never reported as
    /// merely missing. An empty path is rejected before Foundation resolves
    /// it against the current directory.
    ///
    /// Containment is checked on the symlink-resolved path, but the caller
    /// keeps the original path for the move. A candidate must be a strict
    /// descendant of a root (never the root itself), an existing directory,
    /// named `.app`, and not nested inside another bundle.
    public func eligibility(bundleId: String, bundlePath: String) -> VaultEligibility {
        guard !bundlePath.isEmpty else { return .missing }
        let originalPath = Self.normalizedPath(bundlePath)
        let resolvedPath = Self.resolvedExistingPath(originalPath)

        if Self.isSystem(bundleId: bundleId, path: originalPath)
            || Self.isSystem(bundleId: bundleId, path: resolvedPath) {
            return .systemApp
        }

        guard FileManager.default.fileExists(atPath: resolvedPath) else { return .missing }
        var isDirectory = ObjCBool(false)
        _ = FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory)
        guard isDirectory.boolValue else { return .outsideApplications }
        guard Self.isAppBundleName(originalPath) else { return .outsideApplications }

        guard let root = applicationRoots.first(where: {
            Self.isStrictDescendant(resolvedPath, of: $0)
        }) else {
            return .outsideApplications
        }
        guard !Self.hasBundleAncestor(resolvedPath, under: root) else {
            return .outsideApplications
        }
        return .eligible
    }

    // MARK: - Vault

    /// Every check `vault()` makes before it moves anything. The app
    /// controller calls this before quitting a running app, so a vault that
    /// cannot succeed never costs the user their session. `vault()` re-runs
    /// the same checks, so a race between the two still fails safely.
    public func preflightVault(bundleId: String, bundlePath: String) throws {
        guard Self.isValidBundleId(bundleId) else {
            throw VaultError.invalidBundleId(bundleId)
        }
        // Saving writes `entries` wholesale. If a manifest already exists but
        // this instance never loaded it, writing now would drop its entries
        // and leave those bundles vaulted with no record.
        if !manifestSynchronized, FileManager.default.fileExists(atPath: manifestURL.path) {
            throw VaultError.manifestNotLoaded(manifestURL.path)
        }
        if entries.contains(where: { $0.bundleId == bundleId }) {
            throw VaultError.alreadyVaulted(bundleId)
        }

        let sourcePath = Self.normalizedPath(bundlePath)
        let eligibility = eligibility(bundleId: bundleId, bundlePath: sourcePath)
        guard eligibility == .eligible else {
            throw VaultError.ineligible(eligibility)
        }

        let destination = vaultDir.appendingPathComponent("\(bundleId).app", isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            throw VaultError.destinationOccupied(destination.path)
        }
    }

    /// Moves the bundle into the vault and records the entry. On a manifest
    /// write failure the move is rolled back, so a moved bundle is never left
    /// without a record.
    public func vault(bundleId: String, name: String, bundlePath: String) throws -> VaultEntry {
        let sourcePath = Self.normalizedPath(bundlePath)
        try preflightVault(bundleId: bundleId, bundlePath: sourcePath)
        let destination = vaultDir.appendingPathComponent("\(bundleId).app", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: sourcePath, toPath: destination.path)
        Self.setHidden(true, at: destination)

        let entry = VaultEntry(
            bundleId: bundleId,
            name: name,
            originalPath: sourcePath,
            vaultPath: destination.path,
            hiddenAt: Date()
        )
        entries.append(entry)
        do {
            try save()
        } catch {
            entries.removeLast()
            try? FileManager.default.moveItem(atPath: destination.path, toPath: sourcePath)
            Self.setHidden(false, at: URL(fileURLWithPath: sourcePath))
            throw error
        }
        return entry
    }

    // MARK: - Restore

    /// Moves a vaulted bundle back to its original path. The original path
    /// must be free; an occupied path is refused rather than overwritten.
    public func restore(bundleId: String) throws -> URL {
        // Symmetric with vault()/preflightVault(): an unsafe id is refused
        // before any path is built from it.
        guard Self.isValidBundleId(bundleId) else {
            throw VaultError.invalidBundleId(bundleId)
        }
        guard let entry = entries.first(where: { $0.bundleId == bundleId }) else {
            throw VaultError.notVaulted(bundleId)
        }

        let vaultPath = Self.normalizedPath(entry.vaultPath)
        let expectedVaultPath = Self.normalizedPath(
            vaultDir.appendingPathComponent("\(bundleId).app", isDirectory: true).path
        )
        guard vaultPath == expectedVaultPath else {
            throw VaultError.invalidVaultPath(entry.vaultPath)
        }
        guard FileManager.default.fileExists(atPath: vaultPath) else {
            throw VaultError.vaultedBundleMissing(entry.vaultPath)
        }

        guard !entry.originalPath.isEmpty else {
            throw VaultError.ineligible(.outsideApplications)
        }
        let originalPath = Self.normalizedPath(entry.originalPath)
        // The leaf is absent by definition, so resolving the whole path would
        // leave a symlinked parent unresolved. Resolve the parent instead.
        let originalContainer = Self.resolvedContainerPath(originalPath)
        if Self.isSystem(bundleId: bundleId, path: originalPath)
            || Self.isSystem(bundleId: bundleId, path: originalContainer) {
            throw VaultError.ineligible(.systemApp)
        }
        guard let root = applicationRoots.first(where: {
            Self.isStrictDescendant(originalContainer, of: $0)
        }) else {
            throw VaultError.ineligible(.outsideApplications)
        }
        guard Self.isAppBundleName(originalPath),
              !Self.hasBundleAncestor(originalContainer, under: root) else {
            throw VaultError.ineligible(.outsideApplications)
        }
        guard !FileManager.default.fileExists(atPath: originalPath) else {
            throw VaultError.originalPathOccupied(entry.originalPath)
        }

        let vaultURL = URL(fileURLWithPath: vaultPath)
        let originalURL = URL(fileURLWithPath: originalPath)
        try FileManager.default.createDirectory(
            at: originalURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: vaultURL, to: originalURL)
        Self.setHidden(false, at: originalURL)

        entries.removeAll { $0.bundleId == bundleId }
        do {
            try save()
        } catch {
            entries.append(entry)
            try? FileManager.default.moveItem(at: originalURL, to: vaultURL)
            Self.setHidden(true, at: vaultURL)
            throw error
        }
        return originalURL
    }

    // MARK: - Persistence

    public func save() throws {
        // Same hazard as vault(): a manifest this instance never loaded must
        // not be replaced by a partial in-memory list.
        if !manifestSynchronized, FileManager.default.fileExists(atPath: manifestURL.path) {
            throw VaultError.manifestNotLoaded(manifestURL.path)
        }
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try data.write(to: manifestURL, options: .atomic)
        // A successful wholesale write makes memory the manifest's source of
        // truth, so a later vault() in this instance may write again.
        manifestSynchronized = true
    }

    /// A missing manifest loads as an empty list. Decode errors are thrown so
    /// a corrupt manifest is visible instead of silently forgetting entries.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            entries = []
            manifestSynchronized = true
            return
        }
        let data = try Data(contentsOf: manifestURL)
        entries = try JSONDecoder().decode([VaultEntry].self, from: data)
        manifestSynchronized = true
    }

    // MARK: - Helpers

    private static let systemApplicationsPath = "/System/Applications"

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Whole-path symlink resolution, for paths that exist.
    private static func resolvedExistingPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
    }

    /// Resolves the parent (which exists in every legitimate case) and keeps
    /// the leaf, so a missing bundle can still be checked for a symlinked
    /// parent that escapes the roots.
    private static func resolvedContainerPath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL
        let resolvedParent = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        return resolvedParent.appendingPathComponent(standardized.lastPathComponent).path
    }

    /// Strict: the root itself is not vaultable.
    private static func isStrictDescendant(_ path: String, of root: String) -> Bool {
        guard path != root else { return false }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    /// True when a component between the root and the candidate ends in
    /// `.app` — i.e. the candidate is nested inside another bundle.
    private static func hasBundleAncestor(_ path: String, under root: String) -> Bool {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return false }
        var components = path.dropFirst(prefix.count)
            .split(separator: "/")
            .map(String.init)
        guard components.count > 1 else { return false }
        components.removeLast()
        return components.contains { $0.lowercased().hasSuffix(".app") }
    }

    private static func isAppBundleName(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "app"
    }

    private static func isSystem(bundleId: String, path: String) -> Bool {
        if bundleId.hasPrefix("com.apple.") { return true }
        return path == systemApplicationsPath || path.hasPrefix(systemApplicationsPath + "/")
    }

    /// Bundle ids become file names, so anything that is not a conservative
    /// identifier is refused before a path is built from it. The length bound
    /// leaves room for the `.app` suffix under the 255-byte name limit.
    private static func isValidBundleId(_ bundleId: String) -> Bool {
        guard !bundleId.isEmpty, bundleId.count <= 200 else { return false }
        let allowed = bundleId.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber || character == "." || character == "-" || character == "_")
        }
        guard allowed, let first = bundleId.first else { return false }
        return first.isLetter || first.isNumber
    }

    /// `chflags hidden` through Foundation. Best effort: the bundle is already
    /// moved, and a failure to hide it must not strand the operation.
    private static func setHidden(_ hidden: Bool, at url: URL) {
        var values = URLResourceValues()
        values.isHidden = hidden
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }
}
