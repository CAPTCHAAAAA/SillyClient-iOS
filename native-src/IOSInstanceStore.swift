import Foundation
import Yams
import CryptoKit
import CoreFoundation
import Darwin

final class IOSInstanceStore {
    static let shared = IOSInstanceStore()
    let documents: URL
    let files: IOSManagedFiles
    let locations: IOSInstallationLocations
    private let fm = FileManager.default
    private let bundleOverride: URL?
    private static let userDataMarkers = Set(["settings.json", "characters", "chats", "group chats",
                                              "groups", "worlds", "themes", "backgrounds"])
    private static let upgradableRuntimeShellFiles: [String] = [
        "ios-loader.mjs",
        "patch-sillytavern.mjs",
        "src/jimp.js",
        "src/middleware/webpack-serve.js",
        "node_modules/.sillyclient-ios-git-bridge.cjs",
        "node_modules/.sillyclient-ios-git-http-orig.cjs",
        "node_modules/isomorphic-git/http/node/index.cjs",
        "node_modules/isomorphic-git/http/node/index.js",
        "node_modules/simple-git/dist/cjs/index.js",
        "node_modules/simple-git/dist/esm/index.js",
        "node_modules/simple-git/promise.js"
    ]

    init(root: URL? = nil, locations: IOSInstallationLocations? = nil, bundleRuntime: URL? = nil) {
        documents = (root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
            .resolvingSymlinksInPath().standardizedFileURL
        files = IOSManagedFiles(root: documents)
        self.locations = locations ?? IOSInstallationLocations(documents: documents)
        self.bundleOverride = bundleRuntime?.resolvingSymlinksInPath().standardizedFileURL
    }

    static func identity(_ raw: String?) throws -> String {
        guard let value = raw, value.range(of: "^[A-Za-z0-9_-]{1,128}\\z", options: .regularExpression) != nil else {
            throw IOSFileError.invalid("An explicit valid instance identity is required")
        }
        return value
    }

    var registryURL: URL { documents.appendingPathComponent("instances-registry.json") }
    func registry() throws -> [String: [String: Any]] {
        guard files.exists(registryURL) else { return [:] }
        guard let value = try files.json(registryURL) as? [String: [String: Any]], value.count <= 256 else {
            throw IOSFileError.invalid("Instance registry is invalid or exceeds its limit")
        }
        return value
    }

    func recordPath(_ record: [String: Any]) throws -> URL {
        if let relative = record["documentsRelativePath"] as? String {
            return documents.appendingPathComponent(try IOSSafeArchive.relativePath(relative))
        }
        guard let raw = record["path"] as? String else { throw IOSFileError.invalid("Registered instance path is missing") }
        return try IOSInstallationLocations.path(raw)
    }

    func location(_ raw: String, installPath: String? = nil, installPathMode: String? = nil,
                  requireExisting: Bool = true) throws -> IOSInstallationLocation {
        let id = try Self.identity(raw)
        try recoverRelocation(id)
        return try resolveLocation(id, installPath: installPath, installPathMode: installPathMode,
                                   requireExisting: requireExisting, records: registry())
    }

    func isLocalInstance(_ raw: String) throws -> Bool {
        let id = try Self.identity(raw)
        try recoverRelocation(id)
        let records = try registry()
        if records[id] == nil {
            let legacy = documents.appendingPathComponent(id == "default" ? "SillyTavern" : "instances/\(id)")
            _ = try files.checked(legacy, allowMissing: true)
            if !files.exists(legacy) { return false }
        }
        // A broken grant or replaced local directory must never become a remote session.
        _ = try resolveLocation(id, records: records)
        return true
    }

    private func resolveLocation(_ id: String, installPath: String? = nil, installPathMode: String? = nil,
                                 requireExisting: Bool = true, records: [String: [String: Any]],
                                 paths: [String: URL]? = nil, registryChanged: () throws -> Void = {}) throws -> IOSInstallationLocation {
        guard records[id]?["removalPending"] as? Bool != true else {
            throw IOSFileError.invalid("Instance deletion is incomplete; retry deletion before using this instance")
        }
        let mode = installPathMode ?? "exact"
        guard mode == "exact" || mode == "root" else { throw IOSFileError.invalid("Invalid installation path mode") }
        if let record = records[id], record["isTakeover"] as? Bool == true {
            throw IOSFileError.invalid("External takeover is unsupported on iOS; its source was preserved")
        }
        let defaultURL = documents.appendingPathComponent(id == "default" ? "SillyTavern" : "instances/\(id)")
        let requested = try installPath.map { try IOSInstallationLocations.path($0) }
        guard mode != "root" || requested != nil else { throw IOSFileError.invalid("Root installation mode requires an explicit absolute root") }
        let requestedTarget = requested.map { mode == "root" ? $0.appendingPathComponent(id) : $0 }
        let registered = try paths?[id] ?? records[id].map { try recordPath($0) }
        let registeredGrant = records[id]?["grantId"] as? String
        let registeredRelativePath = records[id]?["grantRelativePath"] as? String
        let canResolveRegisteredGrant = registeredGrant != nil && registeredRelativePath != nil
        if let registered = registered, let requestedTarget = requestedTarget,
           registered.path != requestedTarget.path, !canResolveRegisteredGrant {
            throw IOSFileError.invalid("The requested path conflicts with the registered instance location")
        }
        let target = registered ?? requestedTarget ?? defaultURL
        let location: IOSInstallationLocation
        if let registeredGrant, let registeredRelativePath {
            location = try locations.acquire(grantId: registeredGrant, relativePath: registeredRelativePath)
        } else {
            location = try locations.acquire(target, grantId: registeredGrant)
        }
        if let registered = registered, let requestedTarget = requestedTarget,
           registered.path != requestedTarget.path, location.directory.path != requestedTarget.path {
            throw IOSFileError.invalid("The requested path conflicts with the registered instance location")
        }
        try validateLocation(id, location: location, records: records, paths: paths)
        let managed = location.files
        if requireExisting || registered != nil {
            let guardValue = try managed.guardValue(location.directory)
            guard guardValue.isDirectory else { throw IOSFileError.invalid("Instance directory is unavailable") }
            if let expected = records[id]?["directoryIdentity"] as? String, expected != guardValue.identity {
                guard try rebindDirectoryIdentityIfOwned(id, location: location, expected: expected,
                                                         current: guardValue, previous: records[id] ?? [:]) else {
                    throw IOSFileError.invalid("The registered instance directory was replaced; its contents were preserved")
                }
                try registryChanged()
            }
        }
        let refreshGrantRecord = registered != nil && registeredGrant != nil && registeredRelativePath == nil
        if refreshGrantRecord {
            var updated = try registry()
            if let prior = updated[id] {
                var refreshed = try registrationRecord(id, location: location, previous: prior)
                refreshed["path"] = prior["path"]
                updated[id] = refreshed
                try files.writeJSON(updated, to: registryURL)
                try registryChanged()
            }
        }
        return location
    }

    func validateLocation(_ id: String, location: IOSInstallationLocation, records: [String: [String: Any]],
                          paths: [String: URL]? = nil) throws {
        let target = location.directory
        let defaultURL = documents.appendingPathComponent(id == "default" ? "SillyTavern" : "instances/\(id)")
        guard target.path != location.root.path, target.path != documents.appendingPathComponent("instances").path else {
            throw IOSFileError.invalid("An installation root cannot itself be an instance")
        }
        if IOSInstallationLocations.contains(documents, target) {
            let relative = String(target.path.dropFirst(documents.path.count + 1))
            guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".sillyclient") }),
                  !["covers", "instances-registry.json"].contains(String(relative.split(separator: "/").first ?? "")) else {
                throw IOSFileError.invalid("The installation path conflicts with launcher-owned storage")
            }
        }
        for (other, record) in records where other != id {
            let path = try paths?[other] ?? recordPath(record)
            guard !IOSInstallationLocations.contains(path, target), !IOSInstallationLocations.contains(target, path) else {
                throw IOSFileError.invalid("Installation paths cannot overlap another registered instance")
            }
        }
        for legacy in [documents.appendingPathComponent("SillyTavern"), documents.appendingPathComponent("instances")] {
            if target.path != defaultURL.path, legacy.path != target.path, location.files.exists(legacy),
               IOSInstallationLocations.contains(target, legacy) || (legacy.lastPathComponent == "SillyTavern" && IOSInstallationLocations.contains(legacy, target)) {
                throw IOSFileError.invalid("The installation path overlaps existing managed storage")
            }
        }
    }

    func directory(_ raw: String, requireExisting: Bool = true, maintenance: Bool = false) throws -> URL {
        try location(raw, requireExisting: requireExisting).directory
    }

    func records() throws -> [[String: Any]] {
        let recoveryErrors = try recoverPendingRelocations()
        var registered = try registry()
        var paths = try registered.mapValues(recordPath)
        let registeredPaths = Set(paths.values.map(\.path))
        var ids = Set(registered.keys).union(recoveryErrors.keys)
        if files.exists(documents.appendingPathComponent("SillyTavern")) { ids.insert("default") }
        let parent = documents.appendingPathComponent("instances")
        if files.exists(parent) {
            for child in try files.children(parent, limit: 256) {
                if !registeredPaths.contains(child.path), (try? Self.identity(child.lastPathComponent)) != nil {
                    ids.insert(child.lastPathComponent)
                }
            }
        }
        var result: [[String: Any]] = []
        for id in ids.sorted() {
            do {
                if let recoveryError = recoveryErrors[id] { throw IOSFileError.invalid(recoveryError) }
                let location = try resolveLocation(Self.identity(id), records: registered, paths: paths) {
                    // Rebinding may update both identity and path. Refresh only after a registry write.
                    let updated = try self.registry()
                    paths = try updated.mapValues(self.recordPath)
                    registered = updated
                }
                result.append(try info(id, location: location, record: registered[id] ?? [:]))
            } catch {
                if let record = registered[id] {
                    var unavailable = record
                    unavailable["instanceId"] = id
                    unavailable["installPath"] = paths[id]?.path
                    unavailable["status"] = "unavailable"
                    unavailable["hasServer"] = false
                    unavailable["error"] = error.localizedDescription
                    result.append(unavailable)
                } else if let recoveryError = recoveryErrors[id] {
                    result.append(["instanceId": id, "name": id, "status": "unavailable", "hasServer": false,
                        "error": recoveryError, "relocationPending": true])
                }
            }
        }
        return result
    }

    func info(_ id: String, installPath: String? = nil) throws -> [String: Any] {
        let location = try location(id, installPath: installPath)
        return try info(id, location: location, record: registry()[id] ?? [:])
    }

    private func info(_ id: String, location: IOSInstallationLocation, record: [String: Any]) throws -> [String: Any] {
        defer { withExtendedLifetime(location) {} }
        let target = location.directory
        let files = location.files
        let root = try files.guardValue(target)
        let package = target.appendingPathComponent("package.json")
        let version = files.exists(package) ? (try files.json(package)["version"] as? String ?? "local") : "local"
        let status = NodeRunner.shared.status
        let active = status["instanceId"] as? String == id
        return ["instanceId": id, "name": record["name"] as? String ?? id, "version": version, "path": target.path, "installPath": target.path,
            "hasServer": files.exists(target.appendingPathComponent("server.js")),
            "sizeBytes": record["sizeBytes"] as? Int64 ?? 0,
            "createdAt": record["createdAt"] ?? Double(root.birthSeconds) * 1000,
            "lastUsedAt": record["lastUsedAt"] ?? Double(root.modifiedSeconds) * 1000,
            "totalUsageMs": record["totalUsageMs"] ?? 0,
            "status": active ? status["state"] ?? "starting" : "stopped",
            "uptimeSeconds": active ? status["uptimeSeconds"] ?? 0 : 0, "isTakeover": false]
    }

    var ownershipName: String { ".sillyclient-installation.json" }

    private func register(_ id: String, location: IOSInstallationLocation, ownershipToken: String? = nil) throws {
        var value = try registry()
        guard value[id] == nil, value.count < 256 else { throw IOSFileError.invalid("Instance is already registered or registry is full") }
        value[id] = try registrationRecord(id, location: location, ownershipToken: ownershipToken)
        try files.writeJSON(value, to: registryURL)
    }

    func registrationRecord(_ id: String, location: IOSInstallationLocation, previous: [String: Any] = [:],
                            ownershipToken: String? = nil) throws -> [String: Any] {
        let now = Date().timeIntervalSince1970 * 1000
        let directory = location.directory
        var record = previous
        record["instanceId"] = id
        record["path"] = directory.path
        record["isTakeover"] = false
        record["directoryIdentity"] = try location.files.guardValue(directory).identity
        record["rootIdentity"] = location.rootIdentity
        if let token = ownershipToken ?? (previous["ownershipToken"] as? String), !token.isEmpty {
            record["ownershipToken"] = token
        }
        record["createdAt"] = previous["createdAt"] ?? now
        record["lastUsedAt"] = previous["lastUsedAt"] ?? now
        record["totalUsageMs"] = previous["totalUsageMs"] ?? 0
        record["grantId"] = nil
        record["grantRelativePath"] = nil
        record["documentsRelativePath"] = nil
        if let grant = location.grantId { record["grantId"] = grant }
        else { record["documentsRelativePath"] = String(directory.path.dropFirst(documents.path.count + 1)) }
        if location.grantRelativePath != nil { record["grantRelativePath"] = location.grantRelativePath }
        return record
    }

    func ownershipRecord(_ id: String, location: IOSInstallationLocation, at directory: URL,
                         ownershipToken: String? = nil) throws -> [String: Any] {
        var receipt: [String: Any] = ["revision": 1, "owner": "sillyclient", "instanceId": id,
            "path": location.directory.path, "rootIdentity": location.rootIdentity,
            "directoryIdentity": try location.files.guardValue(directory).identity]
        if let grant = location.grantId { receipt["grantId"] = grant }
        if let token = ownershipToken, !token.isEmpty { receipt["ownershipToken"] = token }
        return receipt
    }

    private func ownership(_ id: String, location: IOSInstallationLocation, at directory: URL,
                           ownershipToken: String? = nil) throws {
        try location.files.writeJSON(ownershipRecord(id, location: location, at: directory, ownershipToken: ownershipToken),
                                     to: directory.appendingPathComponent(ownershipName), replace: false)
    }

    private func rebindDirectoryIdentityIfOwned(_ id: String, location: IOSInstallationLocation,
                                                expected: String, current: IOSFileGuard,
                                                previous: [String: Any]) throws -> Bool {
        let managed = location.files
        let receiptURL = location.directory.appendingPathComponent(ownershipName)
        let receipt: [String: Any]? = managed.exists(receiptURL) ? (try? managed.json(receiptURL)) : nil
        let receiptOwned = receipt?["owner"] as? String == "sillyclient" && receipt?["instanceId"] as? String == id
        let sameInode = IOSFileGuard.sameInodeAndBirth(expected, current.identity)
        let verified: Bool
        if sameInode {
            verified = receipt == nil || receiptOwned
        } else if let receipt, receiptOwned {
            if let expectedToken = previous["ownershipToken"] as? String, !expectedToken.isEmpty {
                verified = (receipt["ownershipToken"] as? String) == expectedToken
            } else {
                verified = (receipt["directoryIdentity"] as? String) == expected
                    && managed.exists(location.directory.appendingPathComponent("server.js"))
                    && managed.exists(location.directory.appendingPathComponent("package.json"))
            }
        } else {
            verified = false
        }
        guard verified else { return false }
        let token = (previous["ownershipToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (receipt?["ownershipToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? UUID().uuidString
        if managed.exists(receiptURL) || receipt != nil {
            try? managed.writeJSON(ownershipRecord(id, location: location, at: location.directory, ownershipToken: token),
                                   to: receiptURL, replace: true)
        }
        var updated = try registry()
        if let prior = updated[id] {
            updated[id] = try registrationRecord(id, location: location, previous: prior, ownershipToken: token)
            try? files.writeJSON(updated, to: registryURL)
        }
        return true
    }

    private func recoverRegistration(_ id: String, location: IOSInstallationLocation) throws {
        let receipt = try location.files.json(location.directory.appendingPathComponent(ownershipName))
        let currentIdentity = try location.files.guardValue(location.directory).identity
        let receiptIdentity = receipt["directoryIdentity"] as? String ?? ""
        let receiptRoot = receipt["rootIdentity"] as? String ?? ""
        guard receipt["revision"] as? Int == 1, receipt["owner"] as? String == "sillyclient",
              receipt["instanceId"] as? String == id, receipt["path"] as? String == location.directory.path,
              receiptRoot == location.rootIdentity || IOSFileGuard.sameInodeAndBirth(receiptRoot, location.rootIdentity),
              receipt["grantId"] as? String == location.grantId,
              receiptIdentity == currentIdentity || IOSFileGuard.sameInodeAndBirth(receiptIdentity, currentIdentity) else {
            throw IOSFileError.invalid("The existing destination is not a recoverable launcher-owned instance")
        }
        try register(id, location: location, ownershipToken: receipt["ownershipToken"] as? String)
    }

    private func bundleRuntime() throws -> URL {
        if let override = bundleOverride, fm.fileExists(atPath: override.appendingPathComponent("server.js").path) {
            return override
        }
        for value in [Bundle.main.bundleURL.appendingPathComponent("sillytavern"),
                      Bundle.main.resourceURL?.appendingPathComponent("sillytavern")] {
            if let value = value, fm.fileExists(atPath: value.appendingPathComponent("server.js").path) { return value }
        }
        throw IOSFileError.invalid("The pinned iOS runtime is missing")
    }

    /// Issue #24: Safely upgrades pinned-version runtime shell files in-place when actual == pinned,
    /// preserving all user data (`data/`, `config.yaml`, third-party extensions, `plugins/`, ownership).
    /// Rolls back all written files to their previous bytes if any write fails.
    @discardableResult
    func upgradeRuntimeShellInPlace(_ target: URL, from bundle: URL,
                                    files: IOSManagedFiles, bundledFiles: IOSManagedFiles) throws -> [String] {
        var planned: [(relative: String, destination: URL, payload: Data, previous: Data?)] = []
        for relative in Self.upgradableRuntimeShellFiles {
            let sourceURL = bundle.appendingPathComponent(relative)
            guard bundledFiles.exists(sourceURL) else {
                if relative == "ios-loader.mjs" {
                    throw IOSFileError.invalid("The bundled iOS runtime is missing ios-loader.mjs")
                }
                continue
            }
            let payload = try bundledFiles.data(sourceURL)
            let destURL = target.appendingPathComponent(relative)
            let destParent = destURL.deletingLastPathComponent()
            if relative != "ios-loader.mjs" && !files.exists(destParent) {
                continue
            }
            let previous: Data? = files.exists(destURL) ? try files.data(destURL) : nil
            if previous == payload { continue }
            planned.append((relative: relative, destination: destURL, payload: payload, previous: previous))
        }
        guard !planned.isEmpty else { return [] }
        var applied: [(destination: URL, previous: Data?)] = []
        do {
            for item in planned {
                try files.write(item.payload, to: item.destination, replace: true)
                applied.append((destination: item.destination, previous: item.previous))
            }
            return planned.map(\.relative)
        } catch {
            for rollback in applied.reversed() {
                if let prior = rollback.previous {
                    try? files.write(prior, to: rollback.destination, replace: true)
                } else if let safe = try? files.checked(rollback.destination) {
                    try? fm.removeItem(at: safe)
                }
            }
            throw error
        }
    }

    public func supportedReleases() throws -> [[String: Any]] {
        let runtime = try bundleRuntime()
        let version = try validateRuntime(runtime, files: IOSManagedFiles(root: runtime))
        return [["tag": version, "zipballUrl": "", "prerelease": false]]
    }

    @discardableResult
    func validateRuntime(_ directory: URL, files managed: IOSManagedFiles) throws -> String {
        for name in ["server.js", "ios-loader.mjs", "package.json", "dist/ios-frontend/manifest.json"] {
            guard managed.exists(directory.appendingPathComponent(name)),
                  !(try managed.guardValue(directory.appendingPathComponent(name))).isDirectory else {
                throw IOSFileError.invalid("This instance has no complete prepared iOS runtime; copy its data into a new instance")
            }
        }
        guard try managed.guardValue(directory.appendingPathComponent("node_modules")).isDirectory else {
            throw IOSFileError.invalid("The prepared iOS runtime dependencies are missing")
        }
        let manifest = try managed.json(directory.appendingPathComponent("dist/ios-frontend/manifest.json"))
        let package = try managed.json(directory.appendingPathComponent("package.json"))
        guard let version = package["version"] as? String,
              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest["format"] as? Int == 1, manifest["version"] as? String == version else {
            throw IOSFileError.invalid("The runtime and its prebuilt frontend do not match")
        }
        return version
    }

    func prepare(instance id: String, operation: String, version: String?, localZip: String?,
                 installPath: String?, installPathMode: String? = nil, port: Int, config: [String: Any]?,
                 preinstall: [String: Any]?, companion: [String: Any]?, createIntent: Bool = false,
                 onProgress: ((Int, String) -> Void)? = nil) throws -> URL {
        guard (1...65535).contains(port) else { throw IOSFileError.invalid("Invalid port") }
        guard localZip == nil else {
            throw IOSFileError.invalid("Arbitrary server ZIP versions are unsupported; import their user data instead")
        }
        let location = try location(id, installPath: installPath, installPathMode: installPathMode, requireExisting: false)
        defer { withExtendedLifetime(location) {} }
        let target = location.directory
        let files = location.files
        let selected = (version ?? "stable").replacingOccurrences(of: "^v+", with: "", options: .regularExpression)
        if files.exists(target) {
            let actual = try validateRuntime(target, files: files)
            let bundle = try bundleRuntime()
            let bundledFiles = IOSManagedFiles(root: bundle)
            let pinned = try validateRuntime(bundle, files: bundledFiles)
            guard actual == pinned else {
                throw IOSFileError.invalid("This instance uses an older or incompatible iOS runtime; copy its data into a new instance")
            }
            guard selected == "stable" || selected == "local" || selected == actual else {
                throw IOSFileError.invalid("The selected version differs from the installed iOS runtime")
            }
            // Persisted creation selections are not an instruction to reinstall an existing runtime.
            try NodeRunner.shared.provisionMutation(instance: id, operation: operation) {
                if try registry()[id] == nil {
                    let legacy = documents.appendingPathComponent(id == "default" ? "SillyTavern" : "instances/\(id)")
                    if target.path == legacy.path, !files.exists(target.appendingPathComponent(ownershipName)) {
                        try ownership(id, location: location, at: target)
                    }
                    try recoverRegistration(id, location: location)
                }
                let upgraded = try upgradeRuntimeShellInPlace(target, from: bundle, files: files, bundledFiles: bundledFiles)
                if !upgraded.isEmpty {
                    onProgress?(25, "Upgraded iOS runtime shell (\(upgraded.count) files)")
                    NodeRunner.shared.appendLog("Upgraded iOS runtime shell in-place (\(upgraded.joined(separator: ", "))) while preserving user data",
                                                instance: id, operation: operation)
                }
                try updateConfig(target, port: port, config: config, files: files)
            }
            return target
        }
        // 安装源=创建意图铁律：仅创建向导显式声明 createIntent 时才允许全新安装；
        // 启动既有实例若目录丢失/损坏，必须报错保护现场，严禁静默重装顶替用户数据。
        guard createIntent else {
            throw IOSFileError.invalid("The instance directory is missing, so launch was stopped to protect existing data")
        }
        try locations.validateExternalCapability(for: location)
        let source = try bundleRuntime()
        let sourceFiles = IOSManagedFiles(root: source)
        let pinned = try validateRuntime(source, files: sourceFiles)
        guard selected == "stable" || selected == pinned else {
            throw IOSFileError.invalid("This iOS build supports pinned SillyTavern \(pinned), not \(selected)")
        }
        guard try registry().count < 256 else { throw IOSFileError.invalid("Instance registry is full") }
        let parent = target.deletingLastPathComponent()
        try files.createDirectory(parent)
        let staging = parent.appendingPathComponent(".sillyclient-staging-\(UUID().uuidString)")
        try fm.copyItem(at: source, to: staging)
        var committed = false
        defer { if !committed { try? fm.removeItem(at: files.checked(staging)) } }
        try NodeRunner.shared.checkCurrent(instance: id, operation: operation)
        try updateConfig(staging, port: port, config: config, dataRoot: target.appendingPathComponent("data"), files: files)
        try IOSPreinstaller.install(staging: staging, instanceId: id, selection: preinstall, companion: companion, onProgress: onProgress) {
            try NodeRunner.shared.checkCurrent(instance: id, operation: operation)
        }
        let token = UUID().uuidString
        try ownership(id, location: location, at: staging, ownershipToken: token)
        try NodeRunner.shared.provisionMutation(instance: id, operation: operation) {
            guard !files.exists(target), try registry()[id] == nil else {
                throw IOSFileError.invalid("Instance destination was created by another operation")
            }
            try files.move(staging, to: target)
            committed = true
            do { try register(id, location: location, ownershipToken: token) }
            catch { throw IOSFileError.invalid("The prepared instance was preserved at \(target.path), but registration failed: \(error.localizedDescription)") }
        }
        return target
    }

    func updateConfig(_ directory: URL, port: Int, config: [String: Any]?, dataRoot: URL? = nil,
                      files supplied: IOSManagedFiles? = nil) throws {
        let lease: IOSInstallationLocation? = supplied == nil ? try locations.acquire(directory) : nil
        defer { withExtendedLifetime(lease) {} }
        let files = supplied ?? lease!.files
        let path = directory.appendingPathComponent("config.yaml")
        var value: [String: Any] = [:]
        if files.exists(path) {
            guard let text = String(data: try files.data(path), encoding: .utf8),
                  let parsed = try Yams.load(yaml: text) as? [String: Any] else {
                throw IOSFileError.invalid("The existing YAML configuration is invalid")
            }
            value = parsed
        }
        func mapping(_ name: String) throws -> [String: Any] {
            guard let raw = value[name] else { return [:] }
            guard let map = raw as? [String: Any] else {
                throw IOSFileError.invalid("Existing YAML \(name) must be a mapping; its original contents were preserved")
            }
            return map
        }
        var protocolValue = try mapping("protocol")
        var browser = try mapping("browserLaunch")
        if let config = config {
            guard Set(config.keys).isSubset(of: Set(["listen", "ipv4", "ipv6", "dnsIpv6", "heartbeat", "keepAlive", "maxOldSpaceSizeMb"])) else {
                throw IOSFileError.invalid("Unknown instance configuration option")
            }
            if let rawMemory = config["maxOldSpaceSizeMb"] {
                guard let number = rawMemory as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite,
                      number.doubleValue.rounded() == number.doubleValue else {
                    throw IOSFileError.invalid("Invalid maxOldSpaceSizeMb configuration")
                }
                let mb = number.intValue
                guard mb == 0 || (512...16384).contains(mb) else {
                    throw IOSFileError.invalid("Invalid maxOldSpaceSizeMb configuration")
                }
            }
            func boolean(_ name: String, _ defaultValue: Bool) throws -> Bool {
                guard let raw = config[name] else { return defaultValue }
                guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw IOSFileError.invalid("Invalid Boolean configuration: \(name)")
                }
                return number.boolValue
            }
            let ipv4 = try boolean("ipv4", protocolValue["ipv4"] as? Bool ?? true)
            let ipv6 = try boolean("ipv6", protocolValue["ipv6"] as? Bool ?? false)
            guard ipv4 || ipv6 else { throw IOSFileError.invalid("Enable at least one IP protocol") }
            guard let heartbeat = (config["heartbeat"] ?? value["heartbeatInterval"] ?? NSNumber(value: 0)) as? NSNumber,
                  CFGetTypeID(heartbeat) != CFBooleanGetTypeID(), heartbeat.doubleValue.isFinite,
                  heartbeat.doubleValue.rounded() == heartbeat.doubleValue, (0...2147483647).contains(heartbeat.intValue) else {
                throw IOSFileError.invalid("Invalid heartbeat interval")
            }
            value["listen"] = try boolean("listen", value["listen"] as? Bool ?? false)
            protocolValue["ipv4"] = ipv4
            protocolValue["ipv6"] = ipv6
            value["protocol"] = protocolValue
            value["dnsPreferIPv6"] = try boolean("dnsIpv6", value["dnsPreferIPv6"] as? Bool ?? false)
            value["heartbeatInterval"] = heartbeat.intValue
            value["enableKeepAlive"] = try boolean("keepAlive", value["enableKeepAlive"] as? Bool ?? false)
        }
        value["dataRoot"] = (dataRoot ?? directory.appendingPathComponent("data")).path
        value["port"] = port
        browser["enabled"] = false
        value["browserLaunch"] = browser
        if value["listen"] == nil { value["listen"] = false }
        if value["protocol"] == nil { value["protocol"] = ["ipv4": true, "ipv6": false] }
        if value["enableServerPlugins"] == nil { value["enableServerPlugins"] = true }
        try files.write(Data(Yams.dump(object: value).utf8), to: path)
    }

    func ipv4(_ directory: URL) throws -> Bool {
        let location = try locations.acquire(directory)
        defer { withExtendedLifetime(location) {} }
        let files = location.files
        guard let text = String(data: try files.data(directory.appendingPathComponent("config.yaml")), encoding: .utf8),
              let parsed = try Yams.load(yaml: text) as? [String: Any] else {
            throw IOSFileError.invalid("Instance configuration is invalid")
        }
        return (parsed["protocol"] as? [String: Any])?["ipv4"] as? Bool ?? true
    }

    func migrationDataDirectory(_ source: URL, files sourceFiles: IOSManagedFiles, portableBackup: Bool = false) throws -> URL {
        guard try sourceFiles.guardValue(source).isDirectory else { throw IOSFileError.invalid("Migration source is not a directory") }
        var backup = source
        var entries = try sourceFiles.children(backup, limit: 512)
        if !sourceFiles.exists(backup.appendingPathComponent("data")), entries.count == 1,
           try sourceFiles.guardValue(entries[0]).isDirectory,
           sourceFiles.exists(entries[0].appendingPathComponent("data")) {
            backup = entries[0]
            entries = try sourceFiles.children(backup, limit: 512)
        }
        let data = backup.appendingPathComponent("data")
        if portableBackup, sourceFiles.exists(data) {
            guard try sourceFiles.guardValue(data).isDirectory else { throw IOSFileError.invalid("Migration data root is not a directory") }
            return data
        }
        let configuration = backup.appendingPathComponent("config.yaml")
        if sourceFiles.exists(configuration) {
            guard let text = String(data: try sourceFiles.data(configuration), encoding: .utf8),
                  let value = try Yams.load(yaml: text) as? [String: Any] else {
                throw IOSFileError.invalid("The migration source has invalid YAML configuration")
            }
            if let raw = value["dataRoot"] {
                guard let path = raw as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw IOSFileError.invalid("The migration dataRoot is invalid")
                }
                let candidate = path.hasPrefix("/") ? URL(fileURLWithPath: path) : backup.appendingPathComponent(path)
                let checked = try sourceFiles.checked(candidate)
                guard try sourceFiles.guardValue(checked).isDirectory,
                      checked.path == source.path || checked.path.hasPrefix(source.path + "/") else {
                    throw IOSFileError.invalid("Select the external dataRoot directory itself to grant access")
                }
                return checked
            }
        }
        if sourceFiles.exists(data) {
            guard try sourceFiles.guardValue(data).isDirectory else { throw IOSFileError.invalid("Migration data root is not a directory") }
            return data
        }
        let dataOnly = entries.contains { Self.userDataMarkers.contains($0.lastPathComponent) }
            || entries.contains { child in
                (try? sourceFiles.guardValue(child).isDirectory) == true
                    && (sourceFiles.exists(child.appendingPathComponent("settings.json"))
                        || sourceFiles.exists(child.appendingPathComponent("characters"))
                        || child.lastPathComponent == "default-user")
            }
        guard dataOnly, !sourceFiles.exists(backup.appendingPathComponent("server.js")),
              !sourceFiles.exists(backup.appendingPathComponent("node_modules")) else {
            throw IOSFileError.invalid("No user data root was found; select a data directory or backup containing data")
        }
        return backup
    }

    func migrationDataTarget(_ source: URL, files sourceFiles: IOSManagedFiles, dataRoot: URL) throws -> URL {
        let entries = try sourceFiles.children(source, limit: 512)
        let userDirectories = Set(entries.filter { child in
            (try? sourceFiles.guardValue(child).isDirectory) == true
                && (child.lastPathComponent == "default-user"
                    || sourceFiles.exists(child.appendingPathComponent("settings.json"))
                    || sourceFiles.exists(child.appendingPathComponent("characters")))
        }.map(\.path))
        let singleUser = entries.contains {
            Self.userDataMarkers.contains($0.lastPathComponent) && !userDirectories.contains($0.path)
        }
        let nestedUsers = !userDirectories.isEmpty
        guard !singleUser || !nestedUsers else {
            throw IOSFileError.invalid("Ambiguous user data layout; select the data root or a single user directory")
        }
        return singleUser ? dataRoot.appendingPathComponent("default-user") : dataRoot
    }

    func migrate(instance id: String, operation: String, sourcePath: String, targetPath: String?,
                 installPathMode: String? = nil, mode: String, includeSecrets: Bool,
                 preinstall: [String: Any]?, scopedSource: URL? = nil) throws -> URL {
        guard mode == "copy" else {
            throw IOSFileError.invalid("iOS cannot safely persist arbitrary external takeover; use copy migration")
        }
        let location = try location(id, installPath: targetPath, installPathMode: installPathMode, requireExisting: false)
        defer { withExtendedLifetime(location) {} }
        let target = location.directory
        let files = location.files
        guard !files.exists(target), try registry()[id] == nil else { throw IOSFileError.invalid("Migration target already exists") }
        guard try registry().count < 256 else { throw IOSFileError.invalid("Instance registry is full") }
        let source = try IOSInstallationLocations.path(sourcePath)
        guard source.path != target.path, !source.path.hasPrefix(target.path + "/"), !target.path.hasPrefix(source.path + "/") else {
            throw IOSFileError.invalid("Migration source and target must not overlap")
        }
        let sourceFiles: IOSManagedFiles
        if let scoped = scopedSource, scoped.resolvingSymlinksInPath().standardizedFileURL.path == source.path {
            sourceFiles = IOSManagedFiles(root: source)
        } else if source.path.hasPrefix(documents.path + "/") { sourceFiles = self.files }
        else {
            let temporary = fm.temporaryDirectory.resolvingSymlinksInPath()
            sourceFiles = IOSManagedFiles(root: temporary)
        }
        _ = try sourceFiles.checked(source)
        let parent = target.deletingLastPathComponent()
        try files.createDirectory(parent)
        let staging = parent.appendingPathComponent(".sillyclient-staging-\(UUID().uuidString)")
        let runtime = try bundleRuntime()
        try validateRuntime(runtime, files: IOSManagedFiles(root: runtime))
        try fm.copyItem(at: runtime, to: staging)
        var committed = false
        defer { if !committed { try? fm.removeItem(at: files.checked(staging)) } }
        let cancelled = { try NodeRunner.shared.checkCurrent(instance: id, operation: operation) }
        let included: (String) -> Bool = { relative in
            !relative.split(separator: "/").contains(where: {
                $0 == ".git" || $0 == "node_modules"
                    || (!includeSecrets && ($0 == "secrets.json" || $0 == "secrets.json.enc"))
            })
        }
        let imported = parent.appendingPathComponent(".sillyclient-import-\(UUID().uuidString)")
        try files.createExclusiveDirectory(imported)
        defer { try? fm.removeItem(at: files.checked(imported)) }
        let dataSource: URL
        let dataFiles: IOSManagedFiles
        if source.pathExtension.lowercased() == "zip" {
            let sourceGuard = try sourceFiles.guardValue(source)
            guard !sourceGuard.isDirectory, sourceGuard.size <= 256 * 1024 * 1024 else {
                throw IOSFileError.invalid("Migration archive exceeds its compressed limit")
            }
            let archive = imported.appendingPathComponent("source.zip")
            try sourceFiles.copyTree(source, to: archive, destination: files,
                budget: IOSInspectionBudget(maxEntries: 1, maxBytes: 256 * 1024 * 1024), cancelled: cancelled)
            let extracted = imported.appendingPathComponent("extracted")
            try files.createDirectory(extracted)
            try IOSSafeArchive.extract(archive, to: extracted, stripSingleRoot: false, include: included, cancelled: cancelled)
            dataSource = try migrationDataDirectory(extracted, files: files, portableBackup: true)
            dataFiles = files
        } else {
            dataSource = try migrationDataDirectory(source, files: sourceFiles)
            dataFiles = sourceFiles
        }
        let dataTarget = staging.appendingPathComponent("data")
        let copyTarget = try migrationDataTarget(dataSource, files: dataFiles, dataRoot: dataTarget)
        if files.exists(dataTarget) { try fm.removeItem(at: files.checked(dataTarget)) }
        try dataFiles.copyTree(dataSource, to: copyTarget, destination: files, include: included, cancelled: cancelled)
        try updateConfig(staging, port: 8000, config: nil, dataRoot: target.appendingPathComponent("data"), files: files)
        try IOSPreinstaller.install(staging: staging, instanceId: id, selection: preinstall, companion: nil, cancelled: cancelled)
        let token = UUID().uuidString
        try ownership(id, location: location, at: staging, ownershipToken: token)
        try NodeRunner.shared.provisionMutation(instance: id, operation: operation) {
            guard !files.exists(target) else { throw IOSFileError.invalid("Migration target is occupied") }
            try files.move(staging, to: target)
            committed = true
            do { try register(id, location: location, ownershipToken: token) }
            catch { throw IOSFileError.invalid("The copied data was preserved at \(target.path), but registration failed: \(error.localizedDescription)") }
        }
        return target
    }

    func uninstall(_ raw: String, installPath: String? = nil) throws -> [String: Any] {
        let requestedId = try Self.identity(raw)
        try recoverRelocation(requestedId)
        let cleanId = requestedId.hasPrefix("scan-") ? String(requestedId.dropFirst(5)) : requestedId
        if cleanId != requestedId {
            let before = try registry()
            if before[requestedId] == nil, before[cleanId] != nil { try recoverRelocation(cleanId) }
        }
        try NodeRunner.shared.beginMaintenance(instance: requestedId)
        defer { NodeRunner.shared.endMaintenance(instance: requestedId) }
        var records = try registry()
        let id = records[requestedId] == nil && records[cleanId] != nil ? cleanId : requestedId
        if records[id]?["isTakeover"] as? Bool == true {
            try NodeRunner.shared.stoppedMutation(instance: requestedId) {
                records.removeValue(forKey: id)
                try self.files.writeJSON(records, to: self.registryURL)
            }
            return ["success": true, "freedBytes": 0, "instanceId": id]
        }
        let pending = records[id]?["removalPending"] as? Bool == true
        let location: IOSInstallationLocation
        if pending {
            let record = records[id]!
            let target = try recordPath(record)
            let grant = record["grantId"] as? String
            let relativePath = record["grantRelativePath"] as? String
            let requested = try installPath.map { try IOSInstallationLocations.path($0) }
            if let requested, requested.path != target.path, relativePath == nil {
                throw IOSFileError.invalid("The deletion path conflicts with the registered instance location")
            }
            if let grant, let relativePath {
                location = try locations.acquire(grantId: grant, relativePath: relativePath)
            } else {
                location = try locations.acquire(target, grantId: grant)
            }
            if let requested, requested.path != target.path, requested.path != location.directory.path {
                throw IOSFileError.invalid("The deletion path conflicts with the registered instance location")
            }
            try validateLocation(id, location: location, records: records)
        } else {
            location = try self.location(id, installPath: installPath)
            records = try registry()
        }
        defer { withExtendedLifetime(location) {} }
        let source = location.directory
        let managed = location.files
        if !pending {
            let sourceIdentity = try managed.guardValue(source).identity
            if let expected = records[id]?["directoryIdentity"] as? String,
               expected != sourceIdentity && !IOSFileGuard.sameInodeAndBirth(expected, sourceIdentity) {
                throw IOSFileError.invalid("The instance directory changed before deletion; its contents were preserved")
            }
            let legacy = documents.appendingPathComponent(id == "default" ? "SillyTavern" : "instances/\(id)")
            if records[id] == nil, source.path != legacy.path {
                let receipt = try managed.json(source.appendingPathComponent(ownershipName))
                let receiptRoot = receipt["rootIdentity"] as? String ?? ""
                let receiptDir = receipt["directoryIdentity"] as? String ?? ""
                guard receipt["revision"] as? Int == 1, receipt["owner"] as? String == "sillyclient",
                      receipt["instanceId"] as? String == id, receipt["path"] as? String == source.path,
                      receiptRoot == location.rootIdentity || IOSFileGuard.sameInodeAndBirth(receiptRoot, location.rootIdentity),
                      receipt["grantId"] as? String == location.grantId,
                      receiptDir == sourceIdentity || IOSFileGuard.sameInodeAndBirth(receiptDir, sourceIdentity) else {
                    throw IOSFileError.invalid("Uninstall requires a registered or verified launcher-owned instance")
                }
            }
            guard records[id] != nil || records.count < 256 else { throw IOSFileError.invalid("Instance registry is full") }
            var record = try registrationRecord(id, location: location, previous: records[id] ?? [:])
            guard record["directoryIdentity"] as? String == sourceIdentity else {
                throw IOSFileError.invalid("The instance directory changed before deletion; its contents were preserved")
            }
            record["removalPending"] = true
            records[id] = record
            // Persist the original path and identities before a recursive removal can partially succeed.
            try NodeRunner.shared.stoppedMutation(instance: requestedId) {
                try self.files.writeJSON(records, to: registryURL)
            }
        }
        guard let record = records[id], let identity = record["directoryIdentity"] as? String,
              let recordRoot = record["rootIdentity"] as? String,
              recordRoot == location.rootIdentity || IOSFileGuard.sameInodeAndBirth(recordRoot, location.rootIdentity) else {
            throw IOSFileError.invalid("Pending deletion ownership cannot be verified; contents were preserved")
        }
        let checked = try managed.checked(source, allowMissing: true)
        var value = stat()
        if lstat(checked.path, &value) == 0 {
            let current = try managed.guardValue(checked)
            guard current.isDirectory,
                  current.identity == identity || IOSFileGuard.sameInodeAndBirth(identity, current.identity) else {
                throw IOSFileError.invalid("The pending deletion directory was replaced; its contents were preserved")
            }
            try fm.removeItem(at: checked)
        } else {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        try NodeRunner.shared.stoppedMutation(instance: requestedId) {
            // A missing directory also completes a deletion interrupted after removal but before this commit.
            guard lstat(checked.path, &value) != 0 else {
                throw IOSFileError.invalid("The deletion path is still occupied; its registration was retained")
            }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            records.removeValue(forKey: id)
            try self.files.writeJSON(records, to: registryURL)
        }
        return ["success": true, "freedBytes": 0, "instanceId": id]
    }

}
