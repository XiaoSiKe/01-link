#!/usr/bin/env python3
"""01 Link · Read-only path checks for Clash Verge Rev on macOS."""
import argparse
import base64
import concurrent.futures
from contextlib import contextmanager
from dataclasses import dataclass
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import ssl
import statistics
import subprocess
import sys
import time
import threading

ROOT = Path(__file__).resolve().parent
TIMEOUT = 8
PAC_PREFIX = "data:application/x-ns-proxy-autoconfig;base64,"
ERRORS = (OSError, ValueError, KeyError, TypeError, http.client.HTTPException, subprocess.SubprocessError)
CAMPUS = ("www.fzu.edu.cn", "jwch.fzu.edu.cn")
WEB = "chatgpt.com"
WS = "ws.chatgpt.com"
ENDPOINTS = {
    WEB: ("/robots.txt", (200,)),
    WS: ("/", (404,)),
    "files.oaiusercontent.com": ("/", (404,)),
    "api.openai.com": ("/v1/models", (401,)),
}
CAMPUS_PATH = ("/", (200,))
SYNTHETIC = ipaddress.ip_network("2001:2::/48")


class Problem(Exception):
    """Only constant messages may be shown. No remote response or private identifier."""


CHECK_ERRORS = ERRORS + (Problem,)


class Controller(http.client.HTTPConnection):
    def connect(self):
        path = f"/var/run/clash-verge-service/users/{os.getuid()}/verge-mihomo.sock"
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(TIMEOUT)
        self.sock.connect(path)


def api(path):
    client = Controller("localhost", timeout=TIMEOUT)
    try:
        client.request("GET", path)
        response = client.getresponse()
        if response.status != 200:
            raise Problem("无法查询本机内核，请检查 Clash Verge Rev 服务模式")
        data = json.loads(response.read(16 * 1024 * 1024))
        if not isinstance(data, dict):
            raise Problem("内核返回格式不兼容")
        return data
    finally:
        client.close()


def bounded(low, high):
    def parse(value):
        number = int(value)
        if not low <= number <= high:
            raise argparse.ArgumentTypeError(f"需要 {low} 至 {high} 的整数")
        return number
    return parse


def pac_body(port):
    if type(port) is not int or not 1 <= port <= 65535:
        raise Problem("混合端口未启用或不合法")
    return (ROOT / "clash/openai.pac").read_bytes().replace(
        b"127.0.0.1:7897", f"127.0.0.1:{port}".encode())


def pac_url(port):
    return PAC_PREFIX + base64.b64encode(pac_body(port)).decode("ascii")


def pac_state(output, port):
    if not re.search(r"(?m)^\s*ProxyAutoConfigEnable\s*:\s*1\s*$", output):
        return "未启用"
    match = re.search(r"ProxyAutoConfigURLString\s*:\s*(\S+)", output)
    if not match or not match[1].startswith(PAC_PREFIX):
        return "已有其他 PAC"
    try:
        body = base64.b64decode(match[1][len(PAC_PREFIX):], validate=True).strip()
    except ValueError:
        return "PAC 编码异常"
    if body == pac_body(port).strip():
        return "与本项目一致"
    found = re.search(rb"PROXY 127\.0\.0\.1:(\d{1,5});", body)
    if found and 1 <= int(found[1]) <= 65535 and body == pac_body(int(found[1])).strip():
        return "01 Link 端口不匹配"
    return "已有其他 PAC"


def real_addresses(host):
    data = api("/dns/query?name=" + host + "&type=AAAA")
    addresses = set()
    for record in data.get("Answer") or []:
        if record.get("type") != 28 or "%" in str(record.get("data", "")):
            continue
        try:
            ip = ipaddress.IPv6Address(record["data"])
        except (KeyError, ValueError):
            continue
        if (ip.is_global and not ip.is_multicast and ip not in SYNTHETIC
                and not ip.ipv4_mapped and not ip.is_reserved):
            addresses.add(ip)
    return [str(ip) for ip in sorted(addresses)[:2]]


@dataclass(frozen=True)
class Target:
    host: str
    address: str = ""
    proxy: int = 0

    def label(self):
        kind = "本机代理" if self.proxy else "真实 IPv6" if self.address else "域名"
        return f"{self.host} · {kind}"


