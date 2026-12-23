"""
SilentHelp — On-device store
============================

Single local JSON file (silenthelp_data.json next to this module) that holds
everything the app remembers: settings, per-day behavioral metrics, detection
events (categories/levels only — never raw text), chat history, and the trend
streak that drives Layer-4 gating.

This is the "stays on your Mac" promise made concrete: nothing here is ever
transmitted; the file lives beside the app. Thread-safe enough for the Flask
dev server (single lock around read-modify-write).
"""

from __future__ import annotations

import hashlib
import json
import os
import threading
import time
from datetime import date, datetime, timedelta
from typing import Any, Dict, List

import behavioral

DATA_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "silenthelp_data.json")
# Reentrant: some readers (e.g. findings) call other locked helpers (analytics).
_LOCK = threading.RLock()

# Per-user data file, bound per request (thread-local). Falls back to the shared
# anonymous file when no one is signed in.
_local = threading.local()


def set_data_file(path: "str | None") -> None:
    _local.path = path


def _data_path() -> str:
    return getattr(_local, "path", None) or DATA_PATH

DEFAULTS: Dict[str, Any] = {
    "settings": {
        "name": "",
        "contact": "School Counselor <counselor@school.edu>",
        "onboarded": False,
        "toggles": {"keyword": True, "semantic": True, "behavioral": True, "trend": True},
        # Off by default. Behavioral rhythm signals (tab-switch rate, typing
        # pace) never included app NAMES — this is a separate, more identifying
        # signal (which apps, how long), so it's an explicit opt-in rather than
        # bundled into "behavioral" silently gaining scope.
        "track_app_usage": False,
        # How aggressively detections interrupt the user.
        #   "balanced" (default) — crisis/high → urgent popup, moderate → gentle
        #                          popup, low → detected + logged silently, feeding
        #                          the trend graph without interrupting.
        #   "everything"        — EVERY detection pops up, including everyday
        #                          stress ("i'm tired from studying"). Nothing is
        #                          detected that wasn't detected before; this only
        #                          changes what interrupts. Expect frequent popups
        #                          during normal use.
        "popup_policy": "balanced",
    },
    "days": {},        # "YYYY-MM-DD" -> {signals, metrics}
    "events": [],      # {ts, layer:int, level:str, category:str}  (no raw text)
    "chat": [],        # active conversation: {role, content, ts}
    "chat_threads": [],  # archived conversations: {id, title, messages, ts}
    "trend_streak": 0,
    # "YYYY-MM-DD" -> {"AppName": seconds_in_foreground}. Only written when
    # settings.track_app_usage is on; the agent enforces that, not the server —
    # see api_app_usage_log's own check for the belt-and-suspenders version.
    "app_usage": {},
}

_LEVEL_ORDER = {"none": 0, "low": 1, "moderate": 2, "high": 3, "crisis": 4}


def _today() -> str:
    return date.today().isoformat()


def _load() -> Dict[str, Any]:
    if not os.path.exists(_data_path()):
        return json.loads(json.dumps(DEFAULTS))
    try:
        with open(_data_path(), encoding="utf-8") as f:
            data = json.load(f)
    except (json.JSONDecodeError, OSError):
        return json.loads(json.dumps(DEFAULTS))
    # backfill any missing top-level keys
    for k, v in DEFAULTS.items():
        data.setdefault(k, json.loads(json.dumps(v)))
    return data


def _save(data: Dict[str, Any]) -> None:
    tmp = _data_path() + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, _data_path())


# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------

def get_settings() -> Dict[str, Any]:
    with _LOCK:
        return _load()["settings"]


