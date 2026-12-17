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
REQUIRED = {b"first_audio", b"recording_started", b"stop_requested", b"completed"}
STAGES = REQUIRED | {b"permission_ready", b"cancelled", b"failed"}


def summarize(lines, start, end, attempts=None):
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
            fields = event.split()
            stage = next((v[6:] for v in fields if v.startswith(b"stage=")), None)
            if stage in STAGES:
                counts["startup_failed" if stage == b"failed" else stage.decode()] += 1
                # Join only events from the same attempt. Never print or persist keys.
                key = next((v[10:] for v in fields if v.startswith(b"attemptId=")), None)
                if attempts is not None and key and key not in (b"null", b"undefined", b"-"):
                    attempts.setdefault(key, set()).add(stage)
        elif event.startswith(b"[Composer] dictation failed "):
            counts["failed"] += 1
            if b"ERR_CONNECTION_CLOSED" in event:
                counts["closed"] += 1
            elif re.search(rb"ERR_(?:CONNECTION|NETWORK|INTERNET|NAME|PROXY|TIMED_OUT|SSL|CERT)", event):
                counts["network"] += 1
        elif event.startswith(b"sa_server_request_failed "):
            workspace = b"routePattern=/pages/workspace-recents" in event.split()
            if workspace:
                counts["workspace_failed"] += 1
            if b"ERR_CONNECTION_CLOSED" in event:
                counts["workspace_closed" if workspace else "other_closed"] += 1
    return counts


def inspect(minutes, root=None, now=None):
    now = now or datetime.now(timezone.utc)
    start = now - timedelta(minutes=minutes)
    root = root or Path.home() / "Library/Logs/com.openai.codex"
    counts = Counter()
    unreadable = 0
    attempts = {}
    if root.is_dir() and not root.is_symlink():
        for path in root.rglob("*.log"):
            try:
                if path.is_symlink() or not path.is_file() or path.stat().st_mtime < start.timestamp():
                    continue
                with path.open("rb") as stream:
                    counts.update(summarize(stream, start, now, attempts))
            except OSError:
                unreadable += 1
    print(f"Codex 桌面端 · 最近 {minutes} 分钟 · 仅本机日志计数")
    if unreadable:
        print(f"有 {unreadable} 个文件不可读，统计可能不完整。")
    if not counts["events"]:
        print("没有找到兼容的日志事件。其他客户端请按听写指南做人工验收。")
        return 2
    counts["full"] = sum(REQUIRED <= stages and not stages.intersection({b"cancelled", b"failed"})
                         for stages in attempts.values())
    for label, key in [("权限就绪", "permission_ready"), ("收到音频", "first_audio"),
                       ("启动录音", "recording_started"), ("请求停止", "stop_requested"),
                       ("同次录音流程完整", "full"), ("取消事件", "cancelled"),
                       ("录音流程失败事件", "startup_failed"), ("听写失败", "failed"), ("其中连接关闭", "closed"),
                       ("其中其他网络错误", "network"), ("工作空间最近列表加载失败", "workspace_failed"),
                       ("其中工作空间连接关闭", "workspace_closed"), ("其他请求连接关闭", "other_closed")]:
        print(f"  {label}  {counts[key]}")
    if counts["workspace_failed"]:
        print("工作空间最近列表曾加载失败，请重新打开列表确认。")
    else:
        print("未见最近列表失败记录，仍须实际刷新工作空间确认。")
    complete = counts["full"] > 0
    if counts["closed"] or counts["network"]:
        print("听写报过网络错误。先运行 check，对比域名、代理和 IPv6 路径。")
    elif counts["failed"] or counts["startup_failed"]:
        print("听写有失败记录，当前证据不足以归因为网络。请检查应用提示。")
    elif not complete:
        print("录音记录不完整。试说一句，停止后确认有可编辑文字。")
    else:
        print("未见听写失败记录。仍须以停止录音后输入框出现可编辑文字为准。")
    if counts["failed"] or counts["startup_failed"] or counts["workspace_failed"]:
        return 1
    return 0 if complete and not unreadable else 2
