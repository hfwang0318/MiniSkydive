"""Fast ASR clients: Built-in local SenseVoice-Small int8 (sherpa-onnx), remote OpenAI-compatible HTTP/WS, and Mock."""
from __future__ import annotations

import asyncio
import io
import json
import os
import re
import sys
import threading
import time
import urllib.request
import wave
from dataclasses import dataclass
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Protocol, runtime_checkable
from urllib.parse import urlencode, urlparse

import httpx
import numpy as np

from ..config import ASRConfig, ensure_loopback_no_proxy

_SENSEVOICE_FILES = ("tokens.txt", "model.int8.onnx")
_SENSEVOICE_MIRRORS = (
    "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main",
    "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main",
)

LOCAL_ASR_PROFILES: dict[str, dict[str, Any]] = {
    "sensevoice-small": {
        "id": "sensevoice-small",
        "title": "SenseVoice-Small int8 (Bundled Default · Fast Multilingual)",
        "kind": "sense_voice",
        "subdir": "sensevoice",
        "bundled": True,
        "approx_mb": 228,
        "files": ("tokens.txt", "model.int8.onnx"),
        "mirrors": _SENSEVOICE_MIRRORS,
        "description": "Fast ~20ms partial streaming across Chinese, English, Japanese, Korean & Cantonese.",
    },
    "paraformer-zh": {
        "id": "paraformer-zh",
        "title": "Paraformer-zh-en int8 (High-Accuracy Chinese & Bilingual)",
        "kind": "paraformer",
        "subdir": "paraformer-zh",
        "bundled": False,
        "approx_mb": 217,
        "files": ("tokens.txt", "model.int8.onnx"),
        "mirrors": (
            "https://hf-mirror.com/csukuangfj/sherpa-onnx-paraformer-zh-2024-03-09/resolve/main",
            "https://huggingface.co/csukuangfj/sherpa-onnx-paraformer-zh-2024-03-09/resolve/main",
        ),
        "description": "Higher Mandarin & Chinese-English mixed speech accuracy with stronger background-noise robustness.",
    },
    "whisper-small": {
        "id": "whisper-small",
        "title": "Whisper-Small int8 (High-Accuracy English & 99 Languages)",
        "kind": "whisper",
        "subdir": "whisper-small",
        "bundled": False,
        "approx_mb": 357,
        "files": ("small-tokens.txt", "small-encoder.int8.onnx", "small-decoder.int8.onnx"),
        "mirrors": (
            "https://hf-mirror.com/csukuangfj/sherpa-onnx-whisper-small/resolve/main",
            "https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small/resolve/main",
        ),
        "description": "Stronger English technical terminology & 99-language recognition on local CPU ONNX.",
    },
}

REMOTE_ASR_PRESETS: list[dict[str, str]] = [
    {
        "id": "qwen3-asr-local",
        "title": "Self-Hosted Qwen3-ASR-1.7B (vLLM / Local GPU)",
        "endpoint": "http://127.0.0.1:8001/v1/audio/transcriptions",
        "model": "Qwen/Qwen3-ASR-1.7B",
    },
    {
        "id": "siliconflow-sensevoice",
        "title": "SiliconFlow Cloud ASR (OpenAI-Compatible)",
        "endpoint": "https://api.siliconflow.cn/v1/audio/transcriptions",
        "model": "FunAudioLLM/SenseVoiceSmall",
    },
]

_DOWNLOAD_STATUS_LOCK = threading.Lock()
_DOWNLOAD_STATUS: dict[str, dict[str, Any]] = {}
_PROFILE_DOWNLOAD_LOCKS: dict[str, threading.Lock] = {}
_QWEN_ASR_PREFIX_RE = re.compile(r"^(?:language\s+[^<\r\n]{1,32})?<asr_text>", re.IGNORECASE)
_ASR_SPECIAL_TAG_RE = re.compile(r"<\|[^|>]{1,24}\|>")