def update_settings(patch: Dict[str, Any]) -> Dict[str, Any]:
    with _LOCK:
        data = _load()
        s = data["settings"]
        for key, value in patch.items():
            if key == "toggles" and isinstance(value, dict):
                s["toggles"].update({k: bool(v) for k, v in value.items()})
            elif key in ("name", "contact"):
                s[key] = str(value)
            elif key == "onboarded":
                s["onboarded"] = bool(value)
            elif key == "track_app_usage":
                s["track_app_usage"] = bool(value)
            elif key == "popup_policy":
                # Unknown values fall back to "balanced" rather than silently
                # disabling popups entirely.
                s["popup_policy"] = (
                    "everything" if str(value) == "everything" else "balanced"
                )
        _save(data)
        return s


# ---------------------------------------------------------------------------
# Behavioral (Layer 3) — record a day, derive dashboard/analytics/findings
# ---------------------------------------------------------------------------

def record_behavioral(signals: Dict[str, Any]) -> Dict[str, Any]:
    """Compute today's metrics from real signals and persist them."""
    metrics = behavioral.compute_metrics(signals)
    with _LOCK:
        data = _load()
        data["days"][_today()] = {"signals": signals, "metrics": metrics}
        # Layer-3 event when strain is high (feeds gating; no text).
        if metrics["burnout_risk"] > 55:
            _append_event(data, layer=3, level="moderate", category="behavioral_strain")
        _recompute_streak(data)
        _save(data)
    return metrics


def record_app_usage(app_seconds: Dict[str, float]) -> None:
    """Add today's per-app foreground seconds, ADDING to any already recorded
    today (the agent reports incrementally through the day) rather than
    overwriting — unlike record_behavioral, which is a fresh snapshot each
    time. Only called when settings.track_app_usage is on (checked by the
    route, since this function has no request context to check it itself)."""
    if not app_seconds:
        return
    with _LOCK:
        data = _load()
        day = data["app_usage"].setdefault(_today(), {})
        for name, secs in app_seconds.items():
            name = str(name).strip()[:80]   # cap length against a hostile/buggy client
            if not name or not isinstance(secs, (int, float)) or secs <= 0:
                continue
            day[name] = day.get(name, 0.0) + float(secs)
        _save(data)


# Illustrative week shown on Analytics BEFORE any real tracking exists, so the
# page demonstrates what it will show instead of sitting empty. Always returned
# with demo:true and rendered behind a "SAMPLE PREVIEW" badge — it must never
# be mistaken for the user's own data. Replaced by real metrics the moment the
# agent reports a day.
DEMO_TREND = [64, 70, 66, 74, 69, 78, 73]
DEMO_BARS = [52, 60, 48, 70, 58, 40, 36]

# Seed values match the design so a brand-new install still looks alive.
_SEED_DASH = {
    "mental_battery": 76, "focus_score": 84, "tab_switches": 42,
    "active_minutes": 312, "late_night_min": 18, "corrections": 9, "status": "Charged",
}


