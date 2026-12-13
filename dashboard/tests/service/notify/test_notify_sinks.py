from unittest.mock import MagicMock, patch

import requests

import mining_dashboard.service.notify.notify_sinks as ns_mod
from mining_dashboard.service.notify.notify_sinks import NtfySink, WebhookSink, config_sinks


def _ok_resp():
    resp = MagicMock()
    resp.__enter__.return_value = resp
    resp.status_code = 200
    return resp


class TestEnabledGating:
    def test_blank_url_disables(self):
        assert WebhookSink("").enabled is False
        assert NtfySink("").enabled is False
        assert WebhookSink("  ").enabled is False

    def test_url_enables(self):
        assert WebhookSink("https://hook.test/x").enabled is True
        assert NtfySink("https://ntfy.test/topic").enabled is True

    def test_event_enabled_tracks_enabled_for_every_event(self):
        # No per-event toggles (yet): an enabled sink carries every event kind.
        hook = WebhookSink("https://hook.test/x")
        assert hook.event_enabled("node_down") is True
        assert hook.event_enabled("anything") is True
        assert WebhookSink("").event_enabled("node_down") is False

    def test_disabled_send_is_a_noop(self):
        with patch.object(ns_mod.requests, "post") as post:
            assert WebhookSink("").send("hi", "node_down") is False
            assert NtfySink("").send("hi", "node_down") is False
        post.assert_not_called()


def _notify_proxies(base):
    assert base.startswith("socks5h://")
    proxy = "socks5h://notify:isolate@" + base.removeprefix("socks5h://")
    return {"http": proxy, "https": proxy}


class TestWebhookPayload:
    def test_posts_event_text_ts_json(self):
        hook = WebhookSink("https://hook.test/x", tor_proxy="socks5h://tor:9050")
        resp = _ok_resp()
        with patch.object(ns_mod.requests, "post", return_value=resp) as post:
            assert hook.send("Monero node is DOWN", "node_down") is True
        assert post.call_args.args[0] == "https://hook.test/x"
        assert post.call_args.kwargs["stream"] is True
        assert post.call_args.kwargs["allow_redirects"] is False
        resp.__exit__.assert_called_once()
        body = post.call_args.kwargs["json"]
        assert body["event"] == "node_down"
        assert body["text"] == "Monero node is DOWN"
        assert isinstance(body["ts"], int) and body["ts"] > 0


class TestNtfyPayload:
    def test_posts_text_as_body(self):
        sink = NtfySink("https://ntfy.test/topic", tor_proxy="socks5h://tor:9050")
        with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
            assert sink.send("Monero node is DOWN", "node_down") is True
        assert post.call_args.args[0] == "https://ntfy.test/topic"
        assert post.call_args.kwargs["data"] == b"Monero node is DOWN"

    def test_bearer_header_only_when_token_set(self):
        with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
            NtfySink("https://ntfy.test/t", token="tok123", tor_proxy="socks5h://tor:9050").send(
                "x"
            )
        assert post.call_args.kwargs["headers"] == {"Authorization": "Bearer tok123"}
        with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
            NtfySink("https://ntfy.test/t", tor_proxy="socks5h://tor:9050").send("x")
        assert post.call_args.kwargs["headers"] is None