def clean_asr_transcript(raw: str) -> str:
    """Strip Qwen3-ASR (`language Chinese<asr_text>...`) and SenseVoice (`<|zh|><|NEUTRAL|>...`) metadata tags."""
    if not raw:
        return ""
    s = _QWEN_ASR_PREFIX_RE.sub("", raw.strip())
    if s.lower().endswith("</asr_text>"):
        s = s[: -len("</asr_text>")]
    s = _ASR_SPECIAL_TAG_RE.sub("", s)
    return s.strip()


def normalize_local_asr_profile(profile: str | None) -> str:
    p = (profile or "sensevoice-small").strip().lower()
    aliases = {
        "sensevoice": "sensevoice-small",
        "sensevoice-int8": "sensevoice-small",
        "default": "sensevoice-small",
        "paraformer": "paraformer-zh",
        "paraformer-bilingual": "paraformer-zh",
        "whisper": "whisper-small",
    }
    p = aliases.get(p, p)
    return p if p in LOCAL_ASR_PROFILES else "sensevoice-small"


def default_local_asr_models_root() -> Path:
    return default_local_asr_dir().parent


def resolve_local_asr_profile_dir(profile: str = "sensevoice-small", configured: str = "") -> Path:
    """Locate cached or bundled model directory for any local `sherpa-onnx` ASR profile."""
    prof_id = normalize_local_asr_profile(profile)
    if prof_id == "sensevoice-small":
        return resolve_sensevoice_dir(configured)
    spec = LOCAL_ASR_PROFILES[prof_id]
    subdir = str(spec["subdir"])
    req_files: tuple[str, ...] = tuple(spec["files"])
    candidates: list[Path] = []
    if configured:
        cp = Path(configured).expanduser()
        cp_name = cp.name.lower()
        if cp_name == subdir.lower():
            candidates.append(cp)
        elif cp_name in ("sensevoice", "sensevoice-small", "paraformer-zh", "whisper-small"):
            # Legacy `local_model_dir` pointing at `.../models/sensevoice` -> resolve sibling `.../models/<subdir>`
            candidates.append(cp.parent / subdir)
        else:
            candidates.append(cp / subdir)
    if env_dir := os.environ.get("SKYDIVE_LOCAL_ASR_DIR"):
        ep = Path(env_dir).expanduser()
        if ep.name.lower() == subdir.lower():
            candidates.append(ep)
        elif ep.name.lower() in ("sensevoice", "sensevoice-small", "paraformer-zh", "whisper-small"):
            candidates.append(ep.parent / subdir)
        else:
            candidates.append(ep / subdir)
    try:
        cwd = Path.cwd()
        candidates.append(cwd / "models" / subdir)
    except OSError:
        pass
    pkg_dir = Path(__file__).resolve()
    for parent in pkg_dir.parents:
        res_models = parent / "models" / subdir
        if res_models.is_dir():
            candidates.append(res_models)
            break
    default_dir = default_local_asr_models_root() / subdir
    candidates.append(default_dir)
    for cand in candidates:
        if all((cand / f).is_file() and (cand / f).stat().st_size > 0 for f in req_files):
            return cand
    return candidates[0] if candidates else default_dir


def is_local_asr_profile_installed(profile: str, configured: str = "") -> bool:
    prof_id = normalize_local_asr_profile(profile)
    spec = LOCAL_ASR_PROFILES[prof_id]
    d = resolve_local_asr_profile_dir(prof_id, configured)
    return all((d / f).is_file() and (d / f).stat().st_size > 0 for f in spec["files"])


