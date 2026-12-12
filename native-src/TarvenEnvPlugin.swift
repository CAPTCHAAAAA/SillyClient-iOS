import Foundation
import Capacitor
import UIKit
import WebKit
import UniformTypeIdentifiers

@objc(TarvenEnvPlugin)
public final class TarvenEnvPlugin: CAPPlugin, CAPBridgedPlugin, UIDocumentPickerDelegate {
    public let identifier = "TarvenEnv"
    public let jsName = "TarvenEnv"
    private let io = DispatchQueue(label: "com.sillyclient.instance-io", qos: .userInitiated)
    private let store = IOSInstanceStore.shared
    private var pendingPickerCall: CAPPluginCall?
    private var pendingPickerAction = ""
    private var pendingInstanceId = ""
    private weak var activePickerController: UIDocumentPickerViewController?
    private var retainedPickerController: UIDocumentPickerViewController?
    private var pickerDismissTimer: DispatchSourceTimer?
    private var pickerDetachedTicks = 0
    private var pendingExportCleanupURL: URL?
    private var scopedDirectories: [String: URL] = [:]
    private var scopedDirectoryOrder: [String] = []
    private var viewSession: (String, URL, Bool)?
    private var pendingViewSession: (String, URL, Bool)?
    private var viewGeneration: UInt64 = 0
    deinit {
        pickerDismissTimer?.cancel()
        pickerDismissTimer = nil
        for directory in scopedDirectories.values { directory.stopAccessingSecurityScopedResource() }
        if let cleanup = pendingExportCleanupURL { try? FileManager.default.removeItem(at: cleanup) }
    }

    public var pluginMethods: [CAPPluginMethod] {
        var names = [
            "getPlatform", "getAppVersion", "getStatus", "getSafeInsets", "scanInstances",
            "provisionAndStart", "enterImmersive", "openExternalUrl", "exitImmersive", "returnToTavern",
            "closeTavern", "stop", "getLogs", "fetchReleases", "getInstanceInfo", "pingUrl",
            "getContentOpenMode", "setContentOpenMode", "setRemoteBasicAuth", "getRemoteBasicAuthStatus",
            "clearRemoteBasicAuth", "pickDirectory", "pickImage", "pickZipFile", "saveTextFile",
            "readTextFile", "migrateInstance", "sendCommand", "reloadTavern", "clearWebViewData",
            "setPullToRefresh", "getRenderEngineSettings", "setRenderEngineSettings",
            "uninstallInstance", "cleanGarbage", "deleteGarbageItem", "openFilesApp",
            "setSecret", "getSecret", "deleteSecret", "checkUpdate", "scanInstanceMaintenance",
            "applyInstanceMaintenance", "listInstanceMaintenanceRecovery", "restoreInstanceMaintenance",
            "checkLegacyInstances", "renameInstance", "relocateInstance",
            "setInstancePassword", "verifyInstancePassword", "hasInstancePassword",
            "clearInstancePassword", "listInstancePasswordStatus",
            "getAppSettings", "setInstancesRoot", "exportInstance",
            "inspectImportArchive", "importInstanceData"
        ]
        #if DEBUG
        names.append("dismissPickerForTesting")
        #endif
        return names.map { CAPPluginMethod(name: $0, returnType: CAPPluginReturnPromise) }
    }

