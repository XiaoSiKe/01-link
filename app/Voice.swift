import Foundation

enum Voice {
    struct Summary {
        var starts = 0, audio = 0, stops = 0, failures = 0, closed = 0
        var workspace = 0, workspaceClosed = 0, stageFailures = 0
        private var attempts: [String: Set<String>] = [:]
        private let required: Set<String> = ["first_audio", "recording_started", "stop_requested", "completed"]
        var complete: Int {
            attempts.values.filter {
                required.isSubset(of: $0) && $0.isDisjoint(with: ["cancelled", "failed"])
            }.count
        }

        mutating func add(_ line: Substring, from start: String, to end: String) {
            guard let marker = line.range(of: " [electron-message-handler] ") else { return }
            let prefix = String(line[..<marker.lowerBound])
            guard prefix.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z \w+$"#,
                               options: .regularExpression) != nil else { return }
            let time = prefix.prefix(19)
            guard time >= start, time <= end else { return }
            let event = line[marker.upperBound...]
            if event.hasPrefix("dictation.startup ") {
                let fields = event.split(separator: " ")
                if fields.contains("stage=recording_started") { starts += 1 }
                if fields.contains("stage=first_audio") { audio += 1 }
                if fields.contains("stage=stop_requested") { stops += 1 }
                if fields.contains("stage=failed") { stageFailures += 1 }
                guard let field = fields.first(where: { $0.hasPrefix("attemptId=") }),
                      let stage = fields.first(where: { $0.hasPrefix("stage=") }) else { return }
                let key = String(field.dropFirst(10)), name = String(stage.dropFirst(6))
                if !["", "null", "undefined", "-"].contains(key),
                   required.contains(name) || ["failed", "cancelled"].contains(name) {
                    attempts[key, default: []].insert(name)
                }
            } else if event.hasPrefix("[Composer] dictation failed ") {
                failures += 1
                if event.contains("ERR_CONNECTION_CLOSED") { closed += 1 }
            } else if event.hasPrefix("sa_server_request_failed "),
                      event.split(separator: " ").contains("routePattern=/pages/workspace-recents") {
                workspace += 1
                if event.contains("ERR_CONNECTION_CLOSED") { workspaceClosed += 1 }
            }
        }

        var text: String {
            var lines = ["听写 · 启动 \(starts)，收到音频 \(audio)，请求停止 \(stops)。"]
            if failures > 0 {
                lines.append("失败 \(failures) 次，其中连接关闭 \(closed) 次。")
            } else if stageFailures > 0 {
                lines.append("录音流程有失败记录，请重试并核对输入框。")
            } else if complete == 0 {
                lines.append("录音记录不完整，请试说一句并停止。")
            } else {
                lines.append("同次录音流程完整 \(complete) 次，请确认输入框有可编辑文字。")
            }
            if workspace > 0 {
                lines.append("工作空间 · 最近列表加载失败 \(workspace) 次，其中连接关闭 \(workspaceClosed) 次。")
            } else {
                lines.append("工作空间 · 未见最近列表失败记录，请实际刷新确认。")
            }
            if closed > 0 || workspaceClosed > 0 {
                lines.append("请先检测连接，再分别重试。")
            }
            return lines.joined(separator: "\n")
        }
    }

    static func inspect() -> String {
        let now = Date(), start = now.addingTimeInterval(-900)
        let iso = ISO8601DateFormatter()
        let lower = String(iso.string(from: start).prefix(19)), upper = String(iso.string(from: now).prefix(19))
        let root = URL.homeDirectory.appendingPathComponent("Library/Logs/com.openai.codex")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard (try? root.resourceValues(forKeys: keys).isSymbolicLink) == false,
              let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else {
            return "没有可读的 Codex 桌面端日志。请在应用中确认听写后是否出现文字。"
        }
        var result = Summary()
        for case let url as URL in files where url.pathExtension == "log" {
            guard let meta = try? url.resourceValues(forKeys: keys), meta.isRegularFile == true,
                  meta.isSymbolicLink == false, (meta.contentModificationDate ?? .distantPast) >= start,
                  let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            // Bound work on very large logs. Read only the tail, never save or print a line.
            if let size = try? handle.seekToEnd() {
                try? handle.seek(toOffset: size > 4_194_304 ? size - 4_194_304 : 0)
            }
            guard let data = try? handle.read(upToCount: 4_194_304) else { continue }
            for line in data.split(separator: 10) {
                let prefix = String(decoding: line.prefix(2048), as: UTF8.self)
                result.add(prefix[...], from: lower, to: upper)
            }
        }
        return result.text
    }
}
