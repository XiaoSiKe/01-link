import SwiftUI

// 只解码进程归属、连接 ID、实际链路、计数器和规则类型。域名、IP 和规则内容不进入界面模型。
private struct SocketList: Decodable, Sendable {
    let connections: [SocketInfo]?
}

private struct SocketInfo: Decodable, Sendable {
    struct Meta: Decodable, Sendable {
        let process, processPath, network: String?
        var app: String {
            let bundle = (processPath ?? "").split(separator:"/").first { $0.hasSuffix(".app") }
            let label = bundle.map { String($0.dropLast(4)) } ?? process ?? ""
            switch label.lowercased() {
            case "wechat", "weixin", "wechatappex", "wechatappex helper", "weixinappex", "wechat helper": return "微信"
            case "wxwork", "wecom", "wework", "企业微信 helper": return "企业微信"
            case "": return "未识别进程"
            default: return String(label.prefix(72))
            }
        }
    }
    let id: String
    let metadata: Meta
    let upload, download: Int64
    let chains: [String]?
    let rule: String?
    var policy: String {
        switch rule {
        case "ProcessPathRegex","ProcessNameRegex","ProcessName","ProcessPath": "进程规则"
        case "Domain","DomainSuffix","DomainKeyword","DomainRegex","GeoSite": "域名规则"
        case "IPCIDR","IPCIDR6","GeoIP": "IP 规则"
        case "Match": "默认规则"
        default: "其他规则"
        }
    }
}

private enum Direction: String, CaseIterable {
    case all = "全部", direct = "直连", proxy = "代理", other = "其他"
}

private struct PathKey: Hashable, Sendable {
    let app, line: String
    let kind: Direction
    let viaGroup: Bool
    let routeID: Int  // 区分同名或已遮挡的路径，仅本次进程有效
    init(_ socket: SocketInfo) {
        app = socket.metadata.app
        let chain = socket.chains ?? []
        // 以具体连接的第一跳为准，切换后旧连接可能和自动组当前选择不同。
        routeID = chain.hashValue
        viaGroup = chain.count > 1
        switch chain.first {
        case "DIRECT":
            kind = .direct; line = "本机直连"
        case "REJECT", "REJECT-DROP":
            kind = .other; line = "已拦截"
        case nil, "", "PASS", "COMPATIBLE", "GLOBAL":
            kind = .other; line = "待确认"
        default:
            kind = .proxy
            line = Self.nodeLabel(chain[0])
        }
    }
    // 仅在实时页展示昵称。疑似地址、链接、长令牌或不可见字符统一遮挡。
    static func nodeLabel(_ name: String) -> String {
        let blocked = #"(?i)([/:@?&=%#\\]|(?:\d{1,3}\.){3}\d{1,3}|[a-z\d.-]+\.[a-z]{2,}|[a-z\d_-]{20,}|[\x00-\x1f\x7f])"#
        guard name.count <= 48, name.range(of:blocked,options:.regularExpression) == nil
            else { return "名称已隐藏" }
        return name
    }
    var label: String { kind == .proxy ? "代理 · " + line : line }
}

private struct Activity: Identifiable, Sendable {
    let id: PathKey
    var connections = 0
    var tcp = 0
    var udp = 0
    var up = 0.0, down = 0.0
    var policies = Set<String>()
}

private struct Meter {
    struct Bytes {
        var up: Double = 0
        var down: Double = 0
    }
    struct Interval {
        let time: Double
        let seconds: Double
        let traffic: [PathKey:Bytes]
    }
    var live: [Activity] = []
    var recent: [Interval] = []
    var sampled = false
    var failed = false
    var time = ""
    private var previous: [String:Bytes] = [:]
    private var stamp: Double?
    var ready: Bool { !recent.isEmpty }