def ensure_local_asr_profile_model(profile: str, model_dir: Path | None = None, configured: str = "") -> Path:
    """Ensure all ONNX & token files for `profile` exist locally, downloading atomically with progress tracking."""
    prof_id = normalize_local_asr_profile(profile)
    with _DOWNLOAD_STATUS_LOCK:
        prof_lock = _PROFILE_DOWNLOAD_LOCKS.setdefault(prof_id, threading.Lock())

    with prof_lock:
        spec = LOCAL_ASR_PROFILES[prof_id]
        target_dir = model_dir if model_dir is not None else resolve_local_asr_profile_dir(prof_id, configured)
        target_dir.mkdir(parents=True, exist_ok=True)
        req_files: tuple[str, ...] = tuple(spec["files"])
        missing = [f for f in req_files if not (target_dir / f).is_file() or (target_dir / f).stat().st_size == 0]
        if not missing:
            with _DOWNLOAD_STATUS_LOCK:
                _DOWNLOAD_STATUS[prof_id] = {"downloading": False, "progress": 1.0, "error": ""}
            return target_dir

        with _DOWNLOAD_STATUS_LOCK:
            _DOWNLOAD_STATUS[prof_id] = {"downloading": True, "progress": 0.0, "file": missing[0], "error": ""}

        try:
            for idx, fname in enumerate(missing):
                dst = target_dir / fname
                tmp = target_dir / f".{fname}.part"
                last_err: Exception | None = None
                for base in spec["mirrors"]:
                    url = f"{base}/{fname}"
                    for attempt in range(3):
                        try:
                            print(f"[ASR] Downloading {prof_id} ({fname}, try {attempt + 1}) -> {dst} ...", flush=True)
                            req = urllib.request.Request(url, headers={"User-Agent": "MiniSkydive/0.3"})
                            with urllib.request.urlopen(req, timeout=25) as resp, tmp.open("wb") as out:
                                total = int(resp.headers.get("Content-Length") or 0)
                                done = 0
                                while chunk := resp.read(256 * 1024):
                                    out.write(chunk)
                                    done += len(chunk)
                                    if total > 0:
                                        frac = (idx + min(1.0, done / float(total))) / float(len(missing))
                                        with _DOWNLOAD_STATUS_LOCK:
                                            _DOWNLOAD_STATUS[prof_id] = {
                                                "downloading": True,
                                                "progress": round(frac, 3),
                                                "file": fname,
                                                "error": "",
                                            }
                            tmp.replace(dst)
                            last_err = None
                            break
                        except Exception as exc:
                            last_err = exc
                            tmp.unlink(missing_ok=True)
                            time.sleep(0.5 * (attempt + 1))
                    if last_err is None:
                        break
                if last_err is not None:
                    raise RuntimeError(f"Failed to download ASR profile '{prof_id}' ({fname}): {last_err}") from last_err
            with _DOWNLOAD_STATUS_LOCK:
                _DOWNLOAD_STATUS[prof_id] = {"downloading": False, "progress": 1.0, "error": ""}
            return target_dir
        except Exception as exc:
            with _DOWNLOAD_STATUS_LOCK:
                _DOWNLOAD_STATUS[prof_id] = {"downloading": False, "progress": 0.0, "error": str(exc)[:200]}
            raise


def list_asr_model_profiles(cfg: ASRConfig | None = None) -> dict[str, Any]:
    """Return all local `sherpa-onnx` profiles (with live install/download status) and remote presets."""
    active_mode = (cfg.mode if cfg else "local").strip().lower()
    active_prof = normalize_local_asr_profile(cfg.local_profile if cfg else "sensevoice-small")
    conf_dir = cfg.local_model_dir if cfg else ""
    profiles_out: list[dict[str, Any]] = []
    with _DOWNLOAD_STATUS_LOCK:
        dl_snap = {k: dict(v) for k, v in _DOWNLOAD_STATUS.items()}
    for pid, spec in LOCAL_ASR_PROFILES.items():
        installed = is_local_asr_profile_installed(pid, conf_dir)
        st = dl_snap.get(pid) or {}
        profiles_out.append(
            {
                "id": pid,
                "title": spec["title"],
                "description": spec["description"],
                "bundled": bool(spec["bundled"]),
                "approx_mb": int(spec["approx_mb"]),
                "installed": installed,
                "active": (active_mode == "local" and active_prof == pid),
                "downloading": bool(st.get("downloading", False)),
                "progress": 1.0 if installed else float(st.get("progress", 0.0)),
                "error": str(st.get("error", "")),
                "model_dir": str(resolve_local_asr_profile_dir(pid, conf_dir)),
            }
        )
    return {
        "mode": active_mode,
        "active_local_profile": active_prof,
        "local_profiles": profiles_out,
        "remote_presets": REMOTE_ASR_PRESETS,
    }


def pcm_to_wav(pcm: bytes, rate: int) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm)
    return buf.getvalue()