def dashboard() -> Dict[str, Any]:
    with _LOCK:
        data = _load()
        days = data["days"]
        today = days.get(_today())
        if not today:
            # No data yet → show the user's healthy baseline (real, not a demo).
            m = behavioral.compute_metrics(behavioral.BASELINE)
            return {
                "mental_battery": m["mental_battery"], "focus_score": m["focus_score"],
                "tab_switches": round(behavioral.BASELINE["tab_switches"]),
                "active_minutes": 0, "late_night_min": 0,
                "corrections": round(behavioral.BASELINE["backspace_rate"] * 100),
                "status": "Charged", "delta": 0, "burnout_risk": m["burnout_risk"],
                "suggestions": ["Your baseline is set — SilentHelp will learn your rhythm as you go."],
                "seeded": False,
            }
        m = today["metrics"]
        sig = today["signals"]

        # The battery is only meaningful once there's enough real activity to
        # measure. With just a few minutes logged, the extrapolated rates (a
        # couple of tab-switches over a tiny window) swing wildly, so the number
        # jumped up and down. Below a real threshold, hold the stable "learning"
        # state instead of showing a volatile computed value.
        MIN_ACTIVE_MIN = 20
        active_min = float(sig.get("active_minutes", 0))
        if active_min < MIN_ACTIVE_MIN:
            base = behavioral.compute_metrics(behavioral.BASELINE)
            return {
                "mental_battery": base["mental_battery"], "focus_score": base["focus_score"],
                "tab_switches": round(behavioral.BASELINE["tab_switches"]),
                "active_minutes": round(active_min), "late_night_min": round(float(sig.get("late_night_min", 0))),
                "corrections": round(behavioral.BASELINE["backspace_rate"] * 100),
                "status": "Charged", "delta": 0, "burnout_risk": base["burnout_risk"],
                "suggestions": [f"Still learning your rhythm — about {round(active_min)} of {MIN_ACTIVE_MIN} "
                                "minutes of activity measured today. Your reading settles once there's enough."],
                "learning": True, "seeded": False,
            }

        # delta vs the most recent previous day
        prev_keys = sorted(k for k in days if k < _today())
        delta = 0
        if prev_keys:
            delta = m["mental_battery"] - days[prev_keys[-1]]["metrics"]["mental_battery"]
        label = ("Charged" if m["mental_battery"] >= 67
                 else "Holding" if m["mental_battery"] >= 40 else "Low")
        return {
            "mental_battery": m["mental_battery"],
            "focus_score": m["focus_score"],
            "tab_switches": round(float(sig.get("tab_switches", 0))),
            "active_minutes": round(float(sig.get("active_minutes", 0))),
            "late_night_min": round(float(sig.get("late_night_min", 0))),
            "corrections": round(float(sig.get("backspace_rate", 0)) * 100),
            "status": label,
            "delta": delta,
            "burnout_risk": m["burnout_risk"],
            "suggestions": m["suggestions"],
            "seeded": False,
        }


def analytics() -> Dict[str, Any]:
    with _LOCK:
        data = _load()
        days = data["days"]
        # last 7 calendar days of focus
        trend: List[Any] = []
        for i in range(6, -1, -1):
            k = (date.today() - timedelta(days=i)).isoformat()
            trend.append(days[k]["metrics"]["focus_score"] if k in days else None)
        present = [v for v in trend if isinstance(v, (int, float))]
        # tab-switching bars (last 7 days)
        bars: List[Any] = []
        for i in range(6, -1, -1):
            k = (date.today() - timedelta(days=i)).isoformat()
            bars.append(round(float(days[k]["signals"].get("tab_switches", 0))) if k in days else None)

        # No real data yet → hand back a DEMO week so the page shows what it
        # will look like, flagged `demo:true` so the UI can label it as a
        # preview. The numbers are illustrative, never presented as the user's:
        # the badge and the note above the charts say so, and the moment real
        # tracking starts this branch stops running.
        #
        # The earlier version of this returned fake data with NO flag, which
        # read as the user's own stats — that is the failure being avoided
        # here, not the preview itself.
        if not present:
            return {"trend": DEMO_TREND, "bars": DEMO_BARS, "baseline_tabs": 45,
                    "week_change": 9, "empty": False, "demo": True, "seeded": True}

        week_change = 0
        if len(present) >= 2:
            week_change = round((present[-1] - present[0]) / max(present[0], 1) * 100)
        return {"trend": trend, "bars": bars, "baseline_tabs": 45,
                "week_change": week_change, "empty": False, "seeded": False}


