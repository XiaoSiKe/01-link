import SwiftUI

@MainActor
private final class LinkWindow: NSPanel {
    var mini = false
    var expand: () -> Void = {}
    private var start: NSPoint?
    private var origin = NSPoint.zero
    private var moved = false

    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown where mini || (point.y > frame.height - 46 && point.x > 45 && point.x < frame.width-126):
            start = NSEvent.mouseLocation
            origin = frame.origin
            moved = false
        case .leftMouseDragged where start != nil:
            guard let start else { return }
            let dx = NSEvent.mouseLocation.x-start.x, dy = NSEvent.mouseLocation.y-start.y
            if moved || hypot(dx,dy) > 3 {
                moved = true
                setFrameOrigin(NSPoint(x:origin.x+dx,y:origin.y+dy))
            }
        case .leftMouseUp where start != nil:
            start = nil
            if mini && !moved { expand() }
            else { fit() }
        default: super.sendEvent(event)
        }
    }

    func fit() {
        guard let area = (screen ?? NSScreen.main)?.visibleFrame.insetBy(dx:5,dy:5) else { return }
        setFrameOrigin(NSPoint(x:max(area.minX,min(frame.minX,area.maxX-frame.width)),
                               y:max(area.minY,min(frame.minY,area.maxY-frame.height))))
    }
}

@MainActor
final class Floating: ObservableObject {
    static let shared = Floating()
    @Published var selected: String?
    @Published var monitoring = false
    @Published var warning: String?
    @Published var mini = false
    private weak var dashboard: NSWindow?
    private let window = LinkWindow(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    private var watch: Task<Void,Never>?
    private var repair: () -> Void = {}

    private init() {
        window.title = "零一畅联 · 实时分流"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        window.appearance = NSAppearance(named:.darkAqua)
        window.expand = { [weak self] in self?.display(false) }
    }

    func open(repair: @escaping () -> Void) {
        self.repair = repair
        dashboard = NSApp.mainWindow ?? NSApp.windows.first { $0.title == "零一畅联" && !($0 is NSPanel) }
        display(false)
    }

    func display(_ minimized: Bool) {
        let area = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:768)
        let anchor = window.isVisible ? NSPoint(x:window.frame.maxX,y:window.frame.maxY)
            : NSPoint(x:area.maxX-22,y:area.midY+185)
        let size = minimized ? CGSize(width:54,height:54) : CGSize(width:372,height:370)
        mini = minimized
        if mini { selected = nil }
        window.mini = mini
        let host = NSHostingView(rootView: FloatingView(model:self))
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(NSRect(x:anchor.x-size.width,y:anchor.y-size.height,width:size.width,height:size.height),display:true)
        window.fit()
        window.invalidateShadow()
        window.orderFrontRegardless()
    }

    func close() {
        stop()
        window.orderOut(nil)
        window.contentView = nil
        selected = nil
        repair = {}
    }

    func showDashboard() {
        dashboard?.deminiaturize(nil)
        dashboard?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        let action = repair
        display(true)
        action()
    }

    private func stop() {
        watch?.cancel()
        watch = nil
        monitoring = false
        warning = nil
    }

    // Monitoring is opt-in for this session. It never changes a user's subscription.
    func toggleMonitoring() {
        if monitoring { stop(); return }
        monitoring = true
        watch = Task { [weak self] in
            var pending: String?
            var shown: String?
            while !Task.isCancelled {
                let issue: String?
                do {
                    let r = try await Check.run()
                    if !r.web || !r.realtime { issue = "本机代理连接异常" }
                    else if !r.campus { issue = "校园网站连接异常" }
                    else if r.domain == false || r.ipv6 == false { issue = "ChatGPT 默认路径异常" }
                    else { issue = nil }
                } catch { issue = "请检查 Clash 服务和规则模式" }
                guard !Task.isCancelled, let self else { return }
                if issue == nil {
                    self.warning = nil
                    shown = nil
                } else if pending != issue {
                    self.warning = nil
                } else if shown != issue {
                    shown = issue
                    self.warning = issue
                    if self.mini { self.display(false) }
                }
                pending = issue
                do { try await Task.sleep(for:.seconds(issue != nil && shown != issue ? 12 : 60)) }
                catch { return }
            }
        }
    }
}

private struct FloatingView: View {
    @ObservedObject var model: Floating
    var body: some View {
        Group {
            if model.mini {
                Image(systemName:model.warning == nil ? "point.3.connected.trianglepath.dotted" : "exclamationmark.circle")
                    .font(.system(size:24,weight:.medium)).frame(width:54,height:54)
                    .help("点击展开实时分流，拖动图标调整位置")
            } else {
                VStack(spacing:0) {
                    HStack(spacing:6) {
                        if model.selected != nil {
                            icon("chevron.left","返回分流列表") { model.selected = nil }
                        } else {
                            Image(systemName:"arrow.triangle.branch").frame(width:23)
                        }
                        Text(model.selected == nil ? "实时分流" : "应用线路").font(.headline)
                        Spacer()
                        icon(model.monitoring ? "bell.fill" : "bell.slash",model.monitoring ? "关闭每分钟检测" : "每分钟检测福大和 ChatGPT，连续失败时提醒") {
                            model.toggleMonitoring()
                        }
                        icon("minus","收起为悬浮图标") { model.display(true) }
                        icon("xmark","关闭面板和后台检测") { model.close() }
                    }.frame(height:30)
                    if let warning = model.warning {
                        HStack {
                            Text(warning).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer()
                            Button("诊断与修复") { model.showDashboard() }.buttonStyle(.bordered)
                        }.font(.caption).frame(height:32)
                    }
                    FlowView(selected:$model.selected)
                }.padding(.horizontal,18).padding(.top,12).padding(.bottom,10).frame(width:372,height:370)
            }
        }
        .foregroundStyle(.white)
        .background(LinearGradient(colors:[Color(white:0.115),Color(white:0.055)],startPoint:.topLeading,endPoint:.bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius:model.mini ? 16 : 22,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:model.mini ? 16 : 22,style:.continuous).strokeBorder(.white.opacity(0.22)))
        .environment(\.colorScheme,.dark)
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:13,weight:.medium)).frame(width:28,height:28).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}