def default_local_asr_dir() -> Path:
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Skydive-Agent" / "models" / "sensevoice"
    if sys.platform == "win32":
        local_appdata = os.environ.get("LOCALAPPDATA")
        base = Path(local_appdata) if local_appdata else (Path.home() / "AppData" / "Local")
        return base / "MiniSkydive" / "models" / "sensevoice"
    return Path.home() / ".cache" / "skydive-agent" / "models" / "sensevoice"


def resolve_sensevoice_dir(configured: str = "") -> Path:
    """Locate cached or bundled SenseVoice-Small int8 model directory."""
    candidates: list[Path] = []
    for raw in (configured, os.environ.get("SKYDIVE_LOCAL_ASR_DIR", "")):
        if raw:
            p = Path(raw).expanduser()
            if (p / "sensevoice" / "model.int8.onnx").is_file() or (
                p.name.lower() not in ("sensevoice", "sensevoice-small") and not (p / "model.int8.onnx").is_file()
            ):
                candidates.append(p / "sensevoice")
            candidates.append(p)
    # Bundled inside standalone macOS .app / Windows dir (`models/sensevoice`)
    try:
        cwd_models = Path.cwd() / "models" / "sensevoice"
        if cwd_models.is_dir():
            candidates.append(cwd_models)
    except OSError:
        pass
    pkg_dir = Path(__file__).resolve()
    for parent in pkg_dir.parents:
        res_models = parent / "models" / "sensevoice"
        if res_models.is_dir():
            candidates.append(res_models)
            break
    candidates.append(default_local_asr_dir())
    for cand in candidates:
        if (cand / "model.int8.onnx").is_file() and (cand / "tokens.txt").is_file():
            return cand
    return candidates[0] if configured else default_local_asr_dir()


def ensure_sensevoice_model(model_dir: Path) -> Path:
    """Ensure `model.int8.onnx` and `tokens.txt` exist locally, downloading on first run if needed."""
    model_dir.mkdir(parents=True, exist_ok=True)
    missing = [f for f in _SENSEVOICE_FILES if not (model_dir / f).is_file() or (model_dir / f).stat().st_size == 0]
    if not missing:
        return model_dir
    for fname in missing:
        dst = model_dir / fname
        tmp = model_dir / f".{fname}.part"
        last_err: Exception | None = None
        for base in _SENSEVOICE_MIRRORS:
            url = f"{base}/{fname}"
            try:
                print(f"[ASR] Downloading built-in SenseVoice-Small ({fname}) -> {dst} ...", flush=True)
                req = urllib.request.Request(url, headers={"User-Agent": "MiniSkydive/0.2"})
                with urllib.request.urlopen(req, timeout=15) as resp, tmp.open("wb") as out:
                    while chunk := resp.read(256 * 1024):
                        out.write(chunk)
                tmp.replace(dst)
                last_err = None
                break
            except Exception as exc:
                last_err = exc
                tmp.unlink(missing_ok=True)
        if last_err is not None:
            raise RuntimeError(f"Failed to download built-in SenseVoice model ({fname}): {last_err}") from last_err
    return model_dir


@dataclass(frozen=True)
class ASREvent:
    text: str
    is_final: bool = True
    elapsed_ms: float = 0.0


@runtime_checkable
class FastASR(Protocol):
    name: str

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent: ...