def detection_funnel() -> Dict[str, Any]:
    """This week's detections, narrowing by severity.

    Built from the user's OWN recorded events (level only — never text), so
    every number here is real. Each stage is a subset of the one above it:
    anything moderate also counts as low, and so on. That nesting is what
    makes it read as a funnel rather than five unrelated bars.

    Returns demo:true with an illustrative shape when nothing has been
    recorded yet, matching how analytics() handles a fresh install.
    """
    with _LOCK:
        data = _load()
        cutoff = datetime.now() - timedelta(days=7)
        levels = []
        for e in data.get("events", []):
            try:
                if datetime.fromisoformat(e["ts"]) < cutoff:
                    continue
            except (ValueError, KeyError):
                continue
            levels.append(_LEVEL_ORDER.get(e.get("level"), 0))

        if not levels:
            return {
                "demo": True,
                "stages": [
                    {"label": "Signals seen", "value": 128},
                    {"label": "Low or above", "value": 41},
                    {"label": "Moderate or above", "value": 17},
                    {"label": "High or above", "value": 5},
                    {"label": "Crisis", "value": 1},
                ],
            }

        total = len(levels)
        return {
            "demo": False,
            "stages": [
                {"label": "Signals seen", "value": total},
                {"label": "Low or above", "value": sum(1 for l in levels if l >= 1)},
                {"label": "Moderate or above", "value": sum(1 for l in levels if l >= 2)},
                {"label": "High or above", "value": sum(1 for l in levels if l >= 3)},
                {"label": "Crisis", "value": sum(1 for l in levels if l >= 4)},
            ],
        }


def findings() -> Dict[str, Any]:
    with _LOCK:
        data = _load()
        days = data["days"]
        last7 = []
        for i in range(6, -1, -1):
            k = (date.today() - timedelta(days=i)).isoformat()
            if k in days:
                last7.append(days[k]["metrics"])
        if not last7:
            # No real week tracked yet -> an honest empty state, not an
            # invented week (this used to seed a fake "Your focus climbed nine
            # percent..." narrative with made-up numbers and a "SAMPLE PREVIEW"
            # badge — the same class of bug fixed in analytics()).
            return {
                "avg_battery": None, "avg_focus": None, "deep_focus_h": None, "late_nights": None,
                "narrative": "", "suggestions": [], "empty": True, "seeded": False,
            }
        avg_b = round(sum(m["mental_battery"] for m in last7) / len(last7))
        avg_f = round(sum(m["focus_score"] for m in last7) / len(last7))
        late = sum(1 for i in range(6, -1, -1)
                   if (date.today() - timedelta(days=i)).isoformat() in days
                   and float(days[(date.today() - timedelta(days=i)).isoformat()]["signals"].get("late_night_min", 0)) > 45)
        trend = analytics()["trend"]
        present = [v for v in trend if isinstance(v, (int, float))]
        change = round((present[-1] - present[0]) / max(present[0], 1) * 100) if len(present) >= 2 else 0
        direction = "climbed" if change >= 0 else "dipped"
        narrative = (f"Your focus {direction} {abs(change)} percent across the week. "
                     f"Your battery averaged {avg_b}%, and you logged "
                     f"{late} late night{'s' if late != 1 else ''}. "
                     "SilentHelp keeps watching the rhythm, not the words.")
        # pull suggestions from the worst recent day
        worst = min(last7, key=lambda m: m["mental_battery"])
        sugg = [{"title": s.split(" — ")[0][:40], "body": s} for s in worst["suggestions"][:3]]
        return {"avg_battery": avg_b, "avg_focus": avg_f, "deep_focus_h": len(last7) * 4,
                "late_nights": late, "narrative": narrative, "suggestions": sugg,
                "empty": False, "seeded": False}