class TestTorRouting:
    def test_default_rides_the_tor_socks_proxy(self):
        # The default proxy is the stack's Tor SOCKS (socks5h) — the endpoint must see a Tor
        # exit, never the host IP (#340 posture).
        for sink in (WebhookSink("https://hook.test/x"), NtfySink("https://ntfy.test/t")):
            with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
                sink.send("x")
            assert post.call_args.kwargs["proxies"] == _notify_proxies(ns_mod.TOR_SOCKS_PROXY)

    def test_private_ip_literals_post_directly(self):
        for url in (
            "http://10.1.2.3/hook",
            "http://172.16.0.9:8080/hook",
            "http://192.168.1.5/hook",
            "http://100.64.0.7/hook",
            "http://[fd12:3456::1]/hook",
            "http://127.0.0.1:18199/hook",
            "http://[::1]/hook",
        ):
            sink = WebhookSink(url)
            with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
                assert sink.send("x") is True
            assert post.call_args.kwargs["proxies"] is None

    def test_everything_else_rides_tor(self):
        for url in (
            "http://nas.local/hook",
            "http://localhost/hook",
            "http://8.8.8.8/hook",
            "http://172.32.0.1/hook",
            "http://100.128.0.1/hook",
            "http://[::ffff:8.8.8.8]/hook",
            "http://192.168.1.5@8.8.8.8/hook",
            "http://[fe80::1]/hook",
            "http://[fd00::1%25eth0]/hook",
        ):
            with patch.object(ns_mod.requests, "post", return_value=_ok_resp()) as post:
                WebhookSink(url).send("x")
            assert post.call_args.kwargs["proxies"] == _notify_proxies(ns_mod.TOR_SOCKS_PROXY), url

    def test_whitespace_in_a_private_looking_url_rides_tor(self):
        sink = WebhookSink("http://192.168.1.5\t/hook")
        assert sink._proxies == _notify_proxies(ns_mod.TOR_SOCKS_PROXY)

    def test_backslash_userinfo_is_refused_not_posted_direct(self):
        sink = WebhookSink("http://8.8.8.8\\@192.168.1.5/hook")
        with patch.object(ns_mod.requests, "post") as post:
            assert sink.send("x") is False
        post.assert_not_called()

    def test_empty_proxy_without_the_opt_out_refuses_a_public_host(self):
        sink = WebhookSink("https://hook.test/x", tor_proxy="")
        with patch.object(ns_mod.requests, "post") as post:
            assert sink.send("x") is False
        post.assert_not_called()


class TestFailSilent:
    def test_network_error_swallowed(self):
        hook = WebhookSink("https://hook.test/x")
        with patch.object(ns_mod.requests, "post", side_effect=requests.RequestException("no")):
            assert hook.send("x", "node_down") is False

    def test_http_error_swallowed(self):
        resp = MagicMock()
        resp.__enter__.return_value = resp
        resp.status_code = 503
        with patch.object(ns_mod.requests, "post", return_value=resp):
            sink = NtfySink("https://ntfy.test/t")
            assert sink.send("x") is False
        assert sink.last_failure == "HTTP 503"

    def test_url_and_token_never_logged_on_failure(self, caplog):
        # A requests error message embeds the request URL — webhook URLs often carry tokens in
        # the query string, so only the exception *type* may reach the logs.
        boom = requests.RequestException(
            "HTTPSConnectionPool failed for url: https://hook.test/x?key=HOOKSECRET"
        )
        with caplog.at_level("DEBUG"):
            with patch.object(ns_mod.requests, "post", side_effect=boom):
                WebhookSink("https://hook.test/x?key=HOOKSECRET").send("x")
                NtfySink("https://ntfy.test/t", token="NTFYSECRET").send("x")
        assert "HOOKSECRET" not in caplog.text
        assert "NTFYSECRET" not in caplog.text
        assert "hook.test" not in caplog.text


class TestConfigSinks:
    def test_default_stack_builds_nothing(self, monkeypatch):
        monkeypatch.setattr(ns_mod, "NOTIFY_WEBHOOK_URLS", [])
        monkeypatch.setattr(ns_mod, "NTFY_URL", "")
        assert config_sinks() == []

    def test_builds_one_sink_per_webhook_plus_ntfy(self, monkeypatch):
        monkeypatch.setattr(ns_mod, "NOTIFY_WEBHOOK_URLS", ["https://a.test/1", "https://b.test/2"])
        monkeypatch.setattr(ns_mod, "NTFY_URL", "https://ntfy.sh/pit")
        monkeypatch.setattr(ns_mod, "NTFY_TOKEN", "tok")
        sinks = config_sinks()
        assert [type(s).__name__ for s in sinks] == ["WebhookSink", "WebhookSink", "NtfySink"]
        assert all(s.enabled for s in sinks)
        assert all(s._proxies == _notify_proxies(ns_mod.TOR_SOCKS_PROXY) for s in sinks)

    def test_config_routes_each_sink_by_its_host(self, monkeypatch):
        monkeypatch.setattr(
            ns_mod, "NOTIFY_WEBHOOK_URLS", ["http://10.0.0.2/hook", "http://nas.local/hook"]
        )
        monkeypatch.setattr(ns_mod, "NTFY_URL", "https://ntfy.sh/pit")
        monkeypatch.setattr(ns_mod, "NTFY_TOKEN", "")
        lan, named, ntfy = config_sinks()
        assert lan._proxies is None
        assert named._proxies == ntfy._proxies == _notify_proxies(ns_mod.TOR_SOCKS_PROXY)