def verify_path(target, port, connections):
    found = []
    for conn in connections:
        meta = conn["metadata"]
        if (str(meta.get("sourcePort")) == str(port)
                and meta.get("host", "").lower().rstrip(".") == target.host
                and meta.get("type") == ("HTTPS" if target.proxy else "Tun")
                and meta.get("network") == "tcp"):
            found.append(conn)
    if len(found) != 1:
        raise Problem("内核未唯一匹配连接，请检查 TUN、端口和分流")
    conn = found[0]
    chain = conn.get("chains") or []
    if target.host in CAMPUS:
        if chain != ["DIRECT"]:
            raise Problem("校内站点没有直连")
        return "校园专用直连" if (conn.get("rule") == "DomainSuffix"
                             and conn.get("rulePayload") == "fzu.edu.cn") else "普通直连"
    if not chain or any(step in ("DIRECT", "REJECT", "REJECT-DROP", "PASS") for step in chain):
        raise Problem("没有确认代理出口，请检查订阅规则")
    if target.address and conn["metadata"].get("sniffHost") != target.host:
        raise Problem("未确认 TLS 域名识别")
    return "代理"


@contextmanager
def connection(target):
    address = ("127.0.0.1", target.proxy) if target.proxy else (target.address or target.host, 443)
    with socket.create_connection(address, timeout=TIMEOUT) as raw:
        if target.proxy:
            host = target.host
            raw.sendall(f"CONNECT {host}:443 HTTP/1.1\r\nHost: {host}:443\r\n\r\n".encode())
            with http.client.HTTPResponse(raw, method="CONNECT") as tunnel:
                tunnel.begin()
                if tunnel.status != 200:
                    raise Problem("本机代理 CONNECT 未成功")
        ctx = ssl.create_default_context()
        with ctx.wrap_socket(raw, server_hostname=target.host) as conn:
            route = verify_path(target, conn.getsockname()[1], api("/connections")["connections"])
            yield conn, route


def request(conn, host):
    path, expected = ENDPOINTS.get(host, CAMPUS_PATH)
    conn.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: 01-Link/1.0\r\n\r\n".encode())
    with http.client.HTTPResponse(conn) as response:
        response.begin()
        if response.status not in expected:
            raise Problem(f"HTTP {response.status} 与基线不同，请区分站点响应和网络故障")
        limit = 1024 * 1024
        size = response.length
        if size is not None and size > limit:
            raise Problem("响应过大，已停止读取")
        data = response.read(limit + 1)
        if size is not None and len(data) != size:
            raise Problem("响应中途断开")
        if len(data) > limit:
            raise Problem("响应过大，已停止读取")
        return response.status


def probe(target, hold=0, cancel=None):
    start = time.monotonic()
    try:
        with connection(target) as (conn, route):
            code = request(conn, target.host)
            first = round(1000 * (time.monotonic() - start))
            result = f"{route}  HTTP {code}  {first} ms"
            if hold:
                cancel = cancel or threading.Event()
                times = []
                baseline = time.monotonic()
                for step in range(10, hold + 1, 10):
                    if cancel.wait(max(0, baseline + step - time.monotonic())):
                        return False, "已中止"
                    then = time.monotonic()
                    request(conn, target.host)
                    times.append(round(1000 * (time.monotonic() - then)))
                result += f"  同一连接 {len(times)+1} 次，复用中位 {statistics.median(times):g} ms"
            return True, result
    except Problem as exc:
        reason = str(exc)
    except ssl.SSLCertVerificationError:
        reason = "证书校验失败，请检查认证页、系统时间与信任链"
    except ERRORS as exc:
        reason = type(exc).__name__
    if hold:
        reason += f"（第 {round(time.monotonic()-start)} 秒，服务端也可能主动关闭空闲连接）"
    return False, reason


def advice(results):
    """Only suggest a change when two measured paths actually disagree."""
    notes = []
    if any(not ok for t, ok in results.items() if t.host in CAMPUS):
        notes.append("校园直连异常。先查认证、校园站点和分流，暂缓判断代理质量。")
    for host in ENDPOINTS:
        domain = results.get(Target(host))
        proxy = next((ok for t, ok in results.items() if t.host == host and t.proxy), None)
        if proxy is False and domain is True:
            notes.append("仅本机代理路径失败的站点请先检查混合端口和代理规则，暂不启用 PAC。")
        if proxy is True and domain is False:
            notes.append("有站点经本机代理可达但 TUN 域名路径失败，可先检查 TUN 和 DNS，再评估 PAC。")
        if domain is False and proxy is False:
            notes.append("有站点两条路径都异常。先查服务状态和当前节点，再排查应用。")
        if domain and any(not ok for t, ok in results.items() if t.host == host and t.address):
            notes.append("域名能通但真实 IPv6 测试异常。核对 TLS 识别和出口支持，见指南中的扩展步骤。")
    return list(dict.fromkeys(notes))