def monthly_wrap(year: int | None = None, month: int | None = None) -> Dict[str, Any]:
    """A "Wrapped"-style recap for one calendar month (default: the current
    month, so-far). Every stat is either real (derived from days/events/chat
    already recorded) or explicitly marked absent — nothing here is invented
    to fill a slide, the way the old analytics/findings seeding used to be.
    """
    with _LOCK:
        data = _load()
        days_map = data["days"]
        events = data.get("events", [])
        threads = data.get("chat_threads", [])
        active_chat = data.get("chat", [])
        app_usage = data.get("app_usage", {})
        track_apps = bool(data["settings"].get("track_app_usage"))

    today = date.today()
    y = year or today.year
    m = month or today.month
    # Every date string in [y-m-01, min(today, last day of y-m)].
    first = date(y, m, 1)
    last_day = (date(y + 1, 1, 1) if m == 12 else date(y, m + 1, 1)) - timedelta(days=1)
    last_day = min(last_day, today)
    month_days: List[str] = []
    d = first
    while d <= last_day:
        month_days.append(d.isoformat())
        d += timedelta(days=1)

    # --- Battery + focus trend -------------------------------------------
    battery_vals = [days_map[k]["metrics"]["mental_battery"] for k in month_days if k in days_map]
    focus_vals = [days_map[k]["metrics"]["focus_score"] for k in month_days if k in days_map]
    tracked_days = sorted(k for k in month_days if k in days_map)

    # --- Moments & check-ins (from events, no raw text ever stored there) --
    def _in_month(ts: str) -> bool:
        try:
            dt = datetime.fromisoformat(ts)
        except ValueError:
            return False
        return first <= dt.date() <= last_day
    month_events = [e for e in events if _in_month(e.get("ts", ""))]
    moments_count = len(month_events)
    crisis_count = sum(1 for e in month_events if _LEVEL_ORDER.get(e.get("level"), 0) >= 4)
    # Longest run of consecutive tracked days with NO flagged event >= moderate —
    # a "calm streak", framed as care rather than a gamified pressure metric.
    calm_streak = 0
    best_calm = 0
    flagged_days = {datetime.fromisoformat(e["ts"]).date().isoformat()
                    for e in month_events if _LEVEL_ORDER.get(e.get("level"), 0) >= 2}
    for k in month_days:
        if k in flagged_days:
            calm_streak = 0
        elif k in tracked_days:
            calm_streak += 1
            best_calm = max(best_calm, calm_streak)

    # --- Coping Chat usage ---------------------------------------------
    def _msg_in_month(msg: Dict[str, Any]) -> bool:
        return _in_month(msg.get("ts", "")) if msg.get("ts") else False
    month_msgs = [m for m in active_chat if m.get("role") == "user" and _msg_in_month(m)]
    for t in threads:
        ts = t.get("ts", "")
        try:
            in_month = ts and first <= datetime.fromisoformat(ts).date() <= last_day
        except ValueError:
            in_month = False
        if in_month:
            month_msgs.extend(mm for mm in (t.get("messages") or [])
                               if mm.get("role") == "user")
    chat_message_count = len(month_msgs)

    # --- Top active hours-of-day (from event timestamps — always available,
    #     no opt-in needed: it's WHEN something was noticed, not what app) ---
    from collections import Counter
    hour_counts = Counter(datetime.fromisoformat(e["ts"]).hour for e in month_events
                           if e.get("ts"))
    top_hours = []
    for hour, count in hour_counts.most_common(3):
        label = (f"{hour%12 or 12} {'AM' if hour<12 else 'PM'} – "
                  f"{(hour+1)%12 or 12} {'AM' if hour+1<12 or hour+1==24 else 'PM'}")
        top_hours.append({"label": label, "count": count})

    # --- Top apps (opt-in only) ------------------------------------------
    top_apps: List[Dict[str, Any]] = []
    if track_apps:
        totals: Dict[str, float] = {}
        for k in month_days:
            for name, secs in app_usage.get(k, {}).items():
                totals[name] = totals.get(name, 0.0) + secs
        for name, secs in sorted(totals.items(), key=lambda kv: -kv[1])[:3]:
            top_apps.append({"name": name, "minutes": round(secs / 60)})

    has_any = bool(tracked_days) or moments_count or chat_message_count or bool(top_apps)
    return {
        "year": y, "month": m,
        "days_tracked": len(tracked_days),
        "days_in_range": len(month_days),
        "empty": not has_any,
        "avg_battery": round(sum(battery_vals) / len(battery_vals)) if battery_vals else None,
        "avg_focus": round(sum(focus_vals) / len(focus_vals)) if focus_vals else None,
        "moments_count": moments_count,
        "crisis_count": crisis_count,
        "calm_streak_days": best_calm,
        "chat_message_count": chat_message_count,
        "top_hours": top_hours,
        "top_apps": top_apps,
        "app_tracking_on": track_apps,
    }