class LocalSenseVoiceASR:
    """On-device multi-profile ASR powered by sherpa-onnx (SenseVoice-Small, Paraformer-zh-en, Whisper-Small)."""

    def __init__(self, cfg: ASRConfig, *, auto_download: bool = True):
        self.cfg = cfg
        self.auto_download = auto_download
        self._recognizer: Any = None
        self._loaded_key: tuple[str, str, str] | None = None
        self._lock = threading.Lock()
        self._model_dir: Path | None = None

    @property
    def name(self) -> str:
        prof = normalize_local_asr_profile(getattr(self.cfg, "local_profile", "sensevoice-small"))
        if prof == "sensevoice-small":
            return "local:sensevoice-int8"
        return f"local:{prof}"

    def _desired_key(self) -> tuple[str, str, str]:
        return (
            normalize_local_asr_profile(getattr(self.cfg, "local_profile", "sensevoice-small")),
            str(self.cfg.local_model_dir or ""),
            str(self.cfg.language or ""),
        )

    def _ensure_loaded_sync(self) -> Any:
        key = self._desired_key()
        if self._recognizer is not None and self._loaded_key == key:
            return self._recognizer
        with self._lock:
            key = self._desired_key()
            if self._recognizer is not None and self._loaded_key == key:
                return self._recognizer
            try:
                import sherpa_onnx
            except ImportError as exc:
                raise RuntimeError(
                    "Built-in local ASR requires `sherpa-onnx` (install with `pip install sherpa-onnx`)."
                ) from exc
            prof_id, conf_dir, lang = key
            spec = LOCAL_ASR_PROFILES[prof_id]
            model_dir = resolve_local_asr_profile_dir(prof_id, conf_dir)
            if self.auto_download:
                if prof_id == "sensevoice-small":
                    ensure_sensevoice_model(model_dir)
                else:
                    ensure_local_asr_profile_model(prof_id, model_dir=model_dir, configured=conf_dir)
            for req_f in spec["files"]:
                if not (model_dir / req_f).is_file():
                    raise FileNotFoundError(f"ASR profile '{prof_id}' file '{req_f}' not found in {model_dir}")

            t0 = time.perf_counter()
            threads = max(2, min(4, os.cpu_count() or 4))
            kind = spec["kind"]
            if kind == "paraformer":
                rec = sherpa_onnx.OfflineRecognizer.from_paraformer(
                    paraformer=str(model_dir / "model.int8.onnx"),
                    tokens=str(model_dir / "tokens.txt"),
                    num_threads=threads,
                    debug=False,
                )
            elif kind == "whisper":
                rec = sherpa_onnx.OfflineRecognizer.from_whisper(
                    encoder=str(model_dir / "small-encoder.int8.onnx"),
                    decoder=str(model_dir / "small-decoder.int8.onnx"),
                    tokens=str(model_dir / "small-tokens.txt"),
                    language=lang or "",
                    task="transcribe",
                    num_threads=threads,
                    debug=False,
                )
            else:
                rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
                    model=str(model_dir / "model.int8.onnx"),
                    tokens=str(model_dir / "tokens.txt"),
                    num_threads=threads,
                    language=lang,
                    use_itn=True,
                    debug=False,
                )
            self._recognizer = rec
            self._loaded_key = key
            self._model_dir = model_dir
            print(
                f"[ASR] Loaded local profile '{prof_id}' in {(time.perf_counter() - t0) * 1000:.0f}ms ({model_dir})",
                flush=True,
            )
            return self._recognizer

    def _transcribe_sync(self, pcm: bytes, rate: int) -> str:
        if len(pcm) < 320:
            return ""
        rec = self._ensure_loaded_sync()
        samples = np.frombuffer(pcm, dtype=np.int16).astype(np.float32) / 32768.0
        with self._lock:
            stream = rec.create_stream()
            stream.accept_waveform(rate, samples)
            rec.decode_stream(stream)
            return clean_asr_transcript(str(stream.result.text or ""))

    async def prewarm(self) -> None:
        await asyncio.to_thread(self._ensure_loaded_sync)

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent:
        t0 = time.perf_counter()
        text = await asyncio.to_thread(self._transcribe_sync, pcm, rate)
        return ASREvent(text=text, is_final=True, elapsed_ms=(time.perf_counter() - t0) * 1000.0)

    async def aclose(self) -> None:
        return None