    public override func load() {
        super.load()
        NodeRunner.shared.setEventHandlers(log: { [weak self] id, operation, line in
            self?.notifyListeners("log", data: IOSRuntimeEvents.log(instance: id, operation: operation, line: line))
        }, status: { [weak self] state in
            DispatchQueue.main.async {
                guard let self = self, let value = IOSRuntimeEvents.mode(state, current: NodeRunner.shared.status,
                    remoteActive: self.viewSession?.2 == true || self.pendingViewSession?.2 == true) else { return }
                self.notifyListeners("mode", data: value)
            }
        })
    }
    private func perform(_ call: CAPPluginCall, _ body: @escaping () throws -> [String: Any]) {
        io.async {
            do { call.resolve(try body()) }
            catch { call.reject(error.localizedDescription) }
        }
    }
    private func id(_ call: CAPPluginCall) throws -> String { try IOSInstanceStore.identity(call.getString("instanceId")) }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.11.0" }
    @objc func getPlatform(_ call: CAPPluginCall) {
        call.resolve(["platform": "ios", "externalTakeoverSupported": false, "arbitraryRuntimeVersionsSupported": false])
    }
    @objc func getAppVersion(_ call: CAPPluginCall) { call.resolve(["version": version]) }
    @objc func getStatus(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let local = NodeRunner.shared.status
            if local["instanceId"] != nil { call.resolve(local) }
            else if let session = self.viewSession, session.2 {
                call.resolve(["serverReady": false, "mode": "remote", "url": session.1.absoluteString,
                    "instanceId": session.0, "tavernRunning": true])
            } else { call.resolve(local) }
        }
    }
    @objc func getSafeInsets(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let window = UIApplication.shared.windows.first { $0.isKeyWindow }
            let insets = window?.safeAreaInsets ?? .zero
            let scale = window?.screen.scale ?? UIScreen.main.scale
            call.resolve(["top": insets.top * scale, "bottom": insets.bottom * scale,
                "left": insets.left * scale, "right": insets.right * scale])
        }
    }
    @objc func scanInstances(_ call: CAPPluginCall) { perform(call) { ["instances": try self.store.records()] } }
    @objc func getInstanceInfo(_ call: CAPPluginCall) { perform(call) { try self.store.info(self.id(call)) } }

    private func password(_ call: CAPPluginCall, _ key: String) throws -> String? {
        guard call.options[key] == nil || call.getString(key) != nil else {
            throw IOSFileError.invalid("Access passwords must be strings")
        }
        return call.getString(key)
    }
    @objc func setInstancePassword(_ call: CAPPluginCall) {
        perform(call) { try IOSInstanceAccessLock.shared.set(instanceId: self.id(call),
            password: self.password(call, "password"), oldPassword: self.password(call, "oldPassword")) }
    }
    @objc func verifyInstancePassword(_ call: CAPPluginCall) {
        perform(call) {
            guard let password = try self.password(call, "password") else {
                throw IOSFileError.invalid("An access password is required")
            }
            return ["valid": try IOSInstanceAccessLock.shared.verify(instanceId: self.id(call), password: password)]
        }
    }
    @objc func hasInstancePassword(_ call: CAPPluginCall) {
        perform(call) { ["hasPassword": try IOSInstanceAccessLock.shared.has(instanceId: self.id(call))] }
    }
    @objc func clearInstancePassword(_ call: CAPPluginCall) {
        perform(call) { try IOSInstanceAccessLock.shared.clear(instanceId: self.id(call),
            oldPassword: self.password(call, "oldPassword")) }
    }
    @objc func listInstancePasswordStatus(_ call: CAPPluginCall) {
        perform(call) { try IOSInstanceAccessLock.shared.list().mapValues { $0 as Any } }
    }

    private func reserveLocal(instance: String, operation: String) throws {
        guard viewSession?.2 != true, pendingViewSession?.2 != true else {
            throw IOSFileError.invalid("Close the current remote Tavern before preparing a local instance")
        }
        try NodeRunner.shared.reserve(instance: instance, operation: operation)
        viewGeneration += 1
        pendingViewSession = nil
        viewSession = nil
    }
    @objc func provisionAndStart(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                let instance = try self.id(call)
                let operation = try IOSInstanceStore.identity(call.getString("operationId") ?? UUID().uuidString)
                let port = call.getInt("port") ?? 8000
                let current = NodeRunner.shared.status
                if current["serverReady"] as? Bool == true, current["instanceId"] as? String == instance {
                    NodeRunner.shared.updateOperation(instance: instance, operation: operation)
                    let location = try? self.store.location(instance, installPath: call.getString("installPath"), installPathMode: call.getString("installPathMode"), requireExisting: false)
                    if (call.getObject("config")?["keepAlive"] as? Bool) == true { KeepAliveService.shared.start() }
                    else { KeepAliveService.shared.stop() }
                    self.notifyListeners("ready", data: ["ready": true, "instanceId": instance,
                        "operationId": operation, "port": current["port"] ?? port, "url": current["url"] ?? ""])
                    call.resolve(["ready": true, "instanceId": instance, "operationId": operation,
                        "installPath": location?.directory.path ?? "", "installPathMode": "exact"])
                    return
                }
                try self.reserveLocal(instance: instance, operation: operation)
                self.io.async {
                    do {
                        try self.store.recoverRelocation(instance, operation: operation)
                        try NodeRunner.shared.checkCurrent(instance: instance, operation: operation)
                        self.notifyListeners("progress", data: ["instanceId": instance, "operationId": operation,
                            "percent": 10, "stage": "Preparing the pinned iOS runtime"])
                        let location = try self.store.location(instance, installPath: call.getString("installPath"), installPathMode: call.getString("installPathMode"), requireExisting: false)
                        let directory = try self.store.prepare(instance: instance, operation: operation,
                            version: call.getString("version"), localZip: call.getString("localZipPath"),
                            installPath: call.getString("installPath"), installPathMode: call.getString("installPathMode"), port: port, config: call.getObject("config"),
                            preinstall: call.getObject("preinstall"), companion: call.getObject("companionPreset"),
                            createIntent: call.getBool("createIntent") ?? false,
                            onProgress: { percent, stage in
                                self.notifyListeners("progress", data: ["instanceId": instance, "operationId": operation,
                                    "percent": percent, "stage": stage])
                            })
                        NodeRunner.shared.startPrepared(instance: instance, operation: operation, server: directory,
                            data: directory.appendingPathComponent("data"), config: directory.appendingPathComponent("config.yaml"),
                            location: location, port: port, ipv4: try self.store.ipv4(directory)) { result in
                                DispatchQueue.main.async {
                                    switch result {
                                    case .success(let status):
                                        let current = NodeRunner.shared.status
                                        guard current["serverReady"] as? Bool == true,
                                              current["instanceId"] as? String == instance,
                                              current["operationId"] as? String == operation else {
                                            call.reject("The ready response belongs to an obsolete local session")
                                            return
                                        }
                                        if (call.getObject("config")?["keepAlive"] as? Bool) == true { KeepAliveService.shared.start() }
                                        else { KeepAliveService.shared.stop() }
                                        self.notifyListeners("ready", data: ["ready": true, "instanceId": instance,
                                            "operationId": operation, "port": port, "url": status["url"] ?? ""])
                                        call.resolve(["ready": true, "instanceId": instance, "operationId": operation,
                                            "installPath": directory.path, "installPathMode": "exact"])
                                    case .failure(let error): call.reject(error.localizedDescription)
                                    }
                                }
                            }
                    } catch {
                        NodeRunner.shared.failProvision(instance: instance, operation: operation, error: error)
                        call.reject(error.localizedDescription)
                    }
                }
            } catch { call.reject(error.localizedDescription) }
        }
    }

    private func show(instance: String, url: URL, remote: Bool, hint: Bool = true,
                      completion: @escaping (Result<Void, Error>) -> Void) {
        do {
            guard pendingViewSession == nil else { throw IOSFileError.invalid("A Tavern view is already opening") }
            if remote {
                guard NodeRunner.shared.status["instanceId"] == nil else {
                    throw IOSFileError.invalid("Stop the current local operation before opening a remote Tavern")
                }
            }
            viewGeneration += 1
            let generation = viewGeneration
            if UserDefaults.standard.string(forKey: "contentOpenMode") == "browser" {
                pendingViewSession = (instance, url, remote)
                UIApplication.shared.open(url, options: [:]) { opened in
                    guard self.viewGeneration == generation else {
                        completion(.failure(IOSFileError.invalid("The browser response belongs to an obsolete Tavern session")))
                        return
                    }
                    self.pendingViewSession = nil
                    guard opened else {
                        completion(.failure(IOSFileError.invalid("System browser could not open this Tavern")))
                        return
                    }
                    if !remote {
                        let current = NodeRunner.shared.status
                        guard current["serverReady"] as? Bool == true, current["instanceId"] as? String == instance,
                              let currentURL = URL(string: current["url"] as? String ?? ""),
                              IOSNavigationPolicy.sameOrigin(currentURL, url) else {
                            completion(.failure(IOSFileError.invalid("The local Tavern stopped while its browser was opening")))
                            return
                        }
                    }
                    TavernViewController.shared.clearTavernSession()
                    self.viewSession = (instance, url, remote)
                    completion(.success(()))
                }
                return
            }
            let auth = remote ? try IOSRemoteCredentials.read(instance, for: url) : nil
            guard TavernViewController.shared.enterImmersive(url: url, showGestureHint: hint, localSession: !remote,
                username: auth?.0, password: auth?.1) else { throw IOSFileError.invalid("Tavern WebView is not available") }
            viewSession = (instance, url, remote)
            completion(.success(()))
        } catch { completion(.failure(error)) }
    }
    private func completeView(_ call: CAPPluginCall, _ result: Result<Void, Error>) {
        switch result {
        case .success: call.resolve(["success": true])
        case .failure(let error): call.reject(error.localizedDescription)
        }
    }
    @objc func enterImmersive(_ call: CAPPluginCall) {
        guard call.getString("instanceId") != nil else { openExternalUrl(call); return }
        DispatchQueue.main.async {
            do {
                let instance = try self.id(call)
                let url = try IOSNavigationPolicy.validatedURL(call.getString("url") ?? "")
                guard self.pendingViewSession == nil else { throw IOSFileError.invalid("A Tavern view is already opening") }
                let initial = NodeRunner.shared.status
                let operation = initial["operationId"] as? String
                let hint = call.getBool("showGestureHint") ?? true
                self.viewGeneration += 1
                let generation = self.viewGeneration
                // Reserve the slot while Files providers resolve their bookmarks on the IO queue.
                self.pendingViewSession = (instance, url, initial["instanceId"] == nil)
                self.io.async {
                    let lookup = Result { try self.store.isLocalInstance(instance) }
                    DispatchQueue.main.async {
                        guard self.viewGeneration == generation else {
                            call.reject("The lookup belongs to an obsolete Tavern session")
                            return
                        }
                        self.pendingViewSession = nil
                        do {
                            let local = try lookup.get()
                            if local {
                                let status = NodeRunner.shared.status
                                guard status["serverReady"] as? Bool == true, status["instanceId"] as? String == instance,
                                      status["operationId"] as? String == operation,
                                      let current = URL(string: status["url"] as? String ?? ""),
                                      IOSNavigationPolicy.sameOrigin(current, url) else {
                                    throw IOSFileError.invalid("The requested local Tavern session is not ready")
                                }
                            }
                            self.show(instance: instance, url: url, remote: !local, hint: hint) {
                                self.completeView(call, $0)
                            }
                        } catch { call.reject(error.localizedDescription) }
                    }
                }
            } catch { call.reject(error.localizedDescription) }
        }
    }
    @objc func openExternalUrl(_ call: CAPPluginCall) {
        do {
            let url = try IOSNavigationPolicy.validatedURL(call.getString("url") ?? "")
            DispatchQueue.main.async {
                UIApplication.shared.open(url, options: [:]) { opened in
                    if opened { call.resolve(["success": true]) } else { call.reject("System browser could not open this URL") }
                }
            }
        } catch { call.reject(error.localizedDescription) }
    }
    @objc func exitImmersive(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if self.pendingViewSession != nil {
                self.viewGeneration += 1
                self.pendingViewSession = nil
            }
            TavernViewController.shared.exitImmersive()
            call.resolve(["success": true])
        }
    }
    @objc func returnToTavern(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                let status = NodeRunner.shared.status
                if status["serverReady"] as? Bool == true, let instance = status["instanceId"] as? String,
                   let url = URL(string: status["url"] as? String ?? "") {
                    self.show(instance: instance, url: url, remote: false) { self.completeView(call, $0) }
                } else if let session = self.viewSession, session.2 {
                    self.show(instance: session.0, url: session.1, remote: true) { self.completeView(call, $0) }
                } else {
                    throw IOSFileError.invalid("No ready Tavern session exists")
                }
            } catch { call.reject(error.localizedDescription) }
        }
    }
    @objc func closeTavern(_ call: CAPPluginCall) { stop(call) }
    @objc func stop(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if NodeRunner.shared.status["instanceId"] == nil,
               let remote = self.pendingViewSession ?? self.viewSession, remote.2 {
                if call.getString("operationId") != nil
                    || (call.getString("instanceId") != nil && call.getString("instanceId") != remote.0) {
                    call.reject("The requested remote session is no longer current"); return
                }
                self.viewGeneration += 1
                self.pendingViewSession = nil
                self.viewSession = nil
                TavernViewController.shared.clearTavernSession()
                call.resolve(["success": true])
                return
            }
            let generation = self.viewGeneration
            NodeRunner.shared.stop(instance: call.getString("instanceId"), operation: call.getString("operationId")) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        if self.viewGeneration == generation {
                            self.viewGeneration += 1
                            self.pendingViewSession = nil
                            self.viewSession = nil
                            TavernViewController.shared.clearTavernSession()
                        }
                        if NodeRunner.shared.status["serverReady"] as? Bool != true { KeepAliveService.shared.stop() }
                        call.resolve(["success": true])
                    case .failure(let error): call.reject(error.localizedDescription)
                    }
                }
            }
        }
    }
    @objc func getLogs(_ call: CAPPluginCall) {
        call.resolve(["logs": NodeRunner.shared.getLogs(limit: call.getInt("limit") ?? 200, instance: call.getString("instanceId"))])
    }
    @objc func sendCommand(_ call: CAPPluginCall) {
        let command = (call.getString("text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let current = NodeRunner.shared.status
        let message: String
        switch command {
        case "status": message = "iOS NodeMobile: \(current["state"] ?? "unknown"), port \(current["port"] ?? 0)"
        case "gc": NodeRunner.shared.triggerGarbageCollection(); message = "Host and worker garbage collection requested"
        case "help": message = "Supported iOS commands: status, gc, help"
        default: call.reject("Arbitrary shell commands are unsupported on iOS"); return
        }
        NodeRunner.shared.appendLog(message, instance: current["instanceId"] as? String ?? "runtime",
                                    operation: current["operationId"] as? String ?? "")
        call.resolve(["success": true])
    }
    @objc func reloadTavern(_ call: CAPPluginCall) {
        let ignoreCache = call.getBool("ignoreCache") ?? false
        DispatchQueue.main.async {
            if TavernViewController.shared.reloadTavern(ignoreCache: ignoreCache) {
                call.resolve(["success": true, "reloaded": true])
            } else {
                call.resolve(["success": false, "reloaded": false, "reason": "no-tavern-open"])
            }
        }
    }
    @objc func setPullToRefresh(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if TavernViewController.shared.setPullToRefresh(call.getBool("enabled") ?? false) { call.resolve(["success": true]) }
            else { call.reject("Tavern WebView is unavailable") }
        }
    }
    @objc func getRenderEngineSettings(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let settings = TavernViewController.shared.renderSettings
            call.resolve([
                "immersiveColor": settings.immersiveColor,
                "colorExtractionMode": settings.colorExtractionMode,
                "clickEffect": settings.clickEffect
            ])
        }
    }
    @objc func setRenderEngineSettings(_ call: CAPPluginCall) {
        let immersive = call.getBool("immersiveColor") ?? true
        let mode = call.getString("colorExtractionMode") ?? "realtime"
        let click = call.getBool("clickEffect") ?? true
        let newSettings = TavernViewController.RenderSettings(
            immersiveColor: immersive,
            colorExtractionMode: mode,
            clickEffect: click
        )
        DispatchQueue.main.async {
            TavernViewController.shared.renderSettings = newSettings
            call.resolve(["success": true])
        }
    }
    @objc func clearWebViewData(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.viewGeneration += 1
            let generation = self.viewGeneration
            self.pendingViewSession = nil
            self.viewSession = nil
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                if self.viewGeneration == generation { TavernViewController.shared.clearTavernSession() }
                call.resolve(["success": true])
            }
        }
    }
    @objc func getContentOpenMode(_ call: CAPPluginCall) {
        call.resolve(["mode": UserDefaults.standard.string(forKey: "contentOpenMode") ?? "webview"])
    }
    @objc func setContentOpenMode(_ call: CAPPluginCall) {
        guard let mode = call.getString("mode"), ["webview", "browser"].contains(mode) else { call.reject("Invalid content open mode"); return }
        UserDefaults.standard.set(mode, forKey: "contentOpenMode")
        call.resolve(["mode": mode])
    }
    @objc func setRemoteBasicAuth(_ call: CAPPluginCall) {
        perform(call) {
            let instance = try self.id(call)
            try IOSRemoteCredentials.save(instance, username: call.getString("username") ?? "", password: call.getString("password"))
            return ["configured": true, "username": call.getString("username") ?? ""]
        }
    }
    @objc func getRemoteBasicAuthStatus(_ call: CAPPluginCall) {
        perform(call) { try IOSRemoteCredentials.status(self.id(call)) }
    }
    @objc func clearRemoteBasicAuth(_ call: CAPPluginCall) {
        io.async {
            do {
                let instance = try self.id(call)
                try IOSRemoteCredentials.clear(instance)
                DispatchQueue.main.async {
                    if let current = self.viewSession, current.2, current.0 == instance {
                        TavernViewController.shared.clearRemoteCredentials()
                    }
                    call.resolve(["success": true])
                }
            } catch { call.reject(error.localizedDescription) }
        }
    }
    @objc func pingUrl(_ call: CAPPluginCall) {
        do {
            let url = try IOSNavigationPolicy.validatedURL(call.getString("url") ?? "")
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 5
            let suppliedUsername = call.getString("username")
            let suppliedPassword = call.getString("password")
            guard (suppliedUsername == nil) == (suppliedPassword == nil) else {
                throw IOSFileError.invalid("Supply both username and password when verifying new credentials")
            }
            let stored = suppliedUsername == nil
                ? try call.getString("instanceId").flatMap { try IOSRemoteCredentials.read($0, for: url) } : nil
            let username = suppliedUsername ?? stored?.0
            let password = suppliedPassword ?? stored?.1
            if let username = username, let password = password {
                request.setValue("Basic " + Data("\(username):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            }
            IOSBoundedHTTP.send(request, maximumBytes: 65536) { result in
                let code: Int
                switch result {
                case .success(let response): code = response.0.statusCode
                case .failure:
                    call.resolve(["online": false, "statusCode": 0, "authRequired": false, "error": "Connection failed"])
                    return
                }
                if (200..<300).contains(code),
                   let username = suppliedUsername, let password = suppliedPassword {
                    do { try IOSRemoteCredentials.recordVerifiedPreflight(url: url, username: username, password: password) }
                    catch { call.reject(error.localizedDescription); return }
                }
                call.resolve(["online": (200..<300).contains(code), "statusCode": code,
                    "authRequired": code == 401, "error": ""])
            }
        } catch { call.reject(error.localizedDescription) }
    }
    private func releases(_ path: String, completion: @escaping (Result<Any, Error>) -> Void) {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(path)")!)
        request.timeoutInterval = 15
        request.setValue("SillyClient-iOS/\(version)", forHTTPHeaderField: "User-Agent")
        IOSBoundedHTTP.send(request, maximumBytes: 2 * 1024 * 1024) { result in
            do {
                let (response, bytes) = try result.get()
                guard response.statusCode == 200 else {
                    throw IOSFileError.invalid("Release metadata could not be retrieved")
                }
                completion(.success(try JSONSerialization.jsonObject(with: bytes)))
            } catch { completion(.failure(error)) }
        }
    }
    @objc func fetchReleases(_ call: CAPPluginCall) {
        perform(call) { ["releases": try self.store.supportedReleases()] }
    }
    @objc func checkUpdate(_ call: CAPPluginCall) {
        releases("CAPTCHAAAAA/SillyClient/releases/latest") { result in
            switch result {
            case .success(let value):
                guard let metadata = value as? [String: Any], let raw = metadata["tag_name"] as? String else {
                    call.reject("Application release metadata is invalid"); return
                }
                let latest = raw.replacingOccurrences(of: "^v+", with: "", options: .regularExpression)
                call.resolve(["currentVersion": self.version, "latestVersion": latest,
                    "updateAvailable": self.version.compare(latest, options: .numeric) == .orderedAscending,
                    "releaseUrl": metadata["html_url"] ?? "", "publishedAt": metadata["published_at"] ?? ""])
            case .failure(let error): call.reject(error.localizedDescription)
            }
        }
    }
    @objc func migrateInstance(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                let instance = try self.id(call)
                let operation = try IOSInstanceStore.identity(call.getString("operationId") ?? UUID().uuidString)
                guard let source = call.getString("sourcePath") else { throw IOSFileError.invalid("Migration source is required") }
                try self.reserveLocal(instance: instance, operation: operation)
                let scoped = self.scopedDirectories.removeValue(forKey: source)
                self.scopedDirectoryOrder.removeAll { $0 == source }
                self.io.async {
                    defer { scoped?.stopAccessingSecurityScopedResource() }
                    do {
                        let target = try self.store.migrate(instance: instance, operation: operation, sourcePath: source,
                            targetPath: call.getString("targetPath"), installPathMode: call.getString("installPathMode"),
                            mode: call.getString("mode") ?? "copy",
                            includeSecrets: call.getBool("includeSecrets") ?? false, preinstall: call.getObject("preinstall"),
                            scopedSource: scoped)
                        NodeRunner.shared.stop(instance: instance, operation: operation) { _ in
                            call.resolve(["success": true, "instanceId": instance, "targetPath": target.path])
                        }
                    } catch {
                        NodeRunner.shared.failProvision(instance: instance, operation: operation, error: error)
                        call.reject(error.localizedDescription)
                    }
                }
            } catch { call.reject(error.localizedDescription) }
        }
    }
    @objc func uninstallInstance(_ call: CAPPluginCall) {
        perform(call) {
            let id = try self.id(call)
            var result = try self.store.uninstall(id, installPath: call.getString("installPath"))
            guard let removedId = result["instanceId"] as? String else {
                result["warning"] = "Instance removed; its canonical ID was not returned, so access locks were preserved"
                return result
            }
            do { try IOSInstanceAccessLock.shared.remove(instanceId: removedId) }
            catch { result["warning"] = "Instance removed; its access lock could not be cleared from Keychain" }
            return result
        }
    }
    @objc func scanInstanceMaintenance(_ call: CAPPluginCall) { perform(call) { try IOSInstanceMaintenance.shared.scan(self.id(call)) } }
    @objc func applyInstanceMaintenance(_ call: CAPPluginCall) {
        perform(call) {
            guard let scan = call.getString("scanId"), let items = call.getArray("items") as? [[String: Any]] else {
                throw IOSFileError.invalid("A maintenance plan and exact selections are required")
            }
            return try IOSInstanceMaintenance.shared.apply(instance: self.id(call), scanId: scan, selections: items)
        }
    }
    @objc func listInstanceMaintenanceRecovery(_ call: CAPPluginCall) { perform(call) { try IOSInstanceMaintenance.shared.list(self.id(call)) } }
    @objc func restoreInstanceMaintenance(_ call: CAPPluginCall) {
        perform(call) {
            guard let recovery = call.getString("recoveryId"), let token = call.getString("token") else {
                throw IOSFileError.invalid("A recovery identity and token are required")
            }
            return try IOSInstanceMaintenance.shared.restore(instance: self.id(call), recovery: recovery, token: token)
        }
    }
    @objc func cleanGarbage(_ call: CAPPluginCall) {
        guard call.getBool("dryRun") == true else { call.reject("Use stopped-instance maintenance for supported cleanup"); return }
        call.resolve(["items": [], "totalBytes": 0, "warnings": ["Global garbage deletion is unsupported on iOS"]])
    }
    @objc func deleteGarbageItem(_ call: CAPPluginCall) { call.reject("Arbitrary path deletion is unsupported; use a maintenance token") }
    @objc func setSecret(_ call: CAPPluginCall) { call.reject("Generic secret access is unsupported; use secure remote authentication") }
    @objc func getSecret(_ call: CAPPluginCall) { call.reject("Generic secret access is unsupported; credentials are never returned to JavaScript") }
    @objc func deleteSecret(_ call: CAPPluginCall) { call.reject("Use clearRemoteBasicAuth for managed credentials") }
    @objc func openFilesApp(_ call: CAPPluginCall) {
        let instancesDir = store.documents.appendingPathComponent("instances", isDirectory: true)
        try? FileManager.default.createDirectory(at: instancesDir, withIntermediateDirectories: true)
        var components = URLComponents()
        components.scheme = "shareddocuments"
        components.path = store.documents.path
        guard let url = components.url else { call.reject("Files URL could not be constructed"); return }
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { opened in
                if opened { call.resolve(["success": true]) } else { call.reject("Files app could not open the Documents directory") }
            }
        }
    }

    private func stopPickerDismissMonitor() {
        pickerDismissTimer?.cancel()
        pickerDismissTimer = nil
        pickerDetachedTicks = 0
    }

    private func startPickerDismissMonitor(for picker: UIDocumentPickerViewController, call: CAPPluginCall) {
        stopPickerDismissMonitor()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // Wait >= 0.5s after detachment before treating a silent dismissal as missing delegate delivery.
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self, weak picker] in
            guard let self else { return }
            guard self.pendingPickerCall === call else {
                self.stopPickerDismissMonitor()
                return
            }
            if let picker,
               picker.presentingViewController != nil || picker.isBeingPresented || picker.isBeingDismissed {
                self.pickerDetachedTicks = 0
                return
            }
            self.pickerDetachedTicks += 1
            if self.pickerDetachedTicks >= 2 {
                NSLog("[TarvenEnvPlugin] picker dismissed without delegate callback action=%@", self.pendingPickerAction)
                self.cancelPendingPicker(
                    message: "PICKER_DISMISSED_WITHOUT_RESULT",
                    code: "PICKER_DISMISSED_WITHOUT_RESULT"
                )
            }
        }
        pickerDismissTimer = timer
        timer.resume()
    }

    private func takePendingPicker() -> (call: CAPPluginCall?, action: String, instanceId: String) {
        stopPickerDismissMonitor()
        let call = pendingPickerCall
        let action = pendingPickerAction
        let instance = pendingInstanceId
        pendingPickerCall = nil
        pendingPickerAction = ""
        pendingInstanceId = ""
        activePickerController = nil
        retainedPickerController = nil
        return (call, action, instance)
    }

    private func dismissPickerIfNeeded(_ controller: UIDocumentPickerViewController) {
        DispatchQueue.main.async {
            if controller.presentingViewController != nil && !controller.isBeingDismissed {
                NSLog("[TarvenEnvPlugin] forcing picker dismissal")
                controller.dismiss(animated: true)
            }
        }
    }

    private func cleanupPendingExport() {
        guard let url = pendingExportCleanupURL else { return }
        pendingExportCleanupURL = nil
        try? FileManager.default.removeItem(at: url)
    }

    private func cancelPendingPicker(message: String = "PICKER_CANCELLED", code: String? = "PICKER_CANCELLED") {
        let (call, _, _) = takePendingPicker()
        cleanupPendingExport()
        call?.reject(message, code)
    }

    private func activePresentationRoot() -> UIViewController? {
        if let bridgeVC = self.bridge?.viewController, bridgeVC.viewIfLoaded?.window != nil {
            return bridgeVC.viewIfLoaded?.window?.rootViewController ?? bridgeVC
        }
        let shared = TavernViewController.shared
        if shared.viewIfLoaded?.window != nil {
            return shared
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.flatMap { $0.windows }.first { !$0.isHidden }
        return keyWindow?.rootViewController ?? self.bridge?.viewController ?? shared
    }

    private func rememberScopedDirectory(_ selected: URL, at path: String) {
        if let previous = scopedDirectories.removeValue(forKey: path) {
            previous.stopAccessingSecurityScopedResource()
            scopedDirectoryOrder.removeAll { $0 == path }
        }
        while scopedDirectories.count >= 8, !scopedDirectoryOrder.isEmpty {
            let oldest = scopedDirectoryOrder.removeFirst()
            scopedDirectories.removeValue(forKey: oldest)?.stopAccessingSecurityScopedResource()
        }
        scopedDirectories[path] = selected
        scopedDirectoryOrder.append(path)
    }

    private func presentPicker(_ call: CAPPluginCall, action: String, types: [UTType], exporting: URL? = nil, cleanupDirectory: URL? = nil, allowTransitionRetry: Bool = true) {
        DispatchQueue.main.async {
            var topPresenter = self.activePresentationRoot()
            var dismissingPicker: UIDocumentPickerViewController?
            while let presented = topPresenter?.presentedViewController {
                if let picker = presented as? UIDocumentPickerViewController {
                    if picker.isBeingDismissed {
                        dismissingPicker = picker
                        break
                    }
                    call.reject("Another picker is active")
                    if let cleanupDirectory { try? FileManager.default.removeItem(at: cleanupDirectory) }
                    return
                }
                if presented.isBeingDismissed { break }
                topPresenter = presented
            }
            if let dismissing = dismissingPicker {
                guard allowTransitionRetry else {
                    call.reject("Another picker is active")
                    if let cleanupDirectory { try? FileManager.default.removeItem(at: cleanupDirectory) }
                    return
                }
                if let coordinator = dismissing.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { _ in
                        self.presentPicker(call, action: action, types: types, exporting: exporting, cleanupDirectory: cleanupDirectory, allowTransitionRetry: false)
                    }
                } else {
                    DispatchQueue.main.async {
                        self.presentPicker(call, action: action, types: types, exporting: exporting, cleanupDirectory: cleanupDirectory, allowTransitionRetry: false)
                    }
                }
                return
            }
            if self.pendingPickerCall != nil {
                if self.activePickerController?.presentingViewController == nil && self.activePickerController?.isBeingPresented == false {
                    self.cancelPendingPicker()
                } else {
                    call.reject("Another picker is active")
                    if let cleanupDirectory { try? FileManager.default.removeItem(at: cleanupDirectory) }
                    return
                }
            }
            guard let presenter = topPresenter, presenter.view.window != nil else {
                call.reject("Another picker is active or the presenter is unavailable")
                if let cleanupDirectory { try? FileManager.default.removeItem(at: cleanupDirectory) }
                return
            }
            let isFolder = types.contains(.folder) || action == "dir" || action == "installDir"
            let picker = exporting.map { UIDocumentPickerViewController(forExporting: [$0], asCopy: true) }
                ?? (isFolder
                    ? UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
                    : UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true))
            picker.delegate = self
            picker.allowsMultipleSelection = false
            picker.shouldShowFileExtensions = true
            // Keep UIKit's default presentation style and internal sheet delegate intact so XPC dismissal callbacks are delivered reliably.
            picker.modalPresentationStyle = .automatic
            if picker.modalPresentationStyle == .popover, let popover = picker.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            if #available(iOS 14.0, *) {
                try? FileManager.default.createDirectory(at: self.store.documents, withIntermediateDirectories: true)
                let defaultInstallRoot = self.store.documents.appendingPathComponent("instances", isDirectory: true)
                if isFolder {
                    try? FileManager.default.createDirectory(at: defaultInstallRoot, withIntermediateDirectories: true)
                }
                if action == "installDir" {
                    let configured = UserDefaults.standard.string(forKey: "configuredInstancesRoot")?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let conf = configured, !conf.isEmpty {
                        let candidate = URL(fileURLWithPath: conf, isDirectory: true).standardizedFileURL
                        if IOSInstallationLocations.contains(self.store.documents, candidate),
                           FileManager.default.fileExists(atPath: candidate.path) {
                            picker.directoryURL = candidate
                        } else {
                            picker.directoryURL = defaultInstallRoot
                        }
                    } else {
                        picker.directoryURL = defaultInstallRoot
                    }
                }
            }
            self.pendingPickerCall = call
            self.pendingPickerAction = action
            self.pendingInstanceId = call.getString("instanceId") ?? "default"
            self.activePickerController = picker
            self.retainedPickerController = picker
            self.pendingExportCleanupURL = cleanupDirectory
            NSLog("[TarvenEnvPlugin] presenting picker action=%@ presenter=%@", action, String(describing: type(of: presenter)))
            presenter.present(picker, animated: true)
            self.startPickerDismissMonitor(for: picker, call: call)
        }
    }
    @objc func pickDirectory(_ call: CAPPluginCall) {
        guard call.getString("purpose") == nil || ["installation", "source"].contains(call.getString("purpose") ?? "") else {
            call.reject("Unsupported directory picker purpose"); return
        }
        presentPicker(call, action: call.getString("purpose") == "installation" ? "installDir" : "dir", types: [.folder])
    }
    @objc func pickZipFile(_ call: CAPPluginCall) { presentPicker(call, action: "zip", types: [.zip]) }
    @objc func pickImage(_ call: CAPPluginCall) {
        do { _ = try id(call); presentPicker(call, action: "image", types: [.image]) }
        catch { call.reject(error.localizedDescription) }
    }
    @objc func readTextFile(_ call: CAPPluginCall) {
        if let path = call.getString("path") {
            perform(call) {
                let url = try self.store.files.checked(URL(fileURLWithPath: path))
                guard let content = String(data: try self.store.files.data(url, maximum: 2 * 1024 * 1024), encoding: .utf8) else {
                    throw IOSFileError.invalid("Text file is not valid UTF-8")
                }
                return ["content": content, "fileName": url.lastPathComponent]
            }
        } else { presentPicker(call, action: "readText", types: [.json, .plainText, .text]) }
    }
    @objc func saveTextFile(_ call: CAPPluginCall) {
        io.async {
            do {
            guard let content = call.getString("content"), content.utf8.count <= 2 * 1024 * 1024,
                  let name = call.getString("fileName"), name.count <= 160, name != "." && name != "..",
                  name.range(of: "^[A-Za-z0-9_. -]+$", options: .regularExpression) != nil else {
                throw IOSFileError.invalid("Invalid or oversized text export")
            }
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let files = IOSManagedFiles(root: root)
            let directory = root.appendingPathComponent("sillyclient-export-\(UUID().uuidString)")
            try files.createDirectory(directory)
            let target = directory.appendingPathComponent(name)
            try files.write(Data(content.utf8), to: target, replace: false)
            self.presentPicker(call, action: "save", types: [], exporting: target, cleanupDirectory: directory)
            } catch { DispatchQueue.main.async { call.reject(error.localizedDescription) } }
        }
    }
    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        NSLog("[TarvenEnvPlugin] didPickDocumentsAt count=%ld", urls.count)
        let (takenCall, action, instance) = takePendingPicker()
        dismissPickerIfNeeded(controller)
        guard let call = takenCall, let selected = urls.first else {
            cleanupPendingExport()
            takenCall?.reject("No file was selected")
            return
        }
        if action == "save" {
            cleanupPendingExport()
            call.resolve(["success": true])
            return
        }
        // Acquire security scope synchronously before returning to UIKit so remote picker XPC
        // teardown cannot revoke transient folder/file grants before io.async executes.
        let preScoped = selected.startAccessingSecurityScopedResource()
        NSLog("[TarvenEnvPlugin] didPickDocumentsAt action=%@ preScoped=%@ path=%@", action, preScoped ? "true" : "false", selected.path)
        if action == "installDir" {
            io.async {
                defer { if preScoped { selected.stopAccessingSecurityScopedResource() } }
                do {
                    let root = try self.store.locations.select(selected)
                    let result: [String: Any] = ["name": root.lastPathComponent, "path": root.path, "installPathMode": "root",
                        "runtimeLocation": "selected", "persistentAuthorization": true]
                    UserDefaults.standard.set(root.path, forKey: "configuredInstancesRoot")
                    DispatchQueue.main.async { call.resolve(result) }
                } catch {
                    let message = error.localizedDescription
                    NSLog("[TarvenEnvPlugin] installDir selection failed: %@", message)
                    DispatchQueue.main.async { call.reject(message) }
                }
            }
            return
        }
        if action == "dir" {
            io.async {
                var releaseScope = true
                defer { if preScoped && releaseScope { selected.stopAccessingSecurityScopedResource() } }
                do {
                    let coordinator = NSFileCoordinator(filePresenter: nil)
                    var coordinationError: NSError?
                    var accessorError: Error?
                    var resolvedSource: URL?
                    coordinator.coordinate(readingItemAt: selected, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
                        do {
                            let candidate = coordinatedURL.resolvingSymlinksInPath().standardizedFileURL
                            let guardValue = try IOSManagedFiles(root: candidate).guardValue(candidate)
                            guard guardValue.isDirectory else { throw IOSFileError.invalid("Select a directory") }
                            resolvedSource = candidate
                        } catch {
                            accessorError = error
                        }
                    }
                    if let error = coordinationError ?? accessorError { throw error }
                    guard let source = resolvedSource else {
                        throw IOSFileError.invalid("The file provider did not provide an authorized directory URL")
                    }
                    if preScoped { releaseScope = false }
                    DispatchQueue.main.async {
                        if preScoped { self.rememberScopedDirectory(selected, at: source.path) }
                        call.resolve(["name": source.lastPathComponent, "path": source.path])
                    }
                } catch {
                    let message = error.localizedDescription
                    NSLog("[TarvenEnvPlugin] dir selection failed: %@", message)
                    DispatchQueue.main.async { call.reject(message) }
                }
            }
            return
        }
        io.async {
            defer { if preScoped { selected.stopAccessingSecurityScopedResource() } }
            do {
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var coordinationError: NSError?
                var accessorError: Error?
                var payload: [String: Any]?
                coordinator.coordinate(readingItemAt: selected, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
                    do {
                        let source = coordinatedURL.resolvingSymlinksInPath().standardizedFileURL
                        let sourceFiles = IOSManagedFiles(root: source.deletingLastPathComponent())
                        if action == "readText" {
                            guard let content = String(data: try sourceFiles.data(source, maximum: 2 * 1024 * 1024), encoding: .utf8) else {
                                throw IOSFileError.invalid("Text file is not valid UTF-8")
                            }
                            payload = ["content": content, "fileName": source.lastPathComponent]
                            return
                        }
                        let maximum = action == "image" ? 16 * 1024 * 1024 : 256 * 1024 * 1024
                        let sourceGuard = try sourceFiles.guardValue(source)
                        guard !sourceGuard.isDirectory, sourceGuard.size >= 0, sourceGuard.size <= maximum else {
                            throw IOSFileError.invalid("Selected file exceeds its size limit")
                        }
                        let root = action == "image" ? self.store.documents
                            : FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                        let files = IOSManagedFiles(root: root)
                        let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension
                        let destination = action == "image" ? root.appendingPathComponent("covers/\(try IOSInstanceStore.identity(instance))-\(UUID().uuidString).\(ext)")
                            : root.appendingPathComponent("sillyclient-import-\(UUID().uuidString).zip")
                        try files.createDirectory(destination.deletingLastPathComponent())
                        try sourceFiles.copyTree(source, to: destination, destination: files,
                                                 budget: IOSInspectionBudget(maxEntries: 1, maxBytes: Int64(maximum)))
                        payload = ["path": destination.path, "url": destination.absoluteString, "sizeBytes": sourceGuard.size]
                    } catch {
                        accessorError = error
                    }
                }
                if let error = coordinationError ?? accessorError { throw error }
                guard let resolvedPayload = payload else { throw IOSFileError.invalid("No file was selected") }
                DispatchQueue.main.async { call.resolve(resolvedPayload) }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { call.reject(message) }
            }
        }
    }
    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        NSLog("[TarvenEnvPlugin] documentPickerWasCancelled action=%@", pendingPickerAction)
        cancelPendingPicker()
        dismissPickerIfNeeded(controller)
    }
    @objc func checkLegacyInstances(_ call: CAPPluginCall) {
        perform(call) { ["instances": try self.store.legacyInstances()] }
    }
    @objc func renameInstance(_ call: CAPPluginCall) {
        perform(call) {
            let id = try self.id(call)
            guard let newName = call.getString("newName"),
                  call.options["installPath"] == nil || call.getString("installPath") != nil else {
                throw IOSFileError.invalid("An instance name and an optional valid source path are required")
            }
            return try self.store.rename(instanceId: id, newName: newName, installPath: call.getString("installPath"))
        }
    }
    @objc func relocateInstance(_ call: CAPPluginCall) {
        perform(call) {
            let id = try self.id(call)
            let targetPath = call.getString("targetPath")
            guard (call.options["targetPath"] == nil || targetPath != nil),
                  call.options["installPath"] == nil || call.getString("installPath") != nil else {
                throw IOSFileError.invalid("Relocation paths must be absolute local path strings")
            }
            return try self.store.relocate(instanceId: id, targetPath: targetPath, installPath: call.getString("installPath"))
        }
    }
    @objc func getAppSettings(_ call: CAPPluginCall) {
        try? FileManager.default.createDirectory(at: self.store.documents, withIntermediateDirectories: true)
        let defaultRoot = self.store.documents.appendingPathComponent("instances", isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        let configured = UserDefaults.standard.string(forKey: "configuredInstancesRoot")?.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [String: Any] = [
            "defaultInstancesRoot": defaultRoot.path,
            "documentsRoot": self.store.documents.path,
        ]
        if let conf = configured, !conf.isEmpty {
            if let rootURL = try? IOSInstallationLocations.path(conf),
               let location = try? self.store.locations.acquire(rootURL) {
                withExtendedLifetime(location) {}
                result["configuredInstancesRoot"] = location.directory.path
            } else {
                UserDefaults.standard.removeObject(forKey: "configuredInstancesRoot")
            }
        }
        if result["configuredInstancesRoot"] == nil {
            result["configuredInstancesRoot"] = defaultRoot.path
        }
        call.resolve(result)
    }
    @objc func setInstancesRoot(_ call: CAPPluginCall) {
        let raw = call.getString("path")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path = raw, !path.isEmpty {
            UserDefaults.standard.set(path, forKey: "configuredInstancesRoot")
            call.resolve(["instancesRoot": path, "configured": true])
        } else {
            UserDefaults.standard.removeObject(forKey: "configuredInstancesRoot")
            call.resolve(["instancesRoot": NSNull(), "configured": false])
        }
    }
    @objc func inspectImportArchive(_ call: CAPPluginCall) {
        perform(call) {
            guard let archivePath = call.getString("archivePath"), !archivePath.isEmpty else {
                throw IOSFileError.invalid("Archive path is required")
            }
            let summary = try IOSSafeArchive.inspectArchive(URL(fileURLWithPath: archivePath))
            return summary.dictionary
        }
    }
    @objc func importInstanceData(_ call: CAPPluginCall) {
        perform(call) {
            let instanceId = try self.id(call)
            guard let archivePath = call.getString("archivePath"), !archivePath.isEmpty else {
                throw IOSFileError.invalid("Archive path is required")
            }
            let running = NodeRunner.shared.status["instanceId"] as? String
            guard running != instanceId else {
                throw IOSFileError.invalid("实例正在运行，请先停止实例后再导入数据")
            }
            let location = try self.store.location(instanceId, installPath: call.getString("installPath"), requireExisting: true)
            let includeOptional = call.getBool("includeOptional") ?? false
            let outcome = try IOSSafeArchive.importArchiveData(URL(fileURLWithPath: archivePath), targetDir: location.directory, includeOptional: includeOptional)
            return ["imported": outcome.imported, "bytes": outcome.bytes, "skipped": outcome.skipped]
        }
    }
    @objc func exportInstance(_ call: CAPPluginCall) {
        perform(call) {
            let instanceId = try self.id(call)
            let running = NodeRunner.shared.status["instanceId"] as? String
            guard running != instanceId else {
                throw IOSFileError.invalid("实例正在运行，请先停止实例后再导出数据")
            }
            let location = try self.store.location(instanceId, installPath: call.getString("installPath"), requireExisting: true)
            let directory = location.directory
            let destinationURL: URL
            if let targetZipPath = call.getString("targetZipPath"), !targetZipPath.isEmpty {
                destinationURL = URL(fileURLWithPath: targetZipPath)
            } else {
                let exportsDir = self.store.documents.appendingPathComponent("Exports")
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                formatter.locale = Locale(identifier: "en_US_POSIX")
                let stamp = formatter.string(from: Date())
                destinationURL = exportsDir.appendingPathComponent("\(directory.lastPathComponent)-\(stamp).zip")
            }
            let bytes = try IOSSafeArchive.exportInstanceDirectory(directory, destinationURL: destinationURL)
            return ["path": destinationURL.path, "bytes": bytes]
        }
    }
    #if DEBUG
    @objc func dismissPickerForTesting(_ call: CAPPluginCall) {
        guard ProcessInfo.processInfo.arguments.contains("--sillyclient-test") else { call.reject("Test harness is not enabled"); return }
        DispatchQueue.main.async {
            let picker = self.activePickerController
            self.cancelPendingPicker(message: "Test cancelled the picker", code: nil)
            if let picker { picker.dismiss(animated: false) }
            else { self.activePresentationRoot()?.dismiss(animated: false) }
            call.resolve(["dismissed": true])
        }
    }
    #endif
}
