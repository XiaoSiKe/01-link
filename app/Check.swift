import Foundation

// Restrict requests to fixed public test paths. Ignore user curl configuration,
// cookies and environment proxies. Never print the controller's response.
enum Check {
    struct Core: Decodable, Sendable {
        struct Tun: Decodable { let enable: Bool }
        let mode: String
        let port: Int
        let tun: Tun?
        enum CodingKeys: String, CodingKey { case mode, tun, port = "mixed-port" }
    }

    static func curl(_ args: [String]) -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-q", "-s", "--max-time", "8", "--connect-timeout", "5"] + args
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    static func query(_ endpoint: String) -> Data? {
        let socket = "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
        return curl(["--unix-socket", socket, "--noproxy", "*", "-f", "--max-filesize", "1048576",
                     "http://localhost/" + endpoint])
    }

    static func core() throws -> Core {
        guard let data = query("configs"), let core = try? JSONDecoder().decode(Core.self, from: data) else {
            throw Notice("请打开 Clash Verge Rev，确认「设置」里的服务模式已开启，再点一键检测。")
        }
        guard core.mode == "rule" else { throw Notice("请在 Clash Verge Rev 的代理页面选择「规则」，再试一次。") }
        guard (1...65535).contains(core.port) else { throw Notice("请先在 Clash Verge Rev 中开启混合端口。") }
        return core
    }

    static func test(_ path: String, status: Int, proxy: Int? = nil, address: String? = nil) -> Bool {
        var args = ["-o", "/dev/null", "-w", "%{http_code}", "--max-filesize", "1048576"]
        if let proxy {
            args += ["--noproxy", "", "--proxy", "http://127.0.0.1:\(proxy)"]
        } else {
            args += ["--noproxy", "*"]
        }
        if let address { args += ["--resolve", "chatgpt.com:443:[\(address)]"] }
        guard let data = curl(args + ["https://" + path]) else { return false }
        return String(decoding: data, as: UTF8.self) == String(status)
    }

    static func isPublicV6(_ value: String) -> Bool {
        var address = in6_addr()
        guard inet_pton(AF_INET6, value, &address) == 1 else { return false }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        return bytes[0] & 0xe0 == 0x20 && !bytes.starts(with: [0x20, 1, 0, 2]) &&
               !bytes.starts(with: [0x20, 1, 0x0d, 0xb8]) && !bytes.starts(with: [0x20, 2])
    }

    static func realIPv6() -> Bool? {
        guard let data = query("dns/query?name=chatgpt.com&type=AAAA"),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["Answer"] as? [[String: Any]] else { return nil }
        let ips = answers.filter { $0["type"] as? Int == 28 }
            .compactMap { $0["data"] as? String }.filter(isPublicV6)
        guard !ips.isEmpty else { return nil }
        return ips.prefix(2).allSatisfy { test("chatgpt.com/robots.txt", status: 200, address: $0) }
    }

    static func systemRequest() async -> Bool {
        guard let url = URL(string: "https://chatgpt.com/robots.txt") else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(from: url)
            return (response as? HTTPURLResponse)?.statusCode == 200 && response.url == url
        } catch { return false }
    }

    struct Result: Sendable {
        let port: Int
        let campus, web, realtime: Bool
        let domain, ipv6: Bool?
        let state: NetworkState?
        let effective: PAC?
        let occupied: Bool

        var configured: Bool { !occupied && effective?.enabled == 1 && effective?.port == port }
        var canRepair: Bool { web && realtime && state != nil && !occupied && !configured }
        var title: String {
            if !web || !realtime { return "先检查 Clash 线路" }
            if !campus { return "请检查校园网登录" }
            if configured { return "专用连接已开启" }
            if occupied { return "保留了你的代理设置" }
            if state == nil { return "请连接 Wi-Fi" }
            if domain != true || ipv6 == false || effective?.port != nil || state?.pac.port != nil { return "可以尝试一键修复" }
            return "常用网站连接正常"
        }
        var detail: String {
            if !web || !realtime { return "Clash 未能连通测试网站。请先确认订阅可用，换一条可用线路后再测。" }
            if !campus { return "请用浏览器打开福大主页，确认校园网已登录。教务处临时维护也会影响检测。" }
            if configured {
                if ipv6 == false || domain == false { return "普通连接仍有异常。请新开对话试用，部分应用可能不使用系统代理。" }
                return "请新开对话，试说一句话。停止录音后，看看输入框里有没有文字。"
            }
            if occupied { return "检测到其他代理，未覆盖它。如果是学校或单位提供的设置，请先联系管理员。" }
            if state == nil { return "一键修复只支持正在使用的 Wi-Fi 网络服务。" }
            if domain != true || ipv6 == false { return "本机 Clash 可以访问 ChatGPT。修复会让支持系统代理的应用优先使用这条连接。" }
            if effective?.port != nil || state?.pac.port != nil { return "Clash 的端口或自动代理开关已变。可更新专用连接。" }
            return "如果新对话或听写仍会中断，可以尝试修复。使用正常时无需改动。"
        }
    }

    static func run() async throws -> Result {
        let core = try core()
        let tunneled = core.tun?.enable == true
        async let home = test("www.fzu.edu.cn/", status: 200)
        async let school = test("jwch.fzu.edu.cn/", status: 200)
        async let web = test("chatgpt.com/robots.txt", status: 200, proxy: core.port)
        async let realtime = test("ws.chatgpt.com/", status: 404, proxy: core.port)
        async let domain: Bool? = tunneled ? test("chatgpt.com/robots.txt", status: 200) : nil
        async let ipv6 = tunneled ? realIPv6() : nil
        let sites = await (home, school, web, realtime, domain, ipv6)
        let state = try? WiFi.current()
        let effective = WiFi.effective()
        return Result(port: core.port, campus: sites.0 && sites.1, web: sites.2, realtime: sites.3,
                      domain: sites.4, ipv6: sites.5, state: state, effective: effective.map(PAC.init),
                      occupied: state?.protected == true || effective.map(PAC.isProtected) != false)
    }
}