class HttpFastASR:
    def __init__(self, cfg: ASRConfig, *, http_client: httpx.AsyncClient | None = None):
        self.cfg = cfg
        self.name = f"http:{cfg.model}"
        self._owns = http_client is None
        if self._owns:
            ensure_loopback_no_proxy()
        self._client = http_client or httpx.AsyncClient(timeout=httpx.Timeout(cfg.timeout_s, connect=5.0))
        self._loopback_client: httpx.AsyncClient | None = None

    def _client_for_url(self, url: str) -> httpx.AsyncClient:
        if not self._owns:
            return self._client
        host = (urlparse(url).hostname or "").lower()
        if host in ("127.0.0.1", "localhost", "::1"):
            if self._loopback_client is None:
                self._loopback_client = httpx.AsyncClient(
                    timeout=httpx.Timeout(self.cfg.timeout_s, connect=5.0),
                    trust_env=False,
                )
            return self._loopback_client
        return self._client

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent:
        t0 = time.perf_counter()
        headers = {}
        if key := self.cfg.api_key():
            headers["Authorization"] = f"Bearer {key}"
        data: dict[str, str] = {"model": self.cfg.model}
        if self.cfg.language:
            data["language"] = self.cfg.language
        resp = await self._client_for_url(self.cfg.endpoint).post(
            self.cfg.endpoint,
            headers=headers,
            data=data,
            files={"file": ("utterance.wav", pcm_to_wav(pcm, rate), "audio/wav")},
            follow_redirects=False,
        )
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        # A final transcript can start a task. Never fall back to arbitrary gateway text.
        if resp.status_code != 200:
            raise RuntimeError(f"ASR HTTP {resp.status_code}: expected a completed transcription")
        content_type = resp.headers.get("content-type", "").partition(";")[0].strip().lower()
        if content_type == "text/plain":
            text = resp.text
            if re.match(r"[\s\ufeff]*<(?:!doctype\s+html|html)\b", text, re.IGNORECASE):
                raise RuntimeError("ASR returned an HTML page instead of a transcript")
        elif content_type == "application/problem+json":
            raise RuntimeError("ASR returned a problem report instead of a transcript")
        elif content_type == "application/json" or content_type.endswith("+json"):
            try:
                payload = resp.json()
            except ValueError:
                raise RuntimeError("ASR returned invalid JSON") from None
            if not isinstance(payload, dict) or not isinstance(payload.get("text"), str):
                raise RuntimeError("ASR JSON response must contain a string 'text' field")
            text = payload["text"]
        else:
            raise RuntimeError("ASR expected a JSON or text/plain response")
        return ASREvent(text=clean_asr_transcript(text), is_final=True, elapsed_ms=elapsed_ms)

    async def aclose(self) -> None:
        if self._owns:
            await self._client.aclose()
        if self._loopback_client is not None:
            await self._loopback_client.aclose()


async def _ws_connect(url: str, headers: dict[str, str]):
    import websockets

    return await websockets.connect(url, additional_headers=headers or None, open_timeout=10.0)


class WebSocketStreamingASR:
    def __init__(self, cfg: ASRConfig, *, connect: Callable[[str, dict[str, str]], Any] = _ws_connect):
        self.cfg = cfg
        self.name = f"ws:{cfg.model}"
        self._connect = connect

    def _ws_url(self, rate: int) -> str:
        url = self.cfg.endpoint
        if url.startswith("http://"):
            url = "ws://" + url[len("http://") :]
        elif url.startswith("https://"):
            url = "wss://" + url[len("https://") :]
        qs = urlencode({"model": self.cfg.model, "sample_rate": rate, "language": self.cfg.language})
        return f"{url}{'&' if '?' in url else '?'}{qs}"

    async def stream_utterance(self, pcm_chunks: AsyncIterator[bytes], rate: int) -> AsyncIterator[ASREvent]:
        t0 = time.perf_counter()
        headers = {"Authorization": f"Bearer {k}"} if (k := self.cfg.api_key()) else {}
        ws = await self._connect(self._ws_url(rate), headers)

        async def sender() -> None:
            async for chunk in pcm_chunks:
                if chunk:
                    await ws.send(chunk)
            await ws.send(json.dumps({"type": "eof"}))

        send_task = asyncio.create_task(sender())
        try:
            async for raw in ws:
                if isinstance(raw, bytes):
                    continue
                try:
                    msg = json.loads(raw)
                except json.JSONDecodeError:
                    continue
                if not isinstance(msg, dict):
                    continue
                final = msg.get("final")
                is_final = bool(msg.get("is_final") or final is True or msg.get("type") == "final")
                if isinstance(final, str):
                    raw_text, is_final = final, True
                elif is_final:
                    # An explicit empty transcript retracts the partial. A control message has no text.
                    raw_text = msg.get("text", msg.get("transcript", msg.get("partial")))
                else:
                    raw_text = msg.get("text") or msg.get("transcript") or msg.get("partial")
                if not isinstance(raw_text, str):
                    continue
                text = clean_asr_transcript(raw_text)
                if not text and not is_final:
                    continue
                yield ASREvent(text=text, is_final=is_final, elapsed_ms=(time.perf_counter() - t0) * 1000.0)
            await send_task
        finally:
            if not send_task.done():
                send_task.cancel()
                await asyncio.gather(send_task, return_exceptions=True)
            await ws.close()

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent:
        t0 = time.perf_counter()

        async def one_shot() -> AsyncIterator[bytes]:
            step = max(2, int(rate * 0.1) * 2)
            for i in range(0, len(pcm), step):
                yield pcm[i : i + step]

        finals: list[str] = []
        last_partial = ""
        # A final ends one segment, not necessarily the utterance. Bound the
        # entire exchange even if the peer stays open after sending a final.
        async with asyncio.timeout(self.cfg.timeout_s):
            async for ev in self.stream_utterance(one_shot(), rate):
                if ev.is_final:
                    last_partial = ""
                    if ev.text:
                        finals.append(ev.text)
                else:
                    last_partial = ev.text
        text = " ".join([*finals, *([last_partial] if last_partial else [])]).strip()
        return ASREvent(text=text, is_final=True, elapsed_ms=(time.perf_counter() - t0) * 1000.0)


