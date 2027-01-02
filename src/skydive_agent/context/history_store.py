"""Persistent dual-format session memory (`history.txt` + structured `events.jsonl` + `frames/`).

Every initial screenshot, post-action screenshot, user utterance/text, streamed
action, low-think reflection JSON, recall, and slow-model bash execution is persisted
chronologically with millisecond timestamps.

Supports rich range recall (`recall_window`) returning BOTH:
  1. All operations/events recorded in `history.txt` within a time window OR turn/seq range
  2. Evenly sampled screenshots (`frames/seq_*.jpg`) captured within that exact interval
so the Slow Planner/Verifier can inspect earlier actions AND earlier screens on demand.
"""
from __future__ import annotations

import json
import os
import re
import shlex
import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from ..types import ActionResult, ReflectionDecision, ScreenFrame, format_ts

_FRAME_SUFFIXES = (".jpg", ".jpeg", ".png")
_FRAME_PRUNE_LOW_WATER = 0.85  # after crossing a limit, trim down to 85% so scans stay amortized O(1)
_FRAME_AGE_SCAN_INTERVAL_S = 60.0  # how often an age-only retention policy rescans `frames/`


# Redact recognizable credentials in the archive without changing live command arguments.
_REDACTED = "[REDACTED]"
_SECRET_NAME = (
    r"(?<![a-z0-9])(?:password|passwd|secret|(?:api|private)[ _-]?key|"
    r"(?:access[ _-]?|refresh[ _-]?)?token|密码|密钥|令牌)"
)
_SECRET_FIELD = re.compile(_SECRET_NAME + r"$", re.I)
_SECRET_ASSIGNMENT = re.compile(
    rf"""(?P<label>{_SECRET_NAME}["']?[ \t]*(?:[:=：]|是|\bis\b)[ \t]*|--{_SECRET_NAME}[ \t]+)"""
    r"""(?P<value>\[REDACTED\]|"(?:\\.|[^"\\\r\n])*"?|'(?:\\.|[^'\\\r\n])*'?|[^\s,;&"')}\]]+)""",
    re.I,
)
_AUTH_VALUE = re.compile(r"\b(Bearer|Authorization:[ \t]*Basic)[ \t]+[A-Za-z0-9._~+/=-]+", re.I)
_PREFIXED_KEY = re.compile(
    r"\b(?:(?:sk-|gh[pousr]_|github_pat_|glpat-|xox[baprs]-)[\w-]{16,}|(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[\w-]{35})"
)


def _redact_text(text: str) -> str:
    def mask(m: re.Match[str]) -> str:
        quote = m["value"][0] if m["value"][0] in "\"'" else ""
        return m["label"] + quote + _REDACTED + quote

    text = _AUTH_VALUE.sub(r"\1 " + _REDACTED, text)
    text = _SECRET_ASSIGNMENT.sub(mask, text)
    return _PREFIXED_KEY.sub(_REDACTED, text)


