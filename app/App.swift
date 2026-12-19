import SwiftUI

@main
struct LinkApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("零一畅联", id: "main") {
            Dashboard()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        OperationGate.shared.writing ? .terminateCancel : .terminateNow
    }
}

@MainActor
final class OperationGate {
    static let shared = OperationGate()
    var writing = false
}

// Use the property wrapper even on SDKs that also provide a State macro.
private typealias LocalState<Value> = SwiftUI.State<Value>

struct Dashboard: View {
    @LocalState private var report: Check.Result?
    @LocalState private var operation: Action?
    @LocalState private var notice: String?
    @LocalState private var undoAvailable = Store().exists
    @LocalState private var voice: String?
    @LocalState private var asking = false
    @LocalState private var showVoice = false
    @LocalState private var lastCheck = ""
    private let blue = Color(red: 0.10, green: 0.38, blue: 0.90)

    enum Action: String {
        case check = "正在检测连接…", recommend = "正在判断修复方式…", fix = "正在修复并复测…", undo = "正在恢复设置…", voice = "正在检查听写…"
    }

    private var busy: Bool { operation != nil }
    private var status: String {
        if let action = operation { return action.rawValue }
        return report?.title ?? (notice != nil ? "请先检查设置" : "检查你的网络连接")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("零一畅联").font(.system(size: 21, weight: .bold))
                    Text("01 Link  ·  福大校园网助手").foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Floating.shared.open { if !busy { start(.recommend) } }
                } label: {
                    Label("实时分流",systemImage:"arrow.triangle.branch")
                }.help("查看每个应用的直连、代理线路及实时速率")
                if busy {
                    ProgressView().controlSize(.small)
                } else if !lastCheck.isEmpty {
                    Text("上次检测  " + lastCheck).foregroundStyle(.secondary).font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(status).font(.system(size: 23, weight: .semibold))
                Text(notice ?? report?.detail ?? "连接校园 Wi-Fi，登录校园网，再打开 Clash Verge Rev。")
                    .lineSpacing(3).frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(18).background(blue.opacity(0.085), in: RoundedRectangle(cornerRadius: 15))
            VStack(spacing: 0) {
                row("building.columns", "福大主页和教务处", report?.campus)
                Divider()
                row("globe", "ChatGPT 网页", report?.web)
                Divider()
                row("bubble.left.and.bubble.right", "实时服务网站", report?.realtime)
                Divider()
                row("network", "ChatGPT 默认连接", report?.domain)
                Divider()
                row("point.3.connected.trianglepath.dotted", "IPv6 连接", report?.ipv6)
            }.padding(.horizontal, 15).padding(.vertical, 3)
                .background(.background, in: RoundedRectangle(cornerRadius: 14))
            HStack {
                Button("检测听写") { showVoice = true }.disabled(busy)
                Button("撤销修复") { start(.undo) }.disabled(busy || !undoAvailable)
                Spacer()
                Button("一键检测") { start(.check) }.disabled(busy)
                Button(report?.configured == true ? "已开启" : "一键修复") { asking = true }
                    .buttonStyle(.borderedProminent).tint(blue)
                    .disabled(busy || report?.canRepair != true)
            }.controlSize(.large)
            HStack {
                Text("不会录音，也不会发送聊天内容。").foregroundStyle(.secondary)
                Spacer()
                if let url = URL(string: "https://github.com/XiaoSiKe/01-link#%E5%B8%B8%E8%A7%81%E9%97%AE%E9%A2%98") {
                    Link("使用帮助", destination: url)
                }
            }.font(.callout)
        }
        .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 22).frame(width: 530)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if report == nil && !busy { start(.check) } }
        .onDisappear { Floating.shared.close() }
        .alert("为 ChatGPT 和 Codex 开启专用连接？", isPresented: $asking) {
            Button("取消", role: .cancel) {}
            Button("开启并复测") { start(.fix) }
        } message: {
            Text("会为当前 Wi-Fi 服务设置自动代理，指定网站优先经过本机 Clash。换 Wi-Fi 后仍可能生效，代理不可用时允许直连。不会更换节点。你可以随时撤销。")
        }
        .alert("检查听写和工作空间记录？", isPresented: $showVoice) {
            Button("取消", role: .cancel) {}
            Button("本机检查") { start(.voice) }
        } message: {
            Text("在本机统计最近 15 分钟的 Codex 录音、听写失败和工作空间最近列表加载失败次数。不读取音频，不上传日志。")
        }
        .alert("听写和工作空间 · 最近 15 分钟", isPresented: Binding(get: { voice != nil },
                                                            set: { if !$0 { voice = nil } })) {
            Button("知道了") { voice = nil }
        } message: { Text(voice ?? "") }
    }

    private func row(_ symbol: String, _ label: String, _ ok: Bool?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
            Text(label)
            Spacer()
            if let ok {
                Label(ok ? "可连接" : "需检查", systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(ok ? Color.green : Color.orange)
            } else {
                Text(busy ? "检测中" : "未检测").foregroundStyle(.secondary)
            }
        }.frame(height: 39)
    }

    private func start(_ action: Action) {
        guard !busy else { return }
        operation = action
        OperationGate.shared.writing = action == .fix || action == .undo
        Task { @MainActor in
            defer {
                operation = nil
                OperationGate.shared.writing = false
                undoAvailable = Store().exists
            }
            if action == .voice {
                voice = await Task.detached { Voice.inspect() }.value
                return
            }
            notice = nil
            report = nil
            do {
                if action == .fix {
                    try await Repair.attempt()
                    notice = "已开启并复测。请新建对话，再试一次听写。"
                } else if action == .undo {
                    try await Task.detached { try Repair.live().undo() }.value
                    notice = "已恢复修复前的 Wi-Fi 自动代理设置。"
                }
                let latest = try await Check.run()
                report = latest
                if action == .recommend && latest.canRepair && latest.campus &&
                   (latest.domain == false || latest.ipv6 == false || latest.effective?.port != nil) {
                    asking = true
                }
                lastCheck = Date().formatted(date: .omitted, time: .shortened)
            } catch let issue as Notice {
                notice = issue.message
            } catch {
                notice = "无法保存或读取还原记录，请检查是否有可用磁盘空间。"
            }
        }
    }
}