class DynamicASR:
    """Hot-swappable ASR dispatcher that follows live `ASRConfig.mode` updates without restart."""

    def __init__(
        self,
        cfg: ASRConfig,
        *,
        local_asr: LocalSenseVoiceASR | None = None,
        http_asr: HttpFastASR | None = None,
        ws_asr: WebSocketStreamingASR | None = None,
    ):
        self.cfg = cfg
        self._local = local_asr
        self._http = http_asr
        self._ws = ws_asr

    def _effective_mode(self) -> str:
        mode = (self.cfg.mode or "local").strip().lower()
        if mode == "auto":
            return "http" if self.cfg.api_key() else "local"
        return mode

    @property
    def name(self) -> str:
        m = self._effective_mode()
        if m == "local":
            prof = normalize_local_asr_profile(getattr(self.cfg, "local_profile", "sensevoice-small"))
            return "local:sensevoice-int8" if prof == "sensevoice-small" else f"local:{prof}"
        if m == "ws":
            return f"ws:{self.cfg.model}"
        if m == "mock":
            return "mock"
        return f"http:{self.cfg.model}"

    def _active_backend(self) -> FastASR:
        m = self._effective_mode()
        if m == "local":
            if self._local is None:
                self._local = LocalSenseVoiceASR(self.cfg)
            return self._local
        if m == "ws":
            if self._ws is None:
                self._ws = WebSocketStreamingASR(self.cfg)
            return self._ws
        if m == "mock":
            return MockASR()
        if self._http is None:
            self._http = HttpFastASR(self.cfg)
        return self._http

    async def prewarm(self) -> None:
        if self._effective_mode() == "local":
            backend = self._active_backend()
            if hasattr(backend, "prewarm"):
                await backend.prewarm()  # type: ignore[attr-defined]

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent:
        return await self._active_backend().transcribe(pcm, rate)

    async def aclose(self) -> None:
        if self._http is not None:
            await self._http.aclose()
        if self._local is not None:
            await self._local.aclose()


class MockASR:
    def __init__(self, text: str = "Open the browser and search"):
        self.text = text
        self.name = "mock"
        self.calls = 0

    async def transcribe(self, pcm: bytes, rate: int) -> ASREvent:
        self.calls += 1
        return ASREvent(text=self.text, is_final=True, elapsed_ms=1.0)


def make_asr(cfg: ASRConfig) -> FastASR:
    mode = cfg.mode.strip().lower()
    if mode == "mock":
        return MockASR()
    if mode in ("local", "http", "ws", "auto"):
        return DynamicASR(cfg)
    raise ValueError(f"unknown ASR mode: {cfg.mode!r}")
