import contextlib
from datetime import datetime, timedelta, timezone
import io
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import patch

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import link
import voice


def connection(host=link.WEB, mode="Tun", chain=None):
    return {"metadata": {"host": host, "sourcePort": "4000", "type": mode, "network": "tcp"},
            "chains": ["sample", "selector"] if chain is None else chain}


class Policy(unittest.TestCase):
    def test_custom_port(self):
        url = link.pac_url(16321)
        state = f"ProxyAutoConfigEnable : 1\nProxyAutoConfigURLString : {url}"
        self.assertEqual(link.pac_state(state, 16321), "与本项目一致")
        self.assertEqual(link.pac_state(state, 7897), "01 Link 端口不匹配")
        self.assertEqual(link.pac_state(state.replace(": 1\n", ": 0\n"), 16321), "未启用")

    def test_bad_pac_is_not_executed(self):
        state = "ProxyAutoConfigEnable : 1\nProxyAutoConfigURLString : "
        self.assertEqual(link.pac_state(state + link.PAC_PREFIX + "%", 7897), "PAC 编码异常")
        self.assertEqual(link.pac_state(state + "https://example.org/pac", 7897), "已有其他 PAC")

    def test_port_bounds(self):
        for port in (None, 0, True, -1, "99999", 65536):
            with self.assertRaises(link.Problem):
                link.pac_url(port)

    @patch("link.subprocess.run")
    def test_copy_only_on_request(self, run):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(link.main(["pac", "--port", "4000"]), 0)
            run.assert_not_called()
            self.assertEqual(link.main(["pac", "--port", "4000", "--copy"]), 0)
        self.assertEqual(run.call_args.kwargs["input"], link.pac_url(4000).encode())

    @patch("link.api")
    def test_real_ipv6(self, api):
        values = ("::1", "::ffff:127.0.0.1", "fd00::2", "fe80::1", "ff02::1", "2001:2::1",
                  "invalid", "2606:4700::1%utun1", "2606:4700::1", "2606:4700::1")
        api.return_value = {"Answer": [{"data": v, "type": 28} for v in values]}
        self.assertEqual(link.real_addresses(link.WEB), ["2606:4700::1"])

    def test_route_match(self):
        target = link.Target(link.WEB)
        c = connection()
        self.assertEqual(link.verify_path(target, 4000, [c]), "代理")
        for items in ([], [c, c], [connection(chain=[])], [connection(chain=["DIRECT", "selector"])],
                      [connection(mode="HTTPS")], [connection(host=link.WS)]):
            with self.assertRaises(link.Problem):
                link.verify_path(target, 4000, items)

    def test_tls_evidence(self):
        target = link.Target(link.WEB, address="2001:db8::1")
        c = connection()
        with self.assertRaises(link.Problem):
            link.verify_path(target, 4000, [c])
        c["metadata"]["sniffHost"] = link.WEB
        self.assertEqual(link.verify_path(target, 4000, [c]), "代理")

    def test_campus(self):
        host = link.CAMPUS[0]
        c = connection(host, chain=["DIRECT"])
        self.assertEqual(link.verify_path(link.Target(host), 4000, [c]), "普通直连")
        c.update(rule="DomainSuffix", rulePayload="fzu.edu.cn")
        self.assertEqual(link.verify_path(link.Target(host), 4000, [c]), "校园专用直连")
        with self.assertRaises(link.Problem):
            link.verify_path(link.Target(host), 4000, [connection(host)])

    @patch("link.socket.create_connection")
    @patch("link.api", return_value={"mode": "global", "tun": {"enable": True}})
    def test_wrong_mode_no_traffic(self, api, dial):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(link.main(["check"]), 2)
        dial.assert_not_called()

    @patch("link.probe", return_value=(True, "ok"))
    @patch("link.subprocess.check_output", return_value="")
    @patch("link.api", return_value={"mode": "rule", "tun": {"enable": True}, "mixed-port": 7897})
    def test_no_aaaa_incomplete(self, api, scutil, probe):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(link.main(["check"]), 2)
            probe.return_value = (False, "failed")
            self.assertEqual(link.main(["check"]), 1)

    @patch("link.socket.create_connection", side_effect=OSError("PRIVATE"))
    def test_no_exception_details(self, dial):
        ok, reason = link.probe(link.Target(link.WEB))
        self.assertFalse(ok)
        self.assertNotIn("PRIVATE", reason)


class Advice(unittest.TestCase):
    def test_no_diagnosis_without_control(self):
        self.assertFalse(link.advice({link.Target(link.WEB, "2001:db8::1"): False}))

    def test_two_ipv6_failures_one_hint(self):
        cases = {link.Target(link.WEB): True, link.Target(link.WEB, "2001:db8::1"): False,
                 link.Target(link.WEB, "2001:db8::2"): False}
        self.assertEqual(len(link.advice(cases)), 1)
        self.assertIn("IPv6", link.advice(cases)[0])

    def test_no_pac_recommendation_for_failed_proxy(self):
        cases = {link.Target(link.WEB): True, link.Target(link.WEB, proxy=7897): False}
        self.assertIn("暂不启用", link.advice(cases)[0])


