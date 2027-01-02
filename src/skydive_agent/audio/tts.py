"""Zero-size native OS Text-to-Speech (TTS) + OpenAI-compatible HTTP `/v1/audio/speech` client with instant Barge-in.

Supports:
  - `mode = "native"`: Zero-MB native OS speech synthesis (`AVSpeechSynthesizer` on macOS App, `say` CLI fallback,
    Windows `System.Speech` SAPI via UTF-16LE encoded PowerShell subprocess, Linux `spd-say` / `espeak-ng`,
    Android `TextToSpeech` on mobile client) — instant barge-in cancellation (<10ms).
  - `mode = "http"`: OpenAI-compatible `POST /v1/audio/speech` (works with self-hosted CosyVoice, Kokoro,
    Fish-Speech, MeloTTS, or cloud TTS endpoints) returning WAV/MP3 audio bytes for client playback.
"""
from __future__ import annotations

import base64
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

import httpx

from ..config import TTSConfig, ensure_loopback_no_proxy

_CODE_FENCE_RE = re.compile(r"```[\s\S]*?```")
_INLINE_CODE_RE = re.compile(r"`([^`]+)`")
_MD_LINK_RE = re.compile(r"\[([^\]]+)\]\([^)]+\)")
# Chinese and Japanese prose often continues immediately after a URL.
_CJK_BREAKS = "，。！？；、：）】》」』〉〕］｝”’—…"
_CJK_CHARS = r"\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af\uf900-\ufaff"
# Dotted labels are either pure ASCII or internationalized (never ASCII TLD glued to CJK prose).
_ASCII_HOST = r"[A-Za-z0-9_~-]+(?:\.[A-Za-z0-9_~-]+)*"
_IDN_LABEL = rf'[^\x00-\x7f\s/?#&=<>"\[\].:{_CJK_BREAKS}][^\s/?#&=<>"\[\].:{_CJK_BREAKS}]*'
_URL_HOST = rf"(?:\[[0-9a-fA-F:.]+\]|{_ASCII_HOST}|{_IDN_LABEL}(?:\.{_IDN_LABEL})+)"
# CJK can start a path component or query value, but following a non-CJK
# component it starts the next instruction. Accented Latin letters stay in URLs.
_URL_DELIMITERS = rf'\s/?#&=<>"`{_CJK_BREAKS}'
_URL_COMPONENT = rf"(?:[{_CJK_CHARS}][^{_URL_DELIMITERS}]*|[^{_URL_DELIMITERS}{_CJK_CHARS}]*)"
_URL_RE = re.compile(
    rf"(?i:https?)://{_URL_HOST}(?::[0-9]+)?"
    rf"(?:[/?#&=]{_URL_COMPONENT})*"
)
_EMPTY_WRAPPERS_RE = re.compile("|".join(
    re.escape(left) + r"\s*" + re.escape(right)
    for left, right in ("()", "[]", "<>", "（）", "【】", "《》", "「」", "『』", "“”", "‘’")
))


def _url_punctuation(match: re.Match[str]) -> str:
    url = match.group()
    end = len(url)
    while end > 0:
        ch = url[end - 1]
        if ch in ".,;:!?>":
            end -= 1
        elif ch == ")" and url[:end].count(")") > url[:end].count("("):
            end -= 1
        elif ch == "]" and url[:end].count("]") > url[:end].count("["):
            end -= 1
        else:
            break
    return url[end:]


_LLM_SPECIAL_TAG_RE = re.compile(r"</?(?:tool_call|tool_response|think|thought|im_start|im_end|asr_text)>|<\|[^|>]{1,24}\|>", re.IGNORECASE)
_MULTI_SPACE_RE = re.compile(r"\s+")


def clean_spoken_display_text(raw: str) -> str:
    """Strip stray LLM special/control tags (e.g. `<tool_call>`, `<|im_end|>`) and unwrap leftover outer quotes."""
    if not raw:
        return ""
    s = _LLM_SPECIAL_TAG_RE.sub("", raw).strip()
    if len(s) >= 2 and ((s[0] == '"' and s[-1] == '"') or (s[0] == "'" and s[-1] == "'")):
        s = s[1:-1].strip()
    return s


