"""Opt-in, offline summaries of known Codex desktop events. Never print log lines."""
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path
import re

# Read the event prefix only. A stack trace can repeat the same error many times.
EVENT = re.compile(
    rb"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z) "
    rb"\w+ \[electron-message-handler\] (.*)"
)
STAGES = {b"permission_ready", b"first_audio", b"recording_started", b"stop_requested"}


def summarize(lines, start, end):
    counts = Counter()
    for line in lines:
        match = EVENT.match(line[:2048])
        if not match:
            continue
        try:
            at = datetime.fromisoformat(match[1][:-1].decode("ascii") + "+00:00")
        except ValueError:
            continue
        if not start <= at <= end:
            continue
        counts["events"] += 1
        event = match[2]
        if event.startswith(b"dictation.startup "):
            stage = re.search(rb"\bstage=(\w+)", event)
            if stage and stage[1] in STAGES:
                counts[stage[1].decode()] += 1
        elif event.startswith(b"[Composer] dictation failed "):
            counts["failed"] += 1
            if b"ERR_CONNECTION_CLOSED" in event:
                counts["closed"] += 1
            elif re.search(rb"ERR_(?:CONNECTION|NETWORK|INTERNET|NAME|PROXY|TIMED_OUT|SSL|CERT)", event):
                counts["network"] += 1
        elif event.startswith(b"sa_server_request_failed ") and b"ERR_CONNECTION_CLOSED" in event:
            counts["other_closed"] += 1
    return counts


def inspect(minutes, root=None, now=None):
    now = now or datetime.now(timezone.utc)
    start = now - timedelta(minutes=minutes)
    root = root or Path.home() / "Library/Logs/com.openai.codex"
    counts = Counter()
    unreadable = 0
    if root.is_dir() and not root.is_symlink():
        for path in root.rglob("*.log"):
            try:
                if path.is_symlink() or not path.is_file() or path.stat().st_mtime < start.timestamp():
                    continue
                with path.open("rb") as stream:
                    counts.update(summarize(stream, start, now))
            except OSError:
                unreadable += 1
    print(f"Codex 桌面端 · 最近 {minutes} 分钟 · 仅本机日志计数")
    if unreadable:
        print(f"有 {unreadable} 个文件不可读，统计可能不完整。")
    if not counts["events"]:
        print("没有找到兼容的日志事件。其他客户端请按听写指南做人工验收。")
        return 2
    for label, key in [("权限就绪", "permission_ready"), ("收到音频", "first_audio"),
                       ("启动录音", "recording_started"), ("请求停止", "stop_requested"),
                       ("听写失败", "failed"), ("其中连接关闭", "closed"),
                       ("其中其他网络错误", "network"), ("其他请求连接关闭", "other_closed")]:
        print(f"  {label}  {counts[key]}")
    if counts["closed"] or counts["network"]:
        print("听写报过网络错误。先运行 check，对比域名、代理和 IPv6 路径。")
    elif counts["failed"]:
        print("听写有失败记录，当前证据不足以归因为网络。请检查应用提示。")
    elif not counts["recording_started"]:
        print("未见录音启动。先核对时间范围、输入设备和麦克风权限。")
    else:
        print("未见听写失败记录。仍须以停止录音后输入框出现可编辑文字为准。")
    if counts["failed"]:
        return 1
    return 0 if counts["recording_started"] and not unreadable else 2