def _redact_fields(value: Any) -> Any:
    if isinstance(value, str):
        return _redact_text(value)
    if isinstance(value, dict):
        return {k: _REDACTED if _SECRET_FIELD.search(k) else _redact_fields(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_redact_fields(item) for item in value]
    return value


@dataclass(frozen=True)
class FrameRetentionPolicy:
    """Bounded on-disk retention for archived screenshots in `frames/`.

    Any limit `<= 0` disables that dimension. The newest `min_keep` frames are
    always retained (and `min_keep` is clamped to at least 1 so the frame that
    was just saved is never removed). When a count/byte limit is crossed, the
    oldest frames are deleted down to a low-water mark (85% of the limit) so a
    7x24 session does not rescan the directory on every single capture.
    """

    max_files: int = 4000
    max_bytes: int = 1 << 30  # 1 GiB
    max_age_s: float = 0.0  # 0 = no age-based expiry
    min_keep: int = 64

    @property
    def enabled(self) -> bool:
        return self.max_files > 0 or self.max_bytes > 0 or self.max_age_s > 0


@dataclass
class FramePruneResult:
    deleted_files: int = 0
    freed_bytes: int = 0
    kept_files: int = 0
    kept_bytes: int = 0


def frame_retention_from_config(ctx: Any) -> FrameRetentionPolicy:
    """Build a `FrameRetentionPolicy` from `ContextConfig` (tolerates missing attrs for old callers)."""
    return FrameRetentionPolicy(
        max_files=int(getattr(ctx, "frame_retention_max_files", 4000)),
        max_bytes=int(getattr(ctx, "frame_retention_max_bytes", 1 << 30)),
        max_age_s=max(0.0, float(getattr(ctx, "frame_retention_max_age_hours", 0.0))) * 3600.0,
        min_keep=int(getattr(ctx, "frame_retention_min_keep", 64)),
    )


_LINE_TS_RE = re.compile(r"^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?:\.\d+)?)\]")
_SCREENSHOT_RE = re.compile(
    r"\[SCREENSHOT:([^\]]+)\]\s+seq=(\d+)\s+size=(\d+)x(\d+)\s+file=(\S+)"
)
_FULL_DT_RE = re.compile(r"^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?$")
_DATE_ONLY_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_TIME_ONLY_RE = re.compile(r"^\d{1,2}:\d{2}(?::\d{2}(?:\.\d+)?)?$")
_REL_DUR_RE = re.compile(
    r"^(\d+(?:\.\d+)?)\s*(s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days)$",
    re.IGNORECASE,
)
_INT_RANGE_RE = re.compile(r"^(\d+)\s*(?:-|\.\.)\s*(\d+)$")


@dataclass
class HistoryRecallResult:
    start_ts_str: str
    end_ts_str: str
    keyword: str = ""
    lines: list[str] = field(default_factory=list)
    frames: list[ScreenFrame] = field(default_factory=list)
    total_matched_lines: int = 0
    total_matched_frames: int = 0
    range_desc: str = ""

    def format_text(self, max_chars: int = 3800) -> str:
        scope = self.range_desc or f"{self.start_ts_str} .. {self.end_ts_str}"
        header = (
            f"Window: {scope}"
            + (f" | filter={self.keyword!r}" if self.keyword else "")
            + f" | matched_lines={self.total_matched_lines} | attached_screenshots={len(self.frames)}/{self.total_matched_frames}"
        )
        if not self.lines:
            return header + "\n(No archived events found in this range.)"
        body_lines: list[str] = []
        used = len(header) + 1
        for ln in self.lines:
            if used + len(ln) + 1 > max_chars:
                body_lines.append("... (truncated; narrow the time/turn range or use run_bash on history.txt / events.jsonl)")
                break
            body_lines.append(ln)
            used += len(ln) + 1
        if self.frames:
            frame_list = ", ".join(
                f"seq={f.seq}@{f.ts_str}({f.width}x{f.height})" for f in self.frames
            )
            body_lines.append(f"[Attached recalled screenshots in chronological order: {frame_list}]")
        return header + "\n" + "\n".join(body_lines)


def _parse_ts_str(raw: str, *, default_date: datetime | None = None) -> datetime | None:
    s = raw.strip().replace("T", " ")
    if not s:
        return None
    for fmt in ("%Y-%m-%d %H:%M:%S.%f", "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return datetime.strptime(s, fmt)
        except ValueError:
            pass
    base = default_date or datetime.now()
    for fmt in ("%H:%M:%S.%f", "%H:%M:%S", "%H:%M"):
        try:
            t = datetime.strptime(s, fmt)
            return base.replace(hour=t.hour, minute=t.minute, second=t.second, microsecond=t.microsecond)
        except ValueError:
            pass
    return None


def _parse_relative_seconds(tok: str) -> float | None:
    m = _REL_DUR_RE.match(tok.strip())
    if not m:
        return None
    val = float(m.group(1))
    unit = m.group(2).lower()
    if unit.startswith("d"):
        return val * 86400.0
    if unit.startswith("h"):
        return val * 3600.0
    if unit.startswith("m"):
        return val * 60.0
    return val


def _parse_clock_time(raw: str) -> tuple[int, int, int, int] | None:
    """Return `(hour, minute, second, microsecond)` for a clock-only string like `23:55:00`, else None."""
    s = raw.strip()
    if not _TIME_ONLY_RE.match(s):
        return None
    parts = s.split(":")
    try:
        hour, minute = int(parts[0]), int(parts[1])
        second, micro = 0, 0
        if len(parts) == 3:
            if "." in parts[2]:
                sec_s, frac = parts[2].split(".", 1)
                second = int(sec_s)
                micro = int(frac.ljust(6, "0")[:6])
            else:
                second = int(parts[2])
    except ValueError:
        return None
    if not (0 <= hour <= 23 and 0 <= minute <= 59 and 0 <= second <= 59):
        return None
    return hour, minute, second, micro


def _at_clock(day: Any, clock: tuple[int, int, int, int]) -> datetime:
    hour, minute, second, micro = clock
    return datetime(day.year, day.month, day.day, hour, minute, second, micro)


def _expand_end_time(raw: str, end_dt: datetime) -> datetime:
    """Match the historical end-of-range padding (`08:26` -> :59.999999, date-only -> 23:59:59.999999)."""
    s = raw.strip()
    if "." in s:
        return end_dt
    if _DATE_ONLY_RE.match(s):
        return end_dt + timedelta(hours=23, minutes=59, seconds=59, microseconds=999999)
    if len(s.split(":")) == 2:
        return end_dt + timedelta(seconds=59, microseconds=999999)
    return end_dt + timedelta(microseconds=999999)


def _resolve_time_window(
    entries: list[tuple[datetime, list[str], Path]],
    start: str | None,
    end: str | None,
    last_seconds: float | None,
) -> tuple[datetime, datetime]:
    """Resolve a recall window against the recorded timeline (handles clock-only ranges across midnight).

    A 7x24 session spans dates, so `recall_history 23:55:00 23:59:00` issued after midnight must map to
    the most recent day that actually contains matching entries, and `23:50-00:10` must be allowed to
    cross midnight instead of collapsing into an almost-full-day range.
    """
    first_dt, last_dt = entries[0][0], entries[-1][0]
    if last_seconds is not None and last_seconds > 0:
        return last_dt - timedelta(seconds=last_seconds), last_dt
    if not start and not end:
        return first_dt, last_dt

    ref_date = last_dt.date()
    start_clock = _parse_clock_time(start) if start else None
    end_clock = _parse_clock_time(end) if end else None

    if start_clock is not None and end_clock is not None:
        # Anchor on every recorded day (and the day before it, for ranges crossing midnight) so a
        # week-long session still finds the most recent matching occurrence, not just the last 2-3 days.
        anchor_days = {dt.date() for dt, _, _ in entries}
        anchor_days |= {day - timedelta(days=1) for day in list(anchor_days)}
        anchor_days.add(ref_date)
        anchor_days.add(ref_date - timedelta(days=1))
        candidates: list[tuple[datetime, datetime]] = []
        for anchor in sorted(anchor_days, reverse=True):
            if start_clock <= end_clock:
                s_dt = _at_clock(anchor, start_clock)
                e_dt = _expand_end_time(end or "", _at_clock(anchor, end_clock))
            else:  # crosses midnight, e.g. 23:50 -> 00:10
                s_dt = _at_clock(anchor, start_clock)
                e_dt = _expand_end_time(end or "", _at_clock(anchor + timedelta(days=1), end_clock))
            candidates.append((s_dt, e_dt))
        for s_dt, e_dt in candidates:  # most recent anchor first
            if any(s_dt <= dt <= e_dt for dt, _, _ in entries):
                return s_dt, e_dt
        past = [(s_dt, e_dt) for s_dt, e_dt in candidates if s_dt <= last_dt]
        if past:
            return max(past, key=lambda pair: pair[0])
        return candidates[0]

    start_dt = None if start_clock is not None else (_parse_ts_str(start, default_date=ref_date) if start else None)
    end_dt = None if end_clock is not None else (_parse_ts_str(end, default_date=ref_date) if end else None)
    if end_dt is not None and end:
        end_dt = _expand_end_time(end, end_dt)

    if start_clock is not None:
        # Clock-only start: take the latest occurrence at or before the resolved end.
        if end_dt is None:
            end_dt = last_dt
        s_dt = _at_clock(end_dt.date(), start_clock)
        if s_dt > end_dt:
            s_dt -= timedelta(days=1)
        return s_dt, end_dt
    if end_clock is not None:
        # Clock-only end: take the earliest occurrence at or after the resolved start.
        if start_dt is None:
            start_dt = first_dt
            e_dt = _at_clock(last_dt.date(), end_clock)
        else:
            e_dt = _at_clock(start_dt.date(), end_clock)
        if e_dt < start_dt:
            e_dt += timedelta(days=1)
        return start_dt, _expand_end_time(end or "", e_dt)

    if start_dt is not None and end_dt is None:
        end_dt = last_dt
    if start_dt is None and end_dt is None:
        start_dt, end_dt = first_dt, last_dt
    if start_dt > end_dt:
        start_dt, end_dt = end_dt, start_dt
    return start_dt, end_dt


def _sample_evenly(items: list[ScreenFrame], max_items: int) -> list[ScreenFrame]:
    if max_items <= 0 or len(items) <= max_items:
        return items[: max(0, max_items)]
    if max_items == 1:
        return [items[-1]]
    n = len(items)
    indices = [round(i * (n - 1) / (max_items - 1)) for i in range(max_items)]
    seen: set[int] = set()
    out: list[ScreenFrame] = []
    for idx in indices:
        if idx not in seen:
            seen.add(idx)
            out.append(items[idx])
    return out


def parse_recall_directive(plan: str) -> dict[str, Any] | None:
    """Parse a slow-model `recall_history` / `search_history` directive from `next_action_plan`.

    Supported forms (keeps the slow model's 3-key JSON schema unchanged):
      - Time window:
          `recall_history 08:25:00 08:26:30`
          `recall_history 08:25:00-08:26:30` / `recall_history 08:25 08:27 "arxiv"`
          `recall_history 2026-12-16 08:25:00 2026-12-16 08:26:30`
          `recall_history last 5m` / `recall_history last 120s "PDF"`
      - Turn / entry / frame-seq range:
          `recall_history turns 1-5` / `recall_history turns 2 6`
          `recall_history entries 1..10`
          `recall_history seq 3-8`
      - Keyword-only fallback:
          `recall_history "arxiv"` / `search_history "arxiv"`
    """
    text = (plan or "").strip()
    if not text:
        return None
    first_line = text.splitlines()[0].strip()
    m = re.match(r"^(?:recall_history|search_history)\b(.*)$", first_line, re.IGNORECASE)
    if not m:
        return None
    rest = m.group(1).strip()
    base_res = {
        "start": None,
        "end": None,
        "last_seconds": None,
        "keyword": "",
        "range_kind": None,
        "range_start": None,
        "range_end": None,
    }
    if not rest:
        return {**base_res, "last_seconds": 300.0}

    try:
        tokens = shlex.split(rest)
    except ValueError:
        tokens = rest.split()
    if not tokens:
        return {**base_res, "last_seconds": 300.0}

    # Form 0: `turns|entries|steps|seq <A>-<B>` or `<A> <B>`
    if tokens[0].lower() in ("turn", "turns", "entry", "entries", "step", "steps", "seq", "frames") and len(tokens) >= 2:
        rk = "seq" if tokens[0].lower() in ("seq", "frames") else "entries"
        m_rng = _INT_RANGE_RE.match(tokens[1])
        if m_rng:
            a, b = int(m_rng.group(1)), int(m_rng.group(2))
            kw = " ".join(tokens[2:]).strip()
            return {**base_res, "range_kind": rk, "range_start": min(a, b), "range_end": max(a, b), "keyword": kw}
        if tokens[1].isdigit():
            a = int(tokens[1])
            idx_next = 2
            if idx_next < len(tokens) and tokens[idx_next].lower() in ("to", "~", "-", ".."):
                idx_next += 1
            if idx_next < len(tokens) and tokens[idx_next].isdigit():
                b = int(tokens[idx_next])
                kw = " ".join(tokens[idx_next + 1 :]).strip()
                return {**base_res, "range_kind": rk, "range_start": min(a, b), "range_end": max(a, b), "keyword": kw}
            kw = " ".join(tokens[2:]).strip()
            return {**base_res, "range_kind": rk, "range_start": a, "range_end": a, "keyword": kw}

    # Expand compact `HH:MM:SS-HH:MM:SS` or `HH:MM..HH:MM`
    expanded: list[str] = []
    for tok in tokens:
        if ".." in tok and not tok.startswith(".."):
            parts = [p for p in tok.split("..", 1) if p]
            if len(parts) == 2 and _TIME_ONLY_RE.match(parts[0]) and _TIME_ONLY_RE.match(parts[1]):
                expanded.extend(parts)
                continue
        if "-" in tok and not re.match(r"^\d{4}-\d{2}-\d{2}", tok):
            parts = [p for p in tok.split("-", 1) if p]
            if len(parts) == 2 and _TIME_ONLY_RE.match(parts[0]) and _TIME_ONLY_RE.match(parts[1]):
                expanded.extend(parts)
                continue
        expanded.append(tok)

    # Filter connector words like "to" / "~" between two timestamps
    cleaned: list[str] = []
    i = 0
    while i < len(expanded):
        tok = expanded[i]
        if (
            re.match(r"^\d{4}-\d{2}-\d{2}$", tok)
            and i + 1 < len(expanded)
            and _TIME_ONLY_RE.match(expanded[i + 1])
        ):
            cleaned.append(f"{tok} {expanded[i + 1]}")
            i += 2
            continue
        if tok.lower() in ("to", "~", "->", "—", "–") and cleaned:
            i += 1
            continue
        cleaned.append(tok)
        i += 1

    # Form 1: `last <duration> [keyword...]`
    if cleaned and cleaned[0].lower() == "last" and len(cleaned) >= 2:
        secs = _parse_relative_seconds(cleaned[1])
        if secs is not None:
            kw = " ".join(cleaned[2:]).strip()
            return {**base_res, "last_seconds": secs, "keyword": kw}
        if len(cleaned) >= 3:
            secs = _parse_relative_seconds(cleaned[1] + cleaned[2])
            if secs is not None:
                kw = " ".join(cleaned[3:]).strip()
                return {**base_res, "last_seconds": secs, "keyword": kw}

    # Expand friendly day shortcuts (`yesterday` / `昨天`, `today` / `今天`) into date strings
    if cleaned and cleaned[0].lower() in ("yesterday", "昨天", "today", "今天"):
        day_dt = datetime.now() - (timedelta(days=1) if cleaned[0].lower() in ("yesterday", "昨天") else timedelta(days=0))
        day_s = day_dt.strftime("%Y-%m-%d")
        kw = " ".join(cleaned[1:]).strip()
        return {**base_res, "start": f"{day_s} 00:00:00", "end": f"{day_s} 23:59:59", "keyword": kw}

    # Form 2: `<start_ts> [<end_ts>] [keyword...]`
    is_ts = lambda s: bool(_FULL_DT_RE.match(s) or _DATE_ONLY_RE.match(s) or _TIME_ONLY_RE.match(s))
    if cleaned and is_ts(cleaned[0]):
        start = cleaned[0]
        if len(cleaned) >= 2 and is_ts(cleaned[1]):
            end = cleaned[1]
            kw = " ".join(cleaned[2:]).strip()
        else:
            end = start if _DATE_ONLY_RE.match(start) else None
            kw = " ".join(cleaned[1:]).strip()
        return {**base_res, "start": start, "end": end, "keyword": kw}

    # Form 3: relative duration without `last` (e.g. `recall_history 5m`)
    if cleaned:
        secs = _parse_relative_seconds(cleaned[0])
        if secs is not None:
            kw = " ".join(cleaned[1:]).strip()
            return {**base_res, "last_seconds": secs, "keyword": kw}

    # Form 4: keyword-only fallback
    return {**base_res, "keyword": " ".join(cleaned).strip()}


class HistoryStore:
    def __init__(
        self,
        runs_dir: str | Path = "runs",
        session_id: str | None = None,
        *,
        include_legacy_sessions: bool = False,
        frame_retention: FrameRetentionPolicy | None = None,
    ):
        self.session_id = session_id or (
            datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:6]
        )
        self.include_legacy_sessions = include_legacy_sessions
        base_runs = Path(runs_dir).expanduser()
        try:
            candidate_frames = base_runs / self.session_id / "frames"
            candidate_frames.mkdir(parents=True, exist_ok=True)
        except OSError:
            from ..config import _default_user_data_dir

            base_runs = _default_user_data_dir() / "runs"
            (base_runs / self.session_id / "frames").mkdir(parents=True, exist_ok=True)
        self.runs_root = base_runs
        self.session_dir = base_runs / self.session_id
        self.frames_dir = self.session_dir / "frames"
        self.history_path = self.session_dir / "history.txt"
        self.events_path = self.session_dir / "events.jsonl"
        self._event_seq = 0
        self._event_writer_id = uuid.uuid4().hex
        self._entry_cache: dict[str, tuple[int, int, list[tuple[datetime, list[str], Path]]]] = {}
        self.last_frame_seq: int = 0
        self.frame_retention = frame_retention if frame_retention is not None else FrameRetentionPolicy()
        self._frame_prune_lock = threading.Lock()
        self._frame_file_count = 0
        self._frame_total_bytes = 0
        self._last_frame_prune_at = time.time()
        self._scan_frame_files()
        if self.frame_retention.enabled:
            # Bound a resumed 7x24 session right away instead of waiting for the next capture.
            self.prune_frames()
        if not self.history_path.exists():
            self._append_line(
                f"=== SKYDIVE-AGENT SESSION {self.session_id} STARTED AT {format_ts()} ==="
            )
        else:
            self.last_frame_seq = self._scan_max_frame_seq(self.history_path)
            self._append_line(
                f"=== SKYDIVE-AGENT SESSION {self.session_id} RESUMED AT {format_ts()} ==="
            )

    @staticmethod
    def _scan_max_frame_seq(path: Path) -> int:
        max_seq = 0
        try:
            for ln in path.read_text(encoding="utf-8", errors="replace").splitlines():
                m = _SCREENSHOT_RE.search(ln)
                if m:
                    s = int(m.group(2))
                    if s > max_seq:
                        max_seq = s
        except OSError:
            pass
        return max_seq

    def _append_line(self, line: str) -> None:
        with self.history_path.open("a", encoding="utf-8") as fh:
            fh.write(_redact_text(line).rstrip("\n") + "\n")

    def _append_event(self, kind: str, *, ts: float | None = None, **fields: Any) -> None:
        self._event_seq += 1
        t = ts if ts is not None else time.time()
        rec = {
            "idx": self._event_seq,
            "event_id": uuid.uuid4().hex,
            "writer_id": self._event_writer_id,
            "ts": round(t, 3),
            "ts_str": format_ts(t),
            "kind": kind,
            **_redact_fields(fields),
        }
        with self.events_path.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")

    def _scan_frame_files(self) -> tuple[int, int]:
        """Count archived frame files and their total bytes in `frames/`."""
        count = 0
        total = 0
        try:
            with os.scandir(self.frames_dir) as it:
                for entry in it:
                    if not entry.name.startswith("seq_"):
                        continue
                    if Path(entry.name).suffix.lower() not in _FRAME_SUFFIXES:
                        continue
                    try:
                        if not entry.is_file():
                            continue
                        total += entry.stat().st_size
                    except OSError:
                        continue
                    count += 1
        except OSError:
            pass
        self._frame_file_count = count
        self._frame_total_bytes = total
        return count, total

    def prune_frames(self, *, now: float | None = None) -> FramePruneResult:
        """Enforce `frame_retention` on disk and return what was deleted/kept.

        Only `seq_*.{jpg,jpeg,png}` files inside this session's `frames/` are
        candidates; `history.txt` / `events.jsonl` stay append-only and
        `recall_window` already tolerates screenshots whose files were pruned.
        """
        policy = self.frame_retention
        if not policy.enabled:
            return FramePruneResult()
        now_t = time.time() if now is None else now
        with self._frame_prune_lock:
            files: list[tuple[int, str, int]] = []  # (mtime_ns, name, size)
            try:
                with os.scandir(self.frames_dir) as it:
                    for entry in it:
                        if not entry.name.startswith("seq_"):
                            continue
                        if Path(entry.name).suffix.lower() not in _FRAME_SUFFIXES:
                            continue
                        try:
                            if not entry.is_file():
                                continue
                            st = entry.stat()
                        except OSError:
                            continue
                        files.append((st.st_mtime_ns, entry.name, st.st_size))
            except OSError:
                return FramePruneResult()
            if not files:
                self._frame_file_count = 0
                self._frame_total_bytes = 0
                self._last_frame_prune_at = now_t
                return FramePruneResult()

            files.sort(key=lambda item: (item[0], item[1]))
            total_files = len(files)
            total_bytes = sum(sz for _, _, sz in files)
            floor = min(total_files, max(1, policy.min_keep))
            over_files = policy.max_files > 0 and total_files > policy.max_files
            over_bytes = policy.max_bytes > 0 and total_bytes > policy.max_bytes
            cutoff_ns = int((now_t - policy.max_age_s) * 1e9) if policy.max_age_s > 0 else None
            over_age = cutoff_ns is not None and any(m < cutoff_ns for m, _, _ in files[: total_files - floor])
            if not (over_files or over_bytes or over_age):
                self._frame_file_count = total_files
                self._frame_total_bytes = total_bytes
                self._last_frame_prune_at = now_t
                return FramePruneResult(kept_files=total_files, kept_bytes=total_bytes)

            target_files = total_files
            if over_files:
                low = max(floor, int(policy.max_files * _FRAME_PRUNE_LOW_WATER))
                target_files = max(floor, min(low, policy.max_files))
            target_bytes = total_bytes
            if over_bytes:
                target_bytes = max(0, int(policy.max_bytes * _FRAME_PRUNE_LOW_WATER))

            kept_files = total_files
            kept_bytes = total_bytes
            deleted = 0
            freed = 0
            for mtime_ns, name, size in files:
                if kept_files <= floor:
                    break
                age_hit = cutoff_ns is not None and mtime_ns < cutoff_ns
                count_hit = over_files and kept_files > target_files
                bytes_hit = over_bytes and kept_bytes > target_bytes
                if not (age_hit or count_hit or bytes_hit):
                    break
                try:
                    (self.frames_dir / name).unlink()
                except FileNotFoundError:
                    pass
                except OSError:
                    continue  # locked by a reader (e.g. Windows): keep counters and try the next oldest
                deleted += 1
                freed += size
                kept_files -= 1
                kept_bytes -= size

            self._frame_file_count = kept_files
            self._frame_total_bytes = kept_bytes
            self._last_frame_prune_at = now_t
            return FramePruneResult(deleted_files=deleted, freed_bytes=freed, kept_files=kept_files, kept_bytes=kept_bytes)

    def _maybe_prune_frames(self) -> None:
        """Amortized retention check: O(1) on the capture hot path, directory scan only when needed."""
        policy = self.frame_retention
        if not policy.enabled:
            return
        now = time.time()
        over_count = policy.max_files > 0 and self._frame_file_count > policy.max_files
        over_bytes = policy.max_bytes > 0 and self._frame_total_bytes > policy.max_bytes
        age_due = policy.max_age_s > 0 and (now - self._last_frame_prune_at) >= _FRAME_AGE_SCAN_INTERVAL_S
        if over_count or over_bytes or age_due:
            self.prune_frames(now=now)

    def save_frame(self, frame: ScreenFrame, *, label: str = "frame") -> ScreenFrame:
        stamp = datetime.fromtimestamp(frame.ts).strftime("%Y%m%d_%H%M%S_%f")[:-3]
        ext = "png" if "png" in frame.mime_type.lower() else "jpg"
        fname = f"seq_{frame.seq:04d}_{label}_{stamp}.{ext}"
        fpath = self.frames_dir / fname
        try:
            already_exists = fpath.exists()
        except OSError:
            already_exists = False
        fpath.write_bytes(frame.jpeg_bytes)
        if not already_exists:
            with self._frame_prune_lock:
                self._frame_file_count += 1
                self._frame_total_bytes += len(frame.jpeg_bytes)
        self._maybe_prune_frames()
        rel = f"frames/{fname}"
        self._append_line(
            f"[{frame.ts_str}] [SCREENSHOT:{label}] seq={frame.seq} size={frame.width}x{frame.height} file={rel}"
        )
        self._append_event(
            "screenshot",
            ts=frame.ts,
            label=label,
            seq=frame.seq,
            width=frame.width,
            height=frame.height,
            file=rel,
        )
        return ScreenFrame(
            jpeg_bytes=frame.jpeg_bytes,
            width=frame.width,
            height=frame.height,
            seq=frame.seq,
            ts=frame.ts,
            mime_type=frame.mime_type,
            saved_path=str(fpath),
            display_bounds=frame.display_bounds,
            display_id=frame.display_id,
        )

    def log_user_input(self, text: str, *, source: str, ts: float | None = None) -> None:
        self._append_line(f"[{format_ts(ts)}] [USER:{source}] {text}")
        self._append_event("user_input", ts=ts, source=source, text=text)

    def log_actions(self, step: int, raw_lines: str, results: list[ActionResult], *, ttft_ms: float | None = None) -> None:
        ttft = f" ttft={ttft_ms:.1f}ms" if ttft_ms is not None else ""
        self._append_line(f"[{format_ts()}] [FAST_ACTION step={step}{ttft}]")
        for r in results:
            status = "OK" if r.ok else f"ERR({r.error})"
            sim = " [dry-run]" if r.simulated else ""
            self._append_line(f"  - [{format_ts(r.finished_at)}] {r.command.raw} -> {status} ({r.elapsed_ms:.1f}ms){sim}")
        if not results and raw_lines.strip():
            self._append_line(f"  - raw: {raw_lines.strip()}")
        self._append_event(
            "fast_action",
            step=step,
            ttft_ms=round(ttft_ms, 1) if ttft_ms is not None else None,
            raw=raw_lines.strip(),
            results=[r.to_dict() for r in results],
        )

    def log_reflection(
        self,
        step: int,
        decision: ReflectionDecision,
        *,
        elapsed_ms: float,
        reasoning_preview: str = "",
    ) -> None:
        payload = json.dumps(_redact_fields(decision.model_dump()), ensure_ascii=False)
        self._append_line(f"[{format_ts()}] [LOW_THINK_REFLECT step={step} {elapsed_ms:.1f}ms] {payload}")
        if reasoning_preview:
            compact = reasoning_preview.replace("\n", " ").strip()[:240]
            self._append_line(f"  - low_think_summary: {compact}")
        self._append_event(
            "reflection",
            step=step,
            elapsed_ms=round(elapsed_ms, 1),
            decision=decision.model_dump(),
        )

    def log_eviction(self, dropped: int, kept: int, est_tokens: int) -> None:
        self._append_line(
            f"[{format_ts()}] [CONTEXT_32K_SLIDE] evicted={dropped} kept={kept} est_tokens={est_tokens}"
        )
        self._append_event("eviction", evicted=dropped, kept=kept, est_tokens=est_tokens)

    def log_recall(self, res: HistoryRecallResult) -> None:
        scope = res.range_desc or f"{res.start_ts_str}..{res.end_ts_str}"
        self._append_line(
            f"[{format_ts()}] [HISTORY_RECALL] range={scope} "
            f"lines={res.total_matched_lines} frames={len(res.frames)}/{res.total_matched_frames}"
        )
        self._append_event(
            "recall",
            range=scope,
            keyword=res.keyword,
            matched_lines=res.total_matched_lines,
            attached_frames=len(res.frames),
        )

    def log_bash(
        self,
        command: str,
        *,
        exit_code: int,
        elapsed_ms: float,
        stdout: str,
        stderr: str,
        blocked: bool = False,
    ) -> None:
        status = "BLOCKED" if blocked else f"exit={exit_code}"
        self._append_line(f"[{format_ts()}] [SLOW_BASH {status} {elapsed_ms:.1f}ms] $ {command}")
        # Mask before truncation can cut a credential or its delimiters in half.
        stdout, stderr = _redact_text(stdout or ""), _redact_text(stderr or "")
        out_preview = stdout.strip().replace("\n", " | ")[:240]
        err_preview = stderr.strip().replace("\n", " | ")[:240]
        if out_preview:
            self._append_line(f"  - stdout: {out_preview}")
        if err_preview:
            self._append_line(f"  - stderr: {err_preview}")
        self._append_event(
            "bash",
            command=command,
            exit_code=exit_code,
            blocked=blocked,
            elapsed_ms=round(elapsed_ms, 1),
            stdout=stdout[:1200],
            stderr=stderr[:1200],
        )

    def read_tail(self, max_lines: int = 40) -> str:
        if not self.history_path.exists():
            return ""
        lines = self.history_path.read_text(encoding="utf-8", errors="replace").splitlines()
        return "\n".join(_redact_text(line) for line in lines[-max_lines:])

    def _parse_entries_from_file(self, path: Path, owner_dir: Path) -> list[tuple[datetime, list[str], Path]]:
        """Group `history.txt` lines into timestamped blocks with mtime+size caching."""
        if not path.is_file():
            return []
        try:
            st = path.stat()
        except OSError:
            return []
        key = str(path)
        cached = self._entry_cache.get(key)
        if cached is not None and cached[0] == st.st_mtime_ns and cached[1] == st.st_size:
            return cached[2]

        entries: list[tuple[datetime, list[str], Path]] = []
        current_dt: datetime | None = None
        current_lines: list[str] = []
        try:
            raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            return []
        for ln in raw_lines:
            ln = _redact_text(ln)
            m = _LINE_TS_RE.match(ln)
            if m:
                dt = _parse_ts_str(m.group(1))
                if dt is not None:
                    if current_dt is not None and current_lines:
                        entries.append((current_dt, current_lines, owner_dir))
                    current_dt = dt
                    current_lines = [ln]
                    continue
            if ln.startswith("  ") and current_dt is not None:
                current_lines.append(ln)
        if current_dt is not None and current_lines:
            entries.append((current_dt, current_lines, owner_dir))
        self._entry_cache[key] = (st.st_mtime_ns, st.st_size, entries)
        return entries

    def _all_entries(self, *, max_legacy_sessions: int = 30) -> list[tuple[datetime, list[str], Path]]:
        """Return chronological entries from this timeline (and recent sibling sessions when unified)."""
        if not self.include_legacy_sessions or not self.runs_root.is_dir():
            return self._parse_entries_from_file(self.history_path, self.session_dir)

        candidates: list[tuple[int, Path, Path]] = []
        self_resolved = self.history_path.resolve()
        try:
            for child in self.runs_root.iterdir():
                if not child.is_dir():
                    continue
                hp = child / "history.txt"
                if not hp.is_file():
                    continue
                try:
                    st = hp.stat()
                except OSError:
                    continue
                if hp.resolve() == self_resolved:
                    continue
                if st.st_size <= 96:
                    continue
                candidates.append((st.st_mtime_ns, hp, child))
        except OSError:
            pass

        candidates.sort(key=lambda item: item[0], reverse=True)
        merged: list[tuple[datetime, list[str], Path]] = []
        for _mtime, hp, owner_dir in candidates[:max_legacy_sessions]:
            merged.extend(self._parse_entries_from_file(hp, owner_dir))
        merged.extend(self._parse_entries_from_file(self.history_path, self.session_dir))
        merged.sort(key=lambda item: item[0])
        return merged

    def _parse_entries(self) -> list[tuple[datetime, list[str]]]:
        """Backward-compatible `(dt, lines)` view of entries."""
        return [(dt, blk) for dt, blk, _owner in self._all_entries()]

    def build_startup_digest(self, *, max_turns: int = 12, max_chars: int = 2400) -> str:
        """Build a compact text-only summary of recent cross-restart user interactions & replies."""
        entries = self._all_entries()
        if not entries:
            return ""
        start_s = entries[0][0].strftime("%Y-%m-%d %H:%M:%S")
        end_s = entries[-1][0].strftime("%Y-%m-%d %H:%M:%S")
        n_frames = sum(1 for _dt, blk, _o in entries if "[SCREENSHOT:" in blk[0])

        snippets: list[str] = []
        last_user_idx = -1
        for dt, blk, _owner in entries:
            head = blk[0]
            ts_short = dt.strftime("%Y-%m-%d %H:%M:%S")
            if "[USER:voice_partial]" in head:
                continue
            if "[USER:" in head:
                goal_txt = head.split("]", 2)[-1].strip()[:110]
                if goal_txt:
                    snippets.append(f"- [{ts_short}] User: {goal_txt}")
                    last_user_idx = len(snippets) - 1
            elif "[FAST_ACTION" in head and last_user_idx >= 0:
                says: list[str] = []
                acts: list[str] = []
                for sub in blk[1:]:
                    m_say = re.search(r'say\s+"([^"]+)"', sub)
                    if m_say:
                        says.append(m_say.group(1).strip()[:100])
                    elif "-> OK" in sub and "noop ->" not in sub and "done " not in sub:
                        raw_act = sub.split("]", 1)[-1].split("->")[0].strip()
                        if raw_act and not raw_act.startswith(("clear", "circle ", "ellipse ", "pen ", "marker ")):
                            acts.append(raw_act[:60])
                note = ""
                if says:
                    note = f"Assistant: {says[-1]}"
                elif acts:
                    note = f"Actions: {', '.join(acts[:3])}"
                if note and " -> " not in snippets[last_user_idx]:
                    snippets[last_user_idx] += f" -> {note}"

        if not snippets:
            return ""
        tail = snippets[-max_turns:]
        header = (
            f"[PERSISTENT COMPUTER MEMORY — PRIOR SESSIONS]\n"
            f"Archived timeline: {start_s} .. {end_s} (entries={len(entries)}, screenshots={n_frames}, root={self.runs_root})\n"
            f"Recent interactions before this launch:"
        )
        footer = "(Use `recall_history` with dates, time ranges, or keywords—or `run_bash`—to inspect full archived details and screenshots.)"
        out = [header]
        used = len(header) + len(footer) + 2
        kept_tail: list[str] = []
        for item in reversed(tail):
            if used + len(item) + 1 > max_chars:
                break
            kept_tail.append(item)
            used += len(item) + 1
        out.extend(reversed(kept_tail))
        out.append(footer)
        return "\n".join(out)

    def time_bounds(self) -> tuple[str, str] | None:
        """Return `(earliest_ts_str, latest_ts_str)` recorded across archived history, or None if empty."""
        entries = self._all_entries()
        if not entries:
            return None
        return (
            entries[0][0].strftime("%Y-%m-%d %H:%M:%S"),
            entries[-1][0].strftime("%Y-%m-%d %H:%M:%S"),
        )

    def session_index(self, max_user_items: int = 6) -> str:
        """Compact index of archived time range, entry count, frame count, and recent user requests."""
        entries = self._all_entries()
        if not entries:
            return ""
        start_s = entries[0][0].strftime("%Y-%m-%d %H:%M:%S")
        end_s = entries[-1][0].strftime("%Y-%m-%d %H:%M:%S")
        n_frames = sum(1 for _dt, blk, _o in entries if "[SCREENSHOT:" in blk[0])
        user_items: list[str] = []
        for idx, (dt, blk, _o) in enumerate(entries, start=1):
            if "[USER:" in blk[0] and "[USER:voice_partial]" not in blk[0]:
                # Keep concise timestamp + entry index + user text
                snippet = blk[0].split("]", 2)[-1].strip()[:60]
                user_items.append(f"#{idx}@{dt.strftime('%m-%d %H:%M:%S')}:{snippet}")
        tail_users = " ; ".join(user_items[-max_user_items:])
        summary = (
            f"Archived memory (`{self.session_dir}`: `history.txt`, `events.jsonl`, `frames/`): "
            f"time={start_s}..{end_s}, entries=1..{len(entries)}, screenshots={n_frames}."
        )
        if tail_users:
            summary += f" Recent goals: {tail_users}"
        return summary

    def _load_frame_from_line(
        self,
        dt: datetime,
        line: str,
        *,
        owner_dir: Path | None = None,
    ) -> ScreenFrame | None:
        m = _SCREENSHOT_RE.search(line)
        if not m:
            return None
        seq = int(m.group(2))
        w = int(m.group(3))
        h = int(m.group(4))
        rel = m.group(5)
        base_dir = owner_dir or self.session_dir
        fpath = (base_dir / rel).resolve()
        try:
            fpath.relative_to(base_dir.resolve())
        except ValueError:
            return None
        if not fpath.is_file():
            return None
        raw = fpath.read_bytes()
        mime = "image/png" if fpath.suffix.lower() == ".png" else "image/jpeg"
        try:
            ts_val = dt.timestamp()
        except (OSError, OverflowError, ValueError):
            ts_val = 0.0
        return ScreenFrame(
            jpeg_bytes=raw,
            width=w,
            height=h,
            seq=seq,
            ts=ts_val,
            mime_type=mime,
            saved_path=str(fpath),
        )

    def recall_window(
        self,
        start: str | None = None,
        end: str | None = None,
        *,
        last_seconds: float | None = None,
        keyword: str = "",
        range_kind: str | None = None,
        range_start: int | None = None,
        range_end: int | None = None,
        max_lines: int = 80,
        max_images: int = 4,
    ) -> HistoryRecallResult:
        """Retrieve BOTH operations/events AND screenshots from archived history within a time or index range."""
        entries = self._all_entries()
        if not entries:
            now_s = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            return HistoryRecallResult(start_ts_str=start or now_s, end_ts_str=end or now_s, keyword=keyword)

        range_desc = ""
        if range_kind == "entries" and range_start is not None and range_end is not None:
            lo = max(1, range_start)
            hi = min(len(entries), range_end)
            in_window = entries[lo - 1 : hi]
            start_dt = in_window[0][0] if in_window else entries[0][0]
            end_dt = in_window[-1][0] if in_window else entries[-1][0]
            range_desc = f"entries #{lo}..#{hi} ({start_dt.strftime('%H:%M:%S')}..{end_dt.strftime('%H:%M:%S')})"
        elif range_kind == "seq" and range_start is not None and range_end is not None:
            # Keep nearby actions, but sample images only from the requested sequence range.
            seq_dts: list[datetime] = []
            candidates = []
            for entry in entries:
                dt, block, _ = entry
                m = _SCREENSHOT_RE.search(block[0])
                if m:
                    if not range_start <= int(m.group(2)) <= range_end:
                        continue
                    seq_dts.append(dt)
                candidates.append(entry)
            if seq_dts:
                start_dt = seq_dts[0] - timedelta(seconds=1)
                end_dt = seq_dts[-1] + timedelta(seconds=1)
                in_window = [entry for entry in candidates if start_dt <= entry[0] <= end_dt]
            else:
                start_dt, end_dt = entries[0][0], entries[-1][0]
                in_window = []
            range_desc = f"frame seq {range_start}..{range_end}"
        else:
            start_dt, end_dt = _resolve_time_window(entries, start, end, last_seconds)
            in_window = [(dt, block, o) for dt, block, o in entries if start_dt <= dt <= end_dt]

        kw = keyword.strip().lower()
        kw_tokens = [tok for tok in kw.split() if tok] if kw else []
        if kw_tokens:
            matched_idx: set[int] = set()
            for idx, (_dt, block, _o) in enumerate(in_window):
                joined = "\n".join(block).lower()
                if all(tok in joined for tok in kw_tokens):
                    matched_idx.add(idx)
            if not matched_idx and len(kw_tokens) > 1:
                for idx, (_dt, block, _o) in enumerate(in_window):
                    joined = "\n".join(block).lower()
                    if any(tok in joined for tok in kw_tokens):
                        matched_idx.add(idx)
            expanded_idx = set(matched_idx)
            for idx in matched_idx:
                for neighbor in (idx - 1, idx + 1):
                    if 0 <= neighbor < len(in_window) and "[SCREENSHOT:" in in_window[neighbor][1][0]:
                        expanded_idx.add(neighbor)
            selected = [in_window[i] for i in sorted(expanded_idx)]
        else:
            selected = in_window

        all_lines: list[str] = []
        all_frames: list[ScreenFrame] = []
        for dt, block, owner_dir in selected:
            if "[HISTORY_RECALL]" in block[0]:
                continue
            all_lines.extend(block)
            if "[SCREENSHOT:" in block[0]:
                fr = self._load_frame_from_line(dt, block[0], owner_dir=owner_dir)
                if fr is not None:
                    all_frames.append(fr)

        sampled_frames = _sample_evenly(all_frames, max_images)
        kept_lines = all_lines[-max_lines:] if len(all_lines) > max_lines else all_lines
        return HistoryRecallResult(
            start_ts_str=start_dt.strftime("%Y-%m-%d %H:%M:%S"),
            end_ts_str=end_dt.strftime("%Y-%m-%d %H:%M:%S"),
            keyword=keyword.strip(),
            lines=kept_lines,
            frames=sampled_frames,
            total_matched_lines=len(all_lines),
            total_matched_frames=len(all_frames),
            range_desc=range_desc,
        )

    def search(self, query: str, *, max_hits: int = 10) -> str:
        """Case-insensitive keyword search over persisted history lines."""
        q = query.strip().lower()
        tokens = [tok for tok in q.split() if tok]
        if not tokens:
            return ""
        hits: list[str] = []
        for _dt, blk, _o in self._all_entries():
            for ln in blk:
                low = ln.lower()
                if all(tok in low for tok in tokens):
                    hits.append(ln)
        if not hits and len(tokens) > 1:
            for _dt, blk, _o in self._all_entries():
                for ln in blk:
                    low = ln.lower()
                    if any(tok in low for tok in tokens):
                        hits.append(ln)
        return "\n".join(hits[-max_hits:])