# ---------------------------------------------------------------------------
# Events + Layer-4 trend gating
# ---------------------------------------------------------------------------

def _append_event(data: Dict[str, Any], layer: int, level: str, category: str) -> None:
    # Monotonic counter that survives the 500-event cap, so the web app can tell
    # a genuinely new event from one the user already dismissed.
    data["event_seq"] = int(data.get("event_seq") or len(data["events"])) + 1
    data["events"].append({
        "ts": datetime.now().isoformat(timespec="seconds"),
        "layer": layer, "level": level, "category": category,
    })
    data["events"] = data["events"][-500:]  # cap


def record_event(layer: int, level: str, category: str) -> None:
    with _LOCK:
        data = _load()
        _append_event(data, layer, level, category)
        _recompute_streak(data)
        _save(data)


# Passive monitors (Mac agent field reads, OCR, repeated /api/monitor posts)
# can submit the same text many times. The store never keeps raw text, so the
# repeat check uses a SHA-256 of the normalized string, held in memory only.
# A later, separate check-in with the same words still records after the window.
_DETECTION_DEDUP_SECONDS = 15 * 60
_recent_detections: Dict[str, Dict[str, float]] = {}


def _detection_fingerprint(text: str) -> str:
    """Normalize case, whitespace (including non-breaking spaces), and
    punctuation so OCR/field re-reads of the same writing match."""
    import unicodedata
    t = unicodedata.normalize("NFKC", text or "").lower()
    t = "".join(" " if (ch.isspace() or unicodedata.category(ch).startswith("P")) else ch for ch in t)
    normalized = " ".join(t.split())
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


def claim_detection(text: str, window_s: int = _DETECTION_DEDUP_SECONDS) -> bool:
    """Atomically check-and-remember. Returns True if this normalized text was
    already claimed inside the window (caller must NOT record it again);
    otherwise records the claim and returns False. One lock covers both steps,
    so simultaneous posts of the same text cannot both record."""
    fp = _detection_fingerprint(text)
    now = time.time()
    with _LOCK:
        bucket = _recent_detections.setdefault(_data_path(), {})
        cutoff = now - _DETECTION_DEDUP_SECONDS
        for key in [k for k, seen_at in bucket.items() if seen_at < cutoff]:
            del bucket[key]
        seen_at = bucket.get(fp)
        if seen_at is not None and (now - seen_at) < window_s:
            return True
        bucket[fp] = now
        return False


def seen_recent_detection(text: str, window_s: int = _DETECTION_DEDUP_SECONDS) -> bool:
    """True if this same normalized text was already recorded inside the window."""
    fp = _detection_fingerprint(text)
    now = time.time()
    with _LOCK:
        seen_at = _recent_detections.get(_data_path(), {}).get(fp)
        return seen_at is not None and (now - seen_at) < window_s


def remember_detection(text: str) -> None:
    """Remember a fingerprint after a detection was actually recorded."""
    claim_detection(text)


def crisis_count_24h() -> int:
    """How many separate crisis-level events in the last 24 hours.

    Drives auto-escalation: a single crisis message is not enough, but a
    repeated pattern within a day is. Counts events, not messages, so the same
    text re-scanned by the agent's polling loop does not inflate it — the
    pipeline records one event per distinct detection.
    """
    with _LOCK:
        data = _load()
        cutoff = datetime.now() - timedelta(hours=24)
        n = 0
        for e in data.get("events", []):
            if _LEVEL_ORDER.get(e.get("level"), 0) < 4:
                continue
            try:
                if datetime.fromisoformat(e["ts"]) >= cutoff:
                    n += 1
            except (ValueError, KeyError):
                continue
        return n


def mark_auto_sent() -> None:
    """Record that the automatic note went out, so it fires once per episode."""
    with _LOCK:
        data = _load()
        data["last_auto_send"] = datetime.now().isoformat()
        _save(data)