def check(args):
    state = api("/configs")
    if state.get("mode") != "rule" or not state.get("tun", {}).get("enable"):
        raise Problem("需要规则模式和 TUN。未修改系统或发送站点请求。")
    port = state.get("mixed-port")
    pac_body(port)
    failed = incomplete = False
    try:
        output = subprocess.check_output(["scutil", "--proxy"], text=True, timeout=5,
                                         stderr=subprocess.DEVNULL)
        pac = pac_state(output, port)
    except (OSError, subprocess.SubprocessError):
        pac = "无法读取系统设置"
        incomplete = True
    print(f"规则模式 · TUN 开启 · 混合端口 {port} · 系统 PAC {pac}", flush=True)
    if pac in ("01 Link 端口不匹配", "PAC 编码异常"):
        failed = True
    if args.hold:
        tests = [Target(WEB), Target(WEB, proxy=port), Target(CAMPUS[0])]
        print(f"各保持同一 TCP 连接约 {args.hold} 秒，每 10 秒读取一次。", flush=True)
    else:
        tests = [Target(h) for h in CAMPUS]
        for host in ENDPOINTS:
            tests.extend([Target(host), Target(host, proxy=port)])
        for host in (WEB, WS):
            try:
                addresses = real_addresses(host)
            except CHECK_ERRORS:
                addresses = []
            if not addresses:
                print(f"[未测] {host} 无可验证的真实 AAAA 记录或内核 DNS 不可用")
                incomplete = True
            tests.extend(Target(host, ip) for ip in addresses)
    cancel = threading.Event()
    results = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        try:
            jobs = [(t, pool.submit(probe, t, args.hold, cancel)) for t in tests]
            for test, job in jobs:
                passed, detail = job.result()
                results[test] = passed
                print("[通过]" if passed else "[复查]", test.label(), "→", detail, flush=True)
                failed |= not passed
        finally:
            cancel.set()
    print(f"本轮通过 {sum(results.values())}/{len(results)} 项" + ("，部分检查未完成" if incomplete else ""))
    for note in advice(results):
        print("建议 ·", note)
    print("耗时含路由核对和响应读取。401/404 仅验证预期的 HTTPS 响应。")
    print("未验证登录、WebSocket 升级或听写结果。排查步骤见 docs/guide.md。")
    return 1 if failed else 2 if incomplete else 0


def main(argv=None):
    cli = argparse.ArgumentParser(description="零一畅联 · 本机诊断，不修改网络配置")
    sub = cli.add_subparsers(dest="command", required=True)
    diag = sub.add_parser("check", help="对照 TUN、代理、IPv6 和校园直连")
    diag.add_argument("--hold", type=int, choices=range(10, 301, 10), default=0,
                      metavar="秒", help="改为连接复用测试，10 至 300 秒，10 的倍数")
    voice = sub.add_parser("voice", help="离线统计 Codex 听写事件和工作空间最近列表失败")
    voice.add_argument("--minutes", type=bounded(1, 1440), default=15)
    pac = sub.add_parser("pac", help="输出 PAC 地址，可用管道复制到剪贴板")
    pac.add_argument("--port", type=bounded(1, 65535), help="本机混合端口，默认读取内核")
    pac.add_argument("--copy", action="store_true", help="只复制生成的地址，不修改系统设置")
    args = cli.parse_args(argv)
    try:
        if args.command == "pac":
            url = pac_url(args.port or api("/configs").get("mixed-port"))
            if args.copy:
                subprocess.run(["pbcopy"], input=url.encode("ascii"), timeout=5, check=True)
                print("已复制 PAC 地址。请先备份原设置，再自行粘贴到自动代理配置。")
            else:
                print(url)
            return 0
        if args.command == "voice":
            from voice import inspect
            return inspect(args.minutes)
        return check(args)
    except Problem as exc:
        print(str(exc), file=sys.stderr)
    except ERRORS as exc:
        print("检查未完成。请核对应用、服务模式、文件权限和版本。", type(exc).__name__, file=sys.stderr)
    except KeyboardInterrupt:
        return 130
    return 2


if __name__ == "__main__":
    sys.exit(main())