class Responses(unittest.TestCase):
    def respond(self, code, body, size, host=link.WEB):
        with contextlib.ExitStack() as stack:
            client, server = [stack.enter_context(sock) for sock in socket.socketpair()]
            client.settimeout(1)
            server.sendall(f"HTTP/1.1 {code} sample\r\nContent-Length: {size}\r\n\r\n".encode() + body)
            server.shutdown(socket.SHUT_WR)
            return link.request(client, host)

    def test_expected_codes_by_path(self):
        self.assertEqual(self.respond(404, b"", 0, link.WS), 404)
        self.assertEqual(self.respond(401, b"", 0, "api.openai.com"), 401)
        for code in (302, 401, 403, 404, 502):
            with self.assertRaises(link.Problem):
                self.respond(code, b"", 0)

    def test_incomplete_body(self):
        with self.assertRaisesRegex(link.Problem, "中途断开"):
            self.respond(200, b"abc", 10)

    def test_size_limit(self):
        with self.assertRaisesRegex(link.Problem, "过大"):
            self.respond(200, b"", 2**24)


class Dictation(unittest.TestCase):
    now = datetime(2026, 1, 1, 1, tzinfo=timezone.utc)

    def event(self, text, age=0):
        stamp = (self.now - timedelta(minutes=age)).strftime("%Y-%m-%dT%H:%M:%S.123Z")
        return f"{stamp} info [electron-message-handler] {text}\n".encode()

    def run_logs(self, events):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "test.log").write_bytes(b"".join(events))
            (root / "duplicate.log").symlink_to(root / "test.log")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                code = voice.inspect(15, root, self.now)
            return code, out.getvalue()

    def test_duplicate_error_codes_and_privacy(self):
        code, output = self.run_logs([
            self.event("dictation.startup stage=recording_started", 5),
            self.event("[Composer] dictation failed net::ERR_CONNECTION_CLOSED PRIVATE ERR_CONNECTION_CLOSED", 4),
            self.event("sa_server_request_failed ERR_CONNECTION_CLOSED", 1)])
        self.assertEqual(code, 1)
        self.assertIn("其中连接关闭  1", output)
        self.assertIn("其他请求连接关闭  1", output)
        self.assertNotIn("PRIVATE", output)

    def test_missing_or_stale_evidence(self):
        for events in ([], [b"unrecognized"], [self.event("dictation.startup stage=first_audio", 2)],
                       [self.event("[Composer] dictation failed PRIVATE", 25)],
                       [self.event("dictation.startup stage=recording_started", -1)]):
            self.assertEqual(self.run_logs(events)[0], 2)

    def test_microphone_only_is_not_success(self):
        code, output = self.run_logs([self.event("dictation.startup stage=recording_started", 1)])
        self.assertEqual(code, 2)
        self.assertIn("可编辑文字", output)

    def test_voice_stages_and_workspace_routes(self):
        events = [self.event("dictation.startup attemptId=PRIVATE stage=" + stage, 2)
                  for stage in ("recording_started", "first_audio", "stop_requested", "completed")]
        events.append(self.event("sa_server_request_failed routePattern=/analytics/workspace_user", 2))
        self.assertEqual(self.run_logs(events)[0], 0)
        failure = "sa_server_request_failed ERR_CONNECTION_CLOSED routePattern=/pages/workspace-recents PRIVATE"
        code, output = self.run_logs(events + [self.event(failure, 1), self.event(failure, 20)])
        self.assertEqual(code, 1)
        self.assertIn("工作空间最近列表加载失败  1", output)
        self.assertIn("其中工作空间连接关闭  1", output)
        self.assertIn("其他请求连接关闭  0", output)
        self.assertNotIn("PRIVATE", output)

    def test_never_join_unrelated_or_cancelled_attempts(self):
        partial = [self.event("dictation.startup attemptId=A stage=" + stage, 1)
                   for stage in ("recording_started", "first_audio", "stop_requested")]
        for suffix in ["attemptId=B stage=completed", "attemptId=A stage=cancelled", "stage=completed"]:
            self.assertEqual(self.run_logs(partial + [self.event("dictation.startup " + suffix, 1)])[0], 2)
        self.assertEqual(self.run_logs(partial + [
            self.event("dictation.startup attemptId=A stage=failed", 1)])[0], 1)

    def test_other_failure(self):
        code, output = self.run_logs([self.event("[Composer] dictation failed reason=unknown", 1)])
        self.assertEqual(code, 1)
        self.assertIn("不足以归因", output)


if __name__ == "__main__":
    unittest.main()