def auto_sent_recently(hours: int = 24) -> bool:
    """True if an automatic note already went out inside `hours`."""
    with _LOCK:
        ts = _load().get("last_auto_send")
    if not ts:
        return False
    try:
        return datetime.fromisoformat(ts) >= datetime.now() - timedelta(hours=hours)
    except ValueError:
        return False


def _recompute_streak(data: Dict[str, Any]) -> None:
    """Count distinct recent days that carried any flagged event."""
    cutoff = datetime.now() - timedelta(days=7)
    flagged_days = set()
    for e in data["events"]:
        try:
            ts = datetime.fromisoformat(e["ts"])
        except ValueError:
            continue
        if ts >= cutoff and _LEVEL_ORDER.get(e["level"], 0) >= 1:
            flagged_days.add(ts.date().isoformat())
    data["trend_streak"] = len(flagged_days)


def gating() -> Dict[str, Any]:
    """
    Decide what (if anything) should surface, from the event history.
      - urgent: a crisis/tier-3 event recently, OR all four layers fired AND the
        trend has persisted (streak >= 4 distinct flagged days).
      - gentle: content flags present but not urgent.
    """
    with _LOCK:
        data = _load()
        toggles = data["settings"]["toggles"]
        cutoff = datetime.now() - timedelta(days=4)
        recent = []
        for e in data["events"]:
            try:
                ts = datetime.fromisoformat(e["ts"])
            except ValueError:
                continue
            if ts >= cutoff:
                recent.append(e)
        layers_seen = {e["layer"] for e in recent}
        crisis = any(_LEVEL_ORDER.get(e["level"], 0) >= 4 for e in recent)
        content = any(e["layer"] in (1, 2) for e in recent)
        streak = data["trend_streak"]
        gate_ok = toggles.get("trend", True)

        urgent = crisis or (layers_seen >= {1, 2, 3} and streak >= 4 and gate_ok)
        gentle = (content or streak >= 2) and not urgent
        events = data.get("events") or []
        last_event = events[-1]["ts"] if events else None
        return {"gentle": bool(gentle), "urgent": bool(urgent),
                "streak": streak, "layers": sorted(layers_seen),
                "last_event": last_event, "event_count": len(events),
                "event_seq": int(data.get("event_seq") or len(events))}


# ---------------------------------------------------------------------------
# Chat history
# ---------------------------------------------------------------------------

def add_chat(role: str, content: str) -> None:
    with _LOCK:
        data = _load()
        data["chat"].append({"role": role, "content": content,
                             "ts": datetime.now().isoformat(timespec="seconds")})
        data["chat"] = data["chat"][-200:]
        _save(data)


def get_chat() -> List[Dict[str, Any]]:
    with _LOCK:
        return _load()["chat"]


def clear_chat() -> None:
    with _LOCK:
        data = _load()
        data["chat"] = []
        _save(data)


# --- Multiple chat threads (ChatGPT-style history) -------------------------
#
# `data["chat"]` stays the ACTIVE conversation, so every existing caller keeps
# working unchanged. Past conversations are archived in `data["chat_threads"]`
# as {id, title, messages, ts}. Starting a new chat archives the current one.

def _thread_title(messages: List[Dict[str, Any]]) -> str:
    """Name a thread after its first user message, trimmed."""
    for m in messages:
        if m.get("role") == "user":
            t = " ".join((m.get("content") or "").split())
            return (t[:44] + "…") if len(t) > 44 else (t or "New conversation")
    return "New conversation"


def list_threads() -> List[Dict[str, Any]]:
    """Archived threads, newest first, plus whether the active chat has content."""
    with _LOCK:
        data = _load()
        out = []
        for t in reversed(data.get("chat_threads", [])):
            out.append({"id": t.get("id"), "title": t.get("title") or "Conversation",
                        "ts": t.get("ts"), "count": len(t.get("messages") or [])})
        return out


