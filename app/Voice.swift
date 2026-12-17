import Foundation

enum Voice {
    struct Summary {
        var starts = 0, failures = 0, closed = 0

        mutating func add(_ line: Substring, from start: String, to end: String) {
            guard line.count >= 24, line[line.index(line.startIndex, offsetBy: 23)] == "Z" else { return }
            let time = line.prefix(19)
            guard time >= start, time <= end, let marker = line.range(of: " [electron-message-handler] ") else { return }
            let event = line[marker.upperBound...]
            if event.hasPrefix("dictation.startup "), event.contains("stage=recording_started") {
                starts += 1
            } else if event.hasPrefix("[Composer] dictation failed ") {
                failures += 1
                if event.contains("ERR_CONNECTION_CLOSED") { closed += 1 }
            }
        }

        var text: String {
            if closed > 0 { return "有 \(closed) 次听写遇到连接关闭。请检测网络，再试一句短句。" }
            if failures > 0 { return "有 \(failures) 次听写失败。请核对应用提示和麦克风权限。" }
            if starts > 0 { return "录音启动 \(starts) 次，未见听写失败记录。请确认文字是否出现。" }
            return "没找到近期记录。请在 Codex 里试说一句，停下后看输入框有没有文字。"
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
