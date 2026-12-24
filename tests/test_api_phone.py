"""
API tests for the iPhone app's opt-in "Smarter checks": /classify history and
per-IP rate limits on /classify and /api/helper.

Run:  python3 tests/test_api_phone.py

Stubs (so no network / no LLM calls): detection.classify_message and
helper.coach are replaced with fixed fakes.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import app as appmod
import detection
import helper

detection.classify_message = lambda message, *a, **k: {
    "risk_level": "none", "categories": [], "confidence": 0.5,
    "rationale": "stub", "surface": "none",
}
helper.coach = lambda messages: {"reply": "ok", "guidance": "", "danger": False,
                                 "escalation_reason": ""}


class _AddrClient:
    """Test client whose requests come from a chosen REMOTE_ADDR."""

    def __init__(self, addr):
        self._c = appmod.app.test_client()
        self._addr = addr

    def post(self, *a, **k):
        k.setdefault("environ_overrides", {"REMOTE_ADDR": self._addr})
        return self._c.post(*a, **k)


def _client(addr="203.0.113.9"):
    """Default client looks like an anonymous REMOTE caller (not local)."""
    appmod.reset_rate_limits()
    return _AddrClient(addr)


def test_classify_accepts_history():
    c = _client()
    r = c.post("/classify", json={"message": "lol jk",
                                  "history": ["nobody would care if i was gone"]})
    assert r.status_code == 200, r.data
    assert r.get_json()["l1"]["level"] >= 2, r.get_json()["l1"]


def test_classify_without_history_unchanged():
    c = _client()
    r = c.post("/classify", json={"message": "lol jk"})
    assert r.status_code == 200
    assert r.get_json()["l1"]["level"] == 0


def test_classify_rejects_long_history():
    c = _client()
    r = c.post("/classify", json={"message": "hi", "history": ["x"] * 21})
    assert r.status_code == 400 and "error" in r.get_json()


def test_classify_rejects_bad_history_items():
    c = _client()
    for bad in ("not a list", [1, 2], ["x" * 4001], {"a": 1}):
        r = c.post("/classify", json={"message": "hi", "history": bad})
        assert r.status_code == 400, bad
    r = c.post("/classify", json={"message": "hi", "history": ["x" * 4000] * 20})
    assert r.status_code == 200


def test_helper_rate_limited():
    c = _client()
    body = {"messages": [{"role": "friend", "content": "hi"}]}
    for i in range(30):
        assert c.post("/api/helper", json=body).status_code == 200, i
    r = c.post("/api/helper", json=body)
    assert r.status_code == 429 and r.get_json() == {"error": "rate_limited"}


def test_classify_rate_limited_per_ip_and_endpoint():
    c = _client()
    for i in range(30):
        assert c.post("/classify", json={"message": "hi"}).status_code == 200
    assert c.post("/classify", json={"message": "hi"}).status_code == 429
    # other IP and other endpoint unaffected
    c2 = _AddrClient("198.51.100.7")
    assert c2.post("/classify", json={"message": "hi"}).status_code == 200
    body = {"messages": [{"role": "friend", "content": "hi"}]}
    assert c.post("/api/helper", json=body).status_code == 200


def test_local_request_never_limited():
    c = _client("127.0.0.1")
    for i in range(40):
        assert c.post("/classify", json={"message": "hi"}).status_code == 200, i


def test_valid_device_token_never_limited():
    c = _client()
    orig = appmod.auth.uid_for_device_token
    appmod.auth.uid_for_device_token = lambda tok: "u1" if tok == "good" else None
    try:
        h = {"X-Device-Token": "good"}
        for i in range(40):
            assert c.post("/classify", json={"message": "hi"}, headers=h).status_code == 200, i
        # invalid token is still limited
        bad = {"X-Device-Token": "bad"}
        codes = [c.post("/classify", json={"message": "hi"}, headers=bad).status_code for _ in range(31)]
        assert codes[-1] == 429 and codes[0] == 200
    finally:
        appmod.auth.uid_for_device_token = orig


def test_rate_limit_window_slides():
    c = _client()
    t = [1000.0]
    appmod.set_rate_limit_clock(lambda: t[0])
    try:
        for _ in range(30):
            assert c.post("/classify", json={"message": "hi"}).status_code == 200
        assert c.post("/classify", json={"message": "hi"}).status_code == 429
        t[0] += 301
        assert c.post("/classify", json={"message": "hi"}).status_code == 200
    finally:
        appmod.set_rate_limit_clock(None)
        appmod.reset_rate_limits()


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    passed = 0
    for t in tests:
        try:
            t()
            passed += 1
        except Exception as e:  # noqa: BLE001
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"{passed}/{len(tests)} passed")
    sys.exit(0 if passed == len(tests) else 1)