def new_thread() -> None:
    """Archive the current conversation and start an empty one."""
    with _LOCK:
        data = _load()
        cur = data.get("chat") or []
        # Only archive if there's a real exchange (not just the greeting).
        if any(m.get("role") == "user" for m in cur):
            data.setdefault("chat_threads", []).append({
                "id": datetime.now().strftime("%Y%m%d%H%M%S%f"),
                "title": _thread_title(cur),
                "messages": cur,
                "ts": datetime.now().isoformat(timespec="seconds"),
            })
            data["chat_threads"] = data["chat_threads"][-50:]   # keep the last 50
        data["chat"] = []
        _save(data)


def open_thread(thread_id: str) -> bool:
    """Make an archived thread the active one (archiving whatever's open)."""
    with _LOCK:
        data = _load()
        threads = data.get("chat_threads", [])
        idx = next((i for i, t in enumerate(threads) if t.get("id") == thread_id), None)
        if idx is None:
            return False
        cur = data.get("chat") or []
        if any(m.get("role") == "user" for m in cur):
            threads.append({
                "id": datetime.now().strftime("%Y%m%d%H%M%S%f"),
                "title": _thread_title(cur), "messages": cur,
                "ts": datetime.now().isoformat(timespec="seconds"),
            })
            idx = next((i for i, t in enumerate(threads) if t.get("id") == thread_id), None)
        picked = threads.pop(idx)
        data["chat"] = picked.get("messages") or []
        data["chat_threads"] = threads
        _save(data)
        return True


def delete_thread(thread_id: str) -> bool:
    with _LOCK:
        data = _load()
        threads = data.get("chat_threads", [])
        n = len(threads)
        data["chat_threads"] = [t for t in threads if t.get("id") != thread_id]
        if len(data["chat_threads"]) == n:
            return False
        _save(data)
        return True


# ---------------------------------------------------------------------------
# Export / wipe
# ---------------------------------------------------------------------------

def export() -> Dict[str, Any]:
    with _LOCK:
        return _load()


def wipe() -> None:
    with _LOCK:
        if os.path.exists(_data_path()):
            os.remove(_data_path())


# ---------------------------------------------------------------------------
# Moments (history) · connection status · baseline reset
# ---------------------------------------------------------------------------

_LAYER_LABEL = {1: "Keyword", 2: "Semantic", 3: "Behavioral", 4: "Trend gate"}


def moments(limit: int = 50) -> List[Dict[str, Any]]:
    """A human timeline of past surfaced signals (newest first). No raw text."""
    with _LOCK:
        data = _load()
        out: List[Dict[str, Any]] = []
        for e in reversed(data["events"]):
            if e.get("level", "none") == "none":
                continue
            try:
                dt = datetime.fromisoformat(e["ts"])
            except ValueError:
                continue
            cat = (e.get("category") or "").replace("_", " ")
            if cat in ("", "none"):
                cat = "general concern"
            out.append({
                "date": dt.strftime("%b %d"),
                "time": dt.strftime("%I:%M %p").lstrip("0"),
                "level": e.get("level"),
                "category": cat,
                "source": _LAYER_LABEL.get(e.get("layer"), "Signal"),
            })
            if len(out) >= limit:
                break
        return out


def status() -> Dict[str, Any]:
    with _LOCK:
        data = _load()
        days = data["days"]
        return {
            "toggles": data["settings"]["toggles"],
            "events": len(data["events"]),
            "days_tracked": len(days),
            "last_day": (max(days) if days else None),
            "last_event": (data["events"][-1]["ts"] if data["events"] else None),
            "event_seq": int(data.get("event_seq") or len(data["events"])),
            "streak": data["trend_streak"],
        }


def reset_baseline() -> None:
    """Forget learned behavior + history, keep settings/contact."""
    with _LOCK:
        data = _load()
        data["days"] = {}
        data["events"] = []
        data["trend_streak"] = 0
        _save(data)