    mutating func receive(_ sockets: [SocketInfo]?) {
        let now = ProcessInfo.processInfo.systemUptime
        sampled = true
        failed = sockets == nil
        guard let sockets else {
            previous.removeAll()
            recent.removeAll()
            stamp = nil
            live.removeAll()
            return
        }
        let elapsed = now - (stamp ?? now)
        let valid = elapsed > 0 && elapsed < 5
        var rows: [PathKey:Activity] = [:], deltas: [PathKey:Bytes] = [:], next: [String:Bytes] = [:]
        for conn in sockets {
            let key = PathKey(conn)
            var row = rows[key] ?? Activity(id:key)
            row.connections += 1
            if conn.metadata.network == "tcp" { row.tcp += 1 }
            if conn.metadata.network == "udp" { row.udp += 1 }
            row.policies.insert(conn.policy)
            let counts = Bytes(up:Double(conn.upload),down:Double(conn.download))
            next[conn.id] = counts
            if valid {
                let old = previous[conn.id] ?? Bytes()
                let u = max(0,counts.up-old.up), d = max(0,counts.down-old.down)
                row.up += u/elapsed
                row.down += d/elapsed
                deltas[key, default:Bytes()].up += u
                deltas[key, default:Bytes()].down += d
            }
            rows[key] = row
        }
        previous = next
        stamp = now
        if valid {
            recent.removeAll { now - $0.time > 60 }
            recent.append(Interval(time:now,seconds:elapsed,traffic:deltas))
        } else { recent.removeAll() }
        live = rows.values.sorted { a,b in
            if a.id.app != b.id.app {
                if a.id.app == "微信" || b.id.app == "未识别进程" { return true }
                if b.id.app == "微信" || a.id.app == "未识别进程" { return false }
                return a.id.app.localizedStandardCompare(b.id.app) == .orderedAscending
            }
            if a.id.kind != b.id.kind { return a.id.kind == .direct || b.id.kind == .other }
            if a.id.line != b.id.line { return a.id.line < b.id.line }
            return a.id.routeID < b.id.routeID
        }
        time = Date().formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute().second())
    }

    static func fetch() -> [SocketInfo]? {
        let socket = "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
        guard let data = Check.curl(["--unix-socket",socket,"--noproxy","*","-f","--max-time","2",
                                     "--max-filesize","16777216","http://localhost/connections"]),
              let list = try? JSONDecoder().decode(SocketList.self,from:data) else { return nil }
        return list.connections ?? []
    }
}

private typealias FlowState<T> = SwiftUI.State<T>
struct FlowView: View {
    @Binding var selected: String?
    @FlowState private var meter = Meter()
    @FlowState private var filter = Direction.all
    @FlowState private var paused = false
    private let muted = Color(white:0.69)

    private func bytes(_ n: Double) -> String {
        if n >= 1_000_000 { return String(format:"%.1f MB",n/1_000_000) }
        if n >= 1000 { return String(format:n < 10000 ? "%.1f KB" : "%.0f KB",n/1000) }
        return "\(Int(n.rounded())) B"
    }
    private func rate(_ n: Double) -> String { meter.ready ? bytes(n) + "/s" : "—" }
    private func count(_ kind: Direction) -> Int {
        meter.live.filter { kind == .all || kind == $0.id.kind }.reduce(0) { $0 + $1.connections }
    }

