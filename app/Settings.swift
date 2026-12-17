import Foundation
import Security
import SystemConfiguration

struct Notice: Error, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

struct PAC: Codable, Equatable, Sendable {
    static let enabledKey = "ProxyAutoConfigEnable"
    static let addressKey = "ProxyAutoConfigURLString"
    static let prefix = "data:application/x-ns-proxy-autoconfig;base64,"
    let enabled: Int?
    let address: String?

    init(enabled: Int?, address: String?) {
        self.enabled = enabled
        self.address = address
    }

    init(_ dict: [String: Any]) {
        self.init(enabled: dict[Self.enabledKey] as? Int, address: dict[Self.addressKey] as? String)
    }

    static func make(port: Int) throws -> PAC {
        guard (1...65535).contains(port),
              let file = Bundle.main.url(forResource: "openai", withExtension: "pac"),
              let script = try? String(contentsOf: file, encoding: .utf8),
              script.contains("127.0.0.1:7897") else { throw Notice("请重新下载完整应用。") }
        let body = script.replacingOccurrences(of: "127.0.0.1:7897", with: "127.0.0.1:\(port)")
        return PAC(enabled: 1, address: prefix + Data(body.utf8).base64EncodedString())
    }

    var port: Int? {
        guard let address, address.hasPrefix(Self.prefix),
              let data = Data(base64Encoded: String(address.dropFirst(Self.prefix.count))),
              let body = String(data: data, encoding: .utf8),
              let suffix = body.components(separatedBy: "127.0.0.1:").dropFirst().first,
              let port = Int(suffix.prefix(while: \.isNumber)),
              let known = try? PAC.make(port: port) else { return nil }
        let normalized = body.trimmingCharacters(in: .newlines) + "\n"
        return known.address == Self.prefix + Data(normalized.utf8).base64EncodedString() ? port : nil
    }

    var safe: Bool {
        (enabled == nil || enabled == 0 || enabled == 1) &&
        ((enabled != 1 && (address ?? "").isEmpty) || port != nil)
    }

    func applying(to original: [String: Any]) -> [String: Any] {
        var dict = original
        dict[Self.enabledKey] = enabled
        dict[Self.addressKey] = address
        return dict
    }

    static func isProtected(_ dict: [String: Any]) -> Bool {
        let switches = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoDiscoveryEnable"]
        return switches.contains { (dict[$0] as? Int ?? 0) != 0 } ||
            dict["ProxyAutoConfigJavaScript"] != nil || !PAC(dict).safe
    }
}

struct NetworkState: Equatable, Sendable {
    let service: String
    let pac: PAC
    let protected: Bool
}

struct Backup: Equatable, Codable, Sendable {
    let service: String
    let previous: PAC
    let installed: PAC

    func restore(from state: NetworkState) throws -> PAC {
        guard previous.safe, installed.port != nil, installed.enabled == 1,
              service == state.service, installed == state.pac else {
            throw Notice("网络或设置已变，已保留现状。请检查当前 Wi-Fi 的自动代理配置。")
        }
        return previous
    }

    static func plan(_ state: NetworkState, port: Int, existing: Backup?) throws -> Backup {
        guard !state.protected, state.pac.safe else {
            throw Notice("发现其他代理设置，已保留原样。请先检查 Clash 的系统代理开关。")
        }
        let original = try existing?.restore(from: state) ?? state.pac
        return Backup(service: state.service, previous: original, installed: try PAC.make(port: port))
    }
}