def clean_tts_text(raw: str, *, max_chars: int = 420) -> str:
    """Clean markdown formatting, code fences, stray LLM tags, and raw URLs into natural spoken text."""
    if not raw:
        return ""
    s = clean_spoken_display_text(raw)
    s = _CODE_FENCE_RE.sub(" ", s)
    s = _MD_LINK_RE.sub(r"\1", s)
    s = _INLINE_CODE_RE.sub(r"\1", s)
    s, urls_removed = _URL_RE.subn(_url_punctuation, s)
    if urls_removed:
        s = _EMPTY_WRAPPERS_RE.sub("", s)
        s = re.sub(r"\s+([.,;:!?])", r"\1", s)
    s = s.replace("**", "").replace("__", "").replace("#", " ")
    s = _MULTI_SPACE_RE.sub(" ", s).strip()
    if urls_removed and all(c.isspace() or c in "<>" or unicodedata.category(c).startswith("P") for c in s):
        return ""
    if len(s) > max_chars:
        # Prefer a nearby word boundary without dropping a whole unspaced passage.
        lookback = min(32, max_chars // 2)
        space = s.rfind(" ", max_chars - lookback, max_chars + 1)
        s = s[:space if space >= 0 else max_chars]
    return s


def contains_cjk(text: str) -> bool:
    return any("\u4e00" <= ch <= "\u9fff" for ch in text)


async def synthesize_http_speech(
    text: str,
    cfg: TTSConfig,
    *,
    http_client: httpx.AsyncClient | None = None,
) -> tuple[bytes, str]:
    """Call an OpenAI-compatible `/v1/audio/speech` endpoint and return `(audio_bytes, mime_type)`."""
    cleaned = clean_tts_text(text)
    if not cleaned:
        return (b"", "audio/wav")
    headers: dict[str, str] = {"Content-Type": "application/json"}
    if key := cfg.api_key():
        headers["Authorization"] = f"Bearer {key}"
    rate = max(0.5, min(2.0, float(cfg.rate or 1.0)))
    payload: dict[str, Any] = {
        "model": cfg.model or "tts-1",
        "input": cleaned,
        "voice": cfg.voice or "alloy",
        "speed": rate,
        "response_format": "wav",
    }
    owns = http_client is None
    host = (urlparse(cfg.endpoint).hostname or "").lower()
    is_loopback = host in ("127.0.0.1", "localhost", "::1")
    if owns and not is_loopback:
        ensure_loopback_no_proxy()
    client = http_client or httpx.AsyncClient(
        timeout=httpx.Timeout(cfg.timeout_s, connect=5.0),
        trust_env=not is_loopback,
    )
    try:
        resp = await client.post(cfg.endpoint, headers=headers, json=payload)
        if resp.status_code >= 400:
            raise RuntimeError(f"TTS HTTP {resp.status_code}: {resp.text[:180]}")
        ctype = (resp.headers.get("content-type") or "audio/wav").split(";", 1)[0].strip().lower()
        if not resp.is_success or not resp.content:
            raise RuntimeError(f"TTS HTTP {resp.status_code}: no audio returned")
        if ctype.startswith("text/") or ctype == "application/json" or ctype.endswith("+json"):
            raise RuntimeError(f"TTS returned {ctype} instead of audio")
        if not ctype.startswith("audio/"):
            ctype = "audio/wav"
        return (resp.content, ctype)
    finally:
        if owns:
            await client.aclose()


class LocalDesktopTTSPlayer:
    """Thread-safe, instant-barge-in local speech & WAV player for Windows, Linux, and macOS CLI clients."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[Any] | None = None
        self._temp_file: Path | None = None
        self._speaking = False
        self._generation = 0
        self._used_spd_say = False

    @property
    def is_speaking(self) -> bool:
        with self._lock:
            if self._proc is not None and self._proc.poll() is not None:
                self._proc = None
                self._speaking = False
            return self._speaking

    def stop(self) -> None:
        """Immediately interrupt any in-flight native TTS or audio playback (<10ms barge-in)."""
        with self._lock:
            self._generation += 1
            proc = self._proc
            self._proc = None
            self._speaking = False
            tmp = self._temp_file
            self._temp_file = None
            cancel_spd = self._used_spd_say
            self._used_spd_say = False

        if sys.platform == "win32":
            try:
                import winsound  # type: ignore[import-not-found]

                winsound.PlaySound(None, 0)
            except Exception:
                pass

        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=0.15)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

        if cancel_spd and shutil.which("spd-say"):
            try:
                subprocess.run(
                    ["spd-say", "--cancel"],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=0.3,
                    check=False,
                )
            except Exception:
                pass

        if tmp is not None:
            tmp.unlink(missing_ok=True)

    def speak_native(self, text: str, *, rate: float = 1.0, voice: str = "", on_done: Any = None) -> bool:
        """Launch non-blocking native OS TTS subprocess and invoke `on_done()` when finished or interrupted."""
        cleaned = clean_tts_text(text)
        if not cleaned:
            return False
        self.stop()
        clamped_rate = max(0.5, min(2.0, float(rate or 1.0)))

        cmd = self._build_native_command(cleaned, rate=clamped_rate, voice=voice)
        if not cmd:
            return False

        try:
            creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if sys.platform == "win32" else 0
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=creationflags,
            )
        except Exception:
            return False

        with self._lock:
            self._generation += 1
            gen = self._generation
            self._proc = proc
            self._speaking = True
            self._used_spd_say = bool(cmd and os.path.basename(cmd[0]) == "spd-say")

        def _watch() -> None:
            try:
                proc.wait()
            except Exception:
                pass
            notify = False
            with self._lock:
                if self._generation == gen:
                    self._proc = None
                    self._speaking = False
                    notify = True
            if notify and callable(on_done):
                try:
                    on_done()
                except Exception:
                    pass

        threading.Thread(target=_watch, daemon=True).start()
        return True

    def play_audio_bytes(self, audio_bytes: bytes, *, mime_type: str = "audio/wav", on_done: Any = None) -> bool:
        """Play synthesized HTTP `/v1/audio/speech` WAV/MP3 bytes asynchronously with instant stop."""
        if not audio_bytes:
            return False
        self.stop()
        suffix = ".mp3" if "mpeg" in mime_type or "mp3" in mime_type else ".wav"
        try:
            fd, raw_path = tempfile.mkstemp(prefix="miniskydive_tts_", suffix=suffix)
            os.close(fd)
            tmp_path = Path(raw_path)
            tmp_path.write_bytes(audio_bytes)
        except Exception:
            return False

        if sys.platform == "win32" and suffix == ".wav":
            try:
                import wave as _wave
                import winsound  # type: ignore[import-not-found]

                dur_s = 2.0
                try:
                    with _wave.open(io.BytesIO(audio_bytes), "rb") as wf:
                        fr = max(1, wf.getframerate())
                        dur_s = max(0.15, min(30.0, wf.getnframes() / float(fr)))
                except Exception:
                    pass

                with self._lock:
                    self._generation += 1
                    gen = self._generation
                    self._temp_file = tmp_path
                    self._speaking = True
                winsound.PlaySound(str(tmp_path), winsound.SND_FILENAME | winsound.SND_ASYNC)

                def _watch_win_wav() -> None:
                    deadline = time.monotonic() + dur_s + 0.08
                    while time.monotonic() < deadline:
                        with self._lock:
                            if self._generation != gen:
                                return
                        time.sleep(0.05)
                    tmp_path.unlink(missing_ok=True)
                    notify = False
                    with self._lock:
                        if self._generation == gen:
                            self._temp_file = None
                            self._speaking = False
                            notify = True
                    if notify and callable(on_done):
                        try:
                            on_done()
                        except Exception:
                            pass

                threading.Thread(target=_watch_win_wav, daemon=True).start()
                return True
            except Exception:
                pass

        cmd = self._build_audio_file_command(tmp_path)
        if not cmd:
            tmp_path.unlink(missing_ok=True)
            return False

        try:
            creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if sys.platform == "win32" else 0
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=creationflags,
            )
        except Exception:
            tmp_path.unlink(missing_ok=True)
            return False

        with self._lock:
            self._generation += 1
            gen = self._generation
            self._proc = proc
            self._temp_file = tmp_path
            self._speaking = True

        def _watch() -> None:
            try:
                proc.wait()
            except Exception:
                pass
            tmp_path.unlink(missing_ok=True)
            notify = False
            with self._lock:
                if self._generation == gen:
                    self._proc = None
                    self._temp_file = None
                    self._speaking = False
                    notify = True
            if notify and callable(on_done):
                try:
                    on_done()
                except Exception:
                    pass

        threading.Thread(target=_watch, daemon=True).start()
        return True

    @staticmethod
    def _build_native_command(text: str, *, rate: float, voice: str) -> list[str] | None:
        if sys.platform == "darwin":
            if not shutil.which("say"):
                return None
            wpm = max(110, min(340, int(round(185 * rate))))
            cmd = ["say", "-r", str(wpm)]
            if voice and voice not in ("alloy", "default", "auto"):
                cmd += ["-v", voice]
            cmd.append(text)
            return cmd

        if sys.platform == "win32":
            ps = shutil.which("powershell.exe") or shutil.which("powershell")
            if not ps:
                return None
            # SAPI rate is -10..10 (0 = 1.0x)
            sapi_rate = max(-6, min(8, int(round((rate - 1.0) * 6.0))))
            b64_text = base64.b64encode(text.encode("utf-16le")).decode("ascii")
            script = (
                "Add-Type -AssemblyName System.Speech; "
                "$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
                f"$s.Rate = {sapi_rate}; "
                f"$t = [System.Text.Encoding]::Unicode.GetString([System.Convert]::FromBase64String('{b64_text}')); "
                "$s.Speak($t)"
            )
            enc_cmd = base64.b64encode(script.encode("utf-16le")).decode("ascii")
            return [ps, "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-EncodedCommand", enc_cmd]

        # Linux: prefer speech-dispatcher (`spd-say -w`) or `espeak-ng` / `espeak`
        if shutil.which("spd-say"):
            spd_rate = max(-80, min(100, int(round((rate - 1.0) * 75.0))))
            lang = "zh" if contains_cjk(text) else "en"
            return ["spd-say", "--wait", "-r", str(spd_rate), "-l", lang, text]
        for bin_name in ("espeak-ng", "espeak"):
            if shutil.which(bin_name):
                wpm = max(100, min(320, int(round(175 * rate))))
                lang = "cmn" if contains_cjk(text) else "en"
                return [bin_name, "-s", str(wpm), "-v", lang, text]
        return None

    @staticmethod
    def _build_audio_file_command(path: Path) -> list[str] | None:
        if sys.platform == "darwin" and shutil.which("afplay"):
            return ["afplay", str(path)]
        for player in ("paplay", "aplay", "ffplay"):
            if shutil.which(player):
                if player == "ffplay":
                    return ["ffplay", "-nodisp", "-autoexit", "-loglevel", "quiet", str(path)]
                return [player, str(path)]
        return None