    var body: some View {
        VStack(spacing: 7) {
            if meter.failed {
                Spacer()
                Image(systemName:"exclamationmark.circle").font(.title2)
                Text("无法读取 Clash 连接").font(.headline)
                Text("请确认 Clash 正在运行，恢复后自动刷新。").foregroundStyle(muted).font(.caption)
                Spacer()
            } else if let app = selected {
                detail(app)
            } else {
                list
            }
            HStack(spacing:5) {
                Circle().fill(paused ? muted : .white).frame(width:5,height:5)
                Text(meter.failed ? "等待重新连接" : paused ? "已暂停" : "实时")
                if !meter.failed { Text(meter.time).monospacedDigit() }
                Spacer()
                Text("仅 Clash 可见连接")
                Button { paused.toggle() } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill").frame(width:24,height:24)
                }.buttonStyle(.plain).accessibilityLabel(paused ? "继续刷新" : "暂停刷新")
            }.font(.system(size:11)).foregroundStyle(muted)
        }
        .padding(.top,9)
        .task(id: paused) {
            guard !paused else { return }
            while !Task.isCancelled {
                let records = await Task.detached(priority:.utility) { Meter.fetch() }.value
                guard !Task.isCancelled else { return }
                meter.receive(records)
                do { try await Task.sleep(for:.milliseconds(selected == nil ? 950 : 475)) }
                catch { return }
            }
        }
    }

    private var list: some View {
        let rows = meter.live.filter { filter == .all || filter == $0.id.kind }
        return VStack(spacing: 7) {
            HStack(spacing: 4) {
                ForEach(Direction.allCases, id:\.self) { kind in
                    if kind != .other || count(kind) > 0 || filter == .other {
                        Button {
                            filter = kind
                        } label: {
                            Text("\(kind.rawValue) \(count(kind))").font(.system(size:11.5,weight:.semibold))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth:.infinity).frame(height:28)
                                .foregroundStyle(filter == kind ? Color.black : Color.white)
                                .background(filter == kind ? Color.white : .white.opacity(0.065),in:RoundedRectangle(cornerRadius:8))
                        }.buttonStyle(.plain).help("按连接数筛选")
                    }
                }
            }
            if rows.isEmpty {
                Spacer()
                Text(meter.sampled ? "当前没有相符的连接" : "读取本机连接…").foregroundStyle(muted)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows) { row in
                            Button { selected = row.id.app } label: {
                                VStack(spacing: 4) {
                                    HStack(spacing: 5) {
                                        Text(row.id.app).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength:2)
                                        Text(row.id.label).font(.system(size:11.5,weight:.medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth:180,alignment:.trailing)
                                        Image(systemName:"chevron.right").font(.system(size:9)).foregroundStyle(muted)
                                    }
                                    HStack(spacing: 10) {
                                        Text("↑ " + rate(row.up))
                                        Text("↓ " + rate(row.down))
                                        Spacer()
                                        Text((row.id.viaGroup ? "策略组 · " : "") + "\(row.connections) 条")
                                    }.font(.system(size:11)).monospacedDigit().foregroundStyle(muted)
                                }.padding(.vertical,7).padding(.horizontal,3).contentShape(Rectangle())
                            }.buttonStyle(.plain).help("查看" + row.id.app + "的全部线路及上传量")
                            Divider().opacity(0.6)
                        }
                    }.padding(.trailing,7)
                }.id(filter)
            }
        }
    }

    private func detail(_ app: String) -> some View {
        let active = meter.live.filter { $0.id.app == app }
        let archived = Set(meter.recent.flatMap { $0.traffic.keys }.filter { $0.app == app })
        let keys = Set(active.map(\.id)).union(archived).sorted { a,b in
            if a.line == b.line { return a.routeID < b.routeID }
            return a.line < b.line
        }
        return VStack(alignment:.leading,spacing:8) {
            HStack(spacing:6) {
                Text(app).lineLimit(1).truncationMode(.middle).font(.system(size:16,weight:.semibold))
                Spacer()
                Text("\(active.reduce(0) { $0+$1.connections }) 条连接").foregroundStyle(muted).font(.caption)
            }
            HStack(spacing:12) {
                Text("↑ " + rate(active.reduce(0) { $0+$1.up }))
                Text("↓ " + rate(active.reduce(0) { $0+$1.down }))
            }.monospacedDigit().font(.system(size:15,weight:.medium))
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    if keys.isEmpty { Text("当前没有可见连接").foregroundStyle(muted) }
                    ForEach(keys,id:\.self) { key in
                        path(key,active.first { $0.id == key })
                    }
                    Text("近 60 秒按打开分流页后的采样估算。极短连接可能漏计，应用流量包含其他操作。")
                        .font(.system(size:11)).foregroundStyle(muted).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6)
            }
        }
    }

    private func path(_ key: PathKey, _ row: Activity?) -> some View {
        let samples = meter.recent
        let sent = samples.reduce(0.0) { $0 + ($1.traffic[key]?.up ?? 0) }
        let peak = samples.map { ($0.traffic[key]?.up ?? 0) / $0.seconds }.max() ?? 0
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(key.label).fontWeight(.semibold).lineLimit(2)
                Spacer()
                Text(row == nil ? "已结束" : key.viaGroup ? "经策略组" : "")
                    .font(.caption).foregroundStyle(muted)
            }
            if let row {
                Text("TCP \(row.tcp)  ·  UDP \(row.udp)  ·  " + row.policies.sorted().joined(separator:" / ")).foregroundStyle(muted)
                Text("↑ " + rate(row.up) + "     ↓ " + rate(row.down)).monospacedDigit()
            }
            Text("近 60 秒上传 " + bytes(sent) + "   峰值 " + rate(peak)).lineLimit(1).minimumScaleFactor(0.8)
        }.font(.system(size:12)).padding(11)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:11))
    }
}