// Compare under the SystemConfiguration lock. Only change the two PAC keys of the
// current Wi-Fi service. Never write a saved full network dictionary over later changes.
enum WiFi {
    static let name = "01 Link"
    private static func read(_ prefs: SCPreferences) throws -> (NetworkState, SCNetworkProtocol, [String: Any]) {
        guard let store = SCDynamicStoreCreate(nil, name as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let id = global["PrimaryService"] as? String,
              let service = SCNetworkServiceCopy(prefs, id as CFString),
              let iface = SCNetworkServiceGetInterface(service),
              SCNetworkInterfaceGetInterfaceType(iface) as String? == "IEEE80211",
              let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
              SCNetworkProtocolGetEnabled(proto) else {
            throw Notice("请先连接 Wi-Fi 并完成校园网登录。暂不改动有线网络或其他网络。")
        }
        let dict = SCNetworkProtocolGetConfiguration(proto) as? [String: Any] ?? [:]
        let state = NetworkState(service: id, pac: PAC(dict), protected: PAC.isProtected(dict))
        return (state, proto, dict)
    }

    static func current() throws -> NetworkState {
        guard let prefs = SCPreferencesCreate(nil, name as CFString, nil) else {
            throw Notice("无法读取 Wi-Fi 设置。")
        }
        return try read(prefs).0
    }

    static func effective() -> [String: Any]? {
        SCDynamicStoreCopyProxies(nil) as? [String: Any]
    }

    static func replace(_ expected: NetworkState, with next: PAC) throws {
        var ref: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &ref) == errAuthorizationSuccess, let ref else {
            throw Notice("未获得系统授权。")
        }
        defer { AuthorizationFree(ref, []) }
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, name as CFString, nil, ref),
              SCPreferencesLock(prefs, false) else {
            throw Notice("未获授权，或网络设置正被占用。请稍后再试。")
        }
        defer { SCPreferencesUnlock(prefs) }
        let (live, proto, dict) = try read(prefs)
        guard expected == live, next.safe else {
            throw Notice("检测后网络设置有变化，请重新检测。")
        }
        guard SCNetworkProtocolSetConfiguration(proto, next.applying(to: dict) as CFDictionary),
              SCPreferencesCommitChanges(prefs) else {
            throw Notice("系统未保存改动。请确认你有修改网络设置的权限。")
        }
        guard SCPreferencesApplyChanges(prefs) else {
            throw Notice("系统没有立即应用设置，请检查 Wi-Fi 的自动代理配置。")
        }
    }
}

struct Store {
    let file: URL

    init(root: URL = URL.applicationSupportDirectory) {
        file = root.appendingPathComponent("01-Link/undo.json")
    }

    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    func load() throws -> Backup? {
        guard exists else { return nil }
        guard let data = try? Data(contentsOf: file),
              let backup = try? JSONDecoder().decode(Backup.self, from: data) else {
            throw Notice("无法读取还原记录，请检查 Wi-Fi 的自动代理配置。")
        }
        return backup
    }

    func save(_ backup: Backup?) throws {
        if let backup {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(backup).write(to: file, options: .atomic)
        } else if exists {
            try FileManager.default.removeItem(at: file)
        }
    }
}

// Keep a durable undo record before the first write, including across a crash.
// Tests inject a memory-only network, never change the test machine's Wi-Fi.
struct Repair {
    let store: Store
    let read: () throws -> NetworkState
    let write: (NetworkState, PAC) throws -> Void

    static func live() -> Repair {
        Repair(store: Store(), read: WiFi.current, write: WiFi.replace)
    }

    func apply(to state: NetworkState, port: Int, verify: () async -> Bool) async throws {
        let old = try store.load()
        let plan = try Backup.plan(state, port: port, existing: old)
        guard try read() == state else { throw Notice("Wi-Fi 设置已变，请重新检测。") }
        try store.save(plan)
        do {
            try write(state, plan.installed)
            guard await verify() else { throw Notice("复测未通过。") }
        } catch {
            // The commit might have succeeded even if applying the change failed.
            guard let live = try? read(), live.service == state.service else {
                throw Notice("网络已切换，已保留还原记录。请连回原 Wi-Fi 后点「撤销修复」。")
            }
            if live.pac == plan.installed {
                do {
                    try write(live, state.pac)
                    guard try read() == state else { throw Notice("请核对设置。") }
                } catch {
                    throw Notice("未能自动还原，已保留备份。请点击「撤销修复」。")
                }
                try store.save(old)
                throw Notice("复测未通过，已恢复原设置。请检查当前线路。")
            }
            if live.pac == state.pac {
                try store.save(old)
                throw error
            }
            throw Notice("代理设置已被其他程序更改，已停止操作并保留备份。")
        }
    }

    func undo() throws {
        guard let backup = try store.load() else { throw Notice("没有待还原的记录。") }
        let state = try read()
        if state.service != backup.service || state.pac != backup.previous {
            let original = try backup.restore(from: state)
            try write(state, original)
            let after = try read()
            guard after.service == state.service, after.pac == original else {
                throw Notice("还原尚未确认，请稍后再试。")
            }
        }
        try store.save(nil)
    }

    static func attempt() async throws {
        let latest = try await Check.run()
        guard latest.canRepair, let state = latest.state else {
            throw Notice(latest.configured ? "专用连接已经开启，未重复修改。" : latest.detail)
        }
        guard try Check.core().port == latest.port else { throw Notice("端口有变化，请重新检测。") }
        try await live().apply(to: state, port: latest.port) {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(300))
                if let dict = WiFi.effective(), PAC(dict).enabled == 1,
                   PAC(dict).port == latest.port, !PAC.isProtected(dict),
                   (try? WiFi.current())?.service == state.service,
                   (try? Check.core())?.port == latest.port {
                    return await Check.systemRequest()
                }
            }
            return false
        }
    }
}
