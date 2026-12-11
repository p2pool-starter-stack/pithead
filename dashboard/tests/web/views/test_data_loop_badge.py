import time

from mining_dashboard.service import data_loop_watch as dlw
from mining_dashboard.web.views import views


def _texts(data, state_mgr):
    return [b["text"] for b in views.build_state(data, state_mgr(), "all")["badges"]]


def test_badge_only_when_the_data_loop_is_stale(monkeypatch, _data, _state_mgr):
    monkeypatch.setattr(dlw, "_STARTED_AT", 0.0)
    fresh = _data()
    fresh["timestamp"] = time.time()
    assert "⚠ Data loop stalled" not in _texts(fresh, _state_mgr)
    stale = _data()
    stale["timestamp"] = time.time() - dlw.STALE_AFTER_SEC - 600
    state = views.build_state(stale, _state_mgr(), "all")
    assert state["badges"][0] == {
        "text": "⚠ Data loop stalled",
        "variant": "bad",
        "title": state["badges"][0]["title"],
    }
    assert "No poll completed for 25 min" in state["badges"][0]["title"]
