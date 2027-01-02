"""Typed configuration for skydive-agent (defaults -> TOML -> SKYDIVE_DS_* env overrides)."""
from __future__ import annotations

import os
import re
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

_UNICODE_DASH_RE = re.compile(r"[\u2010-\u2015\u2212\ufe58\ufe63\uff0d]")
_NON_VISIBLE_ASCII_RE = re.compile(r"[^\x21-\x7e]+")


def sanitize_ascii_field(raw: str | None) -> str:
    """Normalize mobile/macOS IME punctuation & strip non-ASCII/control/Option-key chars (e.g. '\\xdf' ß, '\\xa0')."""
    if not raw:
        return ""
    s = _UNICODE_DASH_RE.sub("-", raw).replace("：", ":").replace("／", "/").strip()
    return _NON_VISIBLE_ASCII_RE.sub("", s)


def sanitize_api_token(raw: str | None) -> str:
    """Strip whitespace and any non-ASCII bytes from HTTP Bearer tokens so httpx never fails ASCII header encoding."""
    return sanitize_ascii_field(raw)


def _normalize_no_proxy_entry(host: str) -> str:
    """Rewrite scheme-less bracketed IPv6 literals/host:port entries into httpx-compatible forms."""
    import ipaddress

    if host.startswith("[") and "://" not in host:
        close = host.find("]")
        if close > 1:
            addr_part = host[1:close]
            rest = host[close + 1 :]
            try:
                ipaddress.IPv6Address(addr_part)
            except ValueError:
                return host
            if not rest:
                return addr_part
            if rest.startswith(":") and rest[1:].isdigit():
                return f"all://{host}"
    return host


def ensure_loopback_no_proxy() -> None:
    """Keep local tunnels direct and make bracketed IPv6 NO_PROXY entries parseable by httpx."""
    # Creating a lower-case variable can shadow an existing NO_PROXY on Unix.
    keys = [key for key in ("NO_PROXY", "no_proxy") if key in os.environ]
    for key in keys or ["NO_PROXY"]:
        current = os.environ.get(key, "")
        hosts = [_normalize_no_proxy_entry(host.strip()) for host in current.split(",") if host.strip()]
        value = ",".join(dict.fromkeys([*hosts, "127.0.0.1", "localhost", "::1"]))
        if value != current:
            os.environ[key] = value


def _safe_cwd() -> Path | None:
    """Return `Path.cwd()` or `None` if the process working directory was deleted/unmounted."""
    try:
        return Path.cwd()
    except OSError:
        return None


def _default_user_data_dir() -> Path:
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Skydive-Agent"
    if sys.platform == "win32":
        local_appdata = os.environ.get("LOCALAPPDATA")
        base = Path(local_appdata) if local_appdata else (Path.home() / "AppData" / "Local")
        return base / "MiniSkydive"
    return Path.home() / ".local" / "share" / "skydive-agent"


@dataclass
class ServerConfig:
    host: str = "127.0.0.1"
    port: int = 8790
    # Extra Host names (besides localhost and IP addresses) and extra browser origins that may use
    # the local API. Empty by default: only native clients and the brain's own /console page.
    allowed_hosts: list[str] = field(default_factory=list)
    allowed_origins: list[str] = field(default_factory=list)


@dataclass
class LLMConfig:
    dialect: str = "deepseek"  # OpenAI-compatible wire dialect ("deepseek" | "qwen4" | "kimi")
    base_url: str = "http://127.0.0.1:8000/v1"
    model: str = "your-vision-model"
    api_key_env: str = "SKYDIVE_API_TOKEN"
    api_key_value: str = ""
    api_key_cleared: bool = False
    fallback_base_url: str = ""
    fallback_model: str = ""
    fallback_api_key_value: str = ""
    timeout_s: float = 60.0
    action_max_tokens: int = 768
    reflect_max_tokens: int = 6144
    action_temperature: float | None = 0.1  # None or negative omits `temperature` from fast-action requests
    reflect_temperature: float | None = 0.2  # None or negative omits `temperature` from reflection requests
    fast_reasoning_effort: str = "low"  # Top-level `reasoning_effort` for endpoints that cannot disable thinking (e.g. Kimi K3)
    reflect_reasoning_effort: str = "low"
    reflect_effort_int: int | None = 25

    def api_key(self) -> str | None:
        if self.api_key_cleared:
            return None
        if self.api_key_value:
            cleaned = sanitize_api_token(self.api_key_value)
            if cleaned:
                return cleaned
        for env_name in (
            self.api_key_env,
            "SKYDIVE_LLM_API_KEY",
            "SKYDIVE_API_TOKEN",
            "SKYDIVE_DS_LLM_API_KEY",
            "OPENAI_API_KEY",
        ):
            if env_name and (val := os.environ.get(env_name)):
                if cleaned := sanitize_api_token(val):
                    return cleaned
        return None


@dataclass
class ContextConfig:
    max_tokens: int = 131072  # 128K context window (auto-clamped if server advertises a smaller max_model_len)
    reserve_output_tokens: int = 4096
    evict_high_ratio: float = 0.90
    rollover_idle_ratio: float = 0.85  # Proactive rollover + background KV re-prefill once model output stops
    evict_target_ratio: float = 0.50  # Keep ~50% recent fast/slow interaction tail + compacted summary on rollover
    pin_prefix_tokens: int = 0  # 0 = lock System Prompt only (optional >0 pins earliest N tokens)
    keep_initial_frame: bool = False  # False = avoid pinning stale hours-old screenshots in 7x24 sessions
    compact_evicted_summary: bool = True
    prefill_on_rollover: bool = True
    max_summary_chars: int = 3200
    image_token_estimate: int = 900
    runs_dir: str = "runs"
    persistent_desktop_memory: bool = True
    desktop_memory_id: str = "desktop"
    restore_recent_memory: bool = True
    # Bounded on-disk screenshot retention for 7x24 sessions (`frames/`); 0 disables a dimension.
    frame_retention_max_files: int = 4000
    frame_retention_max_bytes: int = 1073741824  # 1 GiB
    frame_retention_max_age_hours: float = 0.0  # 0 = no age-based expiry
    frame_retention_min_keep: int = 64  # newest frames always retained


@dataclass
class VADConfig:
    backend: str = "silero"  # silero (local CPU ONNX) | auto | energy
    sample_rate: int = 16000
    frame_ms: int = 30
    speech_dbfs: float = -38.0
    silero_threshold: float = 0.5
    silero_model_path: str = ""
    start_ms: int = 90
    hangover_ms: int = 450
    streaming_partial: bool = True
    partial_min_ms: int = 300
    partial_interval_ms: int = 250


@dataclass
class ASRConfig:
    mode: str = "local"  # local (sherpa-onnx profile) | http (remote OpenAI-compatible) | ws | auto | mock
    local_profile: str = "sensevoice-small"  # "sensevoice-small" (bundled) | "paraformer-zh" | "whisper-small"
    endpoint: str = "http://127.0.0.1:8001/v1/audio/transcriptions"
    model: str = "FunAudioLLM/SenseVoiceSmall"
    local_model_dir: str = ""
    api_key_env: str = "SKYDIVE_ASR_TOKEN"
    api_key_value: str = ""
    api_key_cleared: bool = False
    language: str = ""
    timeout_s: float = 15.0

    def api_key(self) -> str | None:
        if self.api_key_cleared:
            return None
        if self.api_key_value:
            cleaned = sanitize_api_token(self.api_key_value)
            if cleaned:
                return cleaned
        for env_name in (self.api_key_env, "SKYDIVE_ASR_API_KEY", "SKYDIVE_ASR_TOKEN", "SKYDIVE_DS_ASR_API_KEY"):
            if env_name and (val := os.environ.get(env_name)):
                if cleaned := sanitize_api_token(val):
                    return cleaned
        return None


@dataclass
class TTSConfig:
    enabled: bool = False  # Speak assistant `say` replies aloud (barge-in cancellable)
    mode: str = "native"  # "native" (zero-size OS TTS) | "http" (OpenAI-compatible /v1/audio/speech)
    endpoint: str = ""
    model: str = ""
    voice: str = ""
    rate: float = 1.0  # 0.5..2.0 speech rate multiplier
    api_key_env: str = "SKYDIVE_TTS_TOKEN"
    api_key_value: str = ""
    api_key_cleared: bool = False
    timeout_s: float = 15.0

    def api_key(self) -> str | None:
        if self.api_key_cleared:
            return None
        if self.api_key_value:
            cleaned = sanitize_api_token(self.api_key_value)
            if cleaned:
                return cleaned
        for env_name in (self.api_key_env, "SKYDIVE_TTS_API_KEY", "SKYDIVE_TTS_TOKEN", "OPENAI_API_KEY"):
            if env_name and (val := os.environ.get(env_name)):
                if cleaned := sanitize_api_token(val):
                    return cleaned
        return None


@dataclass
class AgentConfig:
    max_steps_per_task: int = 36
    fast_burst_max_steps: int = 12  # Fast closed-loop steps before escalating to slow planner/verifier
    reflect_mode: str = "smart"  # "smart" (skip slow only for pure non-GUI Q&A; ALWAYS verify GUI tasks) | "always"
    coord_space: str = "pixel"  # "pixel" (native WxH screenshot pixels) | "normalized" (0..1000)
    device_target: str = "auto"  # "auto" (macos/windows/linux host) | "macos" | "windows" | "linux" | "android" ("phone")
    display_target: str = "auto"  # "auto" (follow active cursor/window screen) | monitor ID ("1", "2", or displayID)
    adb_serial: str = ""  # Optional Android ADB device serial (e.g. "emulator-5554" or "192.168.1.20:5555")
    adb_path: str = "adb"
    dry_run: bool = True
    virtual_cursor: bool = True  # Show smooth click-through AI virtual pointer overlay on desktop shells
    post_action_settle_ms: int = 250
    post_action_fresh_timeout_ms: int = 400
    auto_capture_screen: bool = False
    # Continuous visual screen-change trigger (audio + vision dual-driven)
    proactive_screen_watch: bool = False
    watch_min_interval_s: float = 0.6
    watch_min_change_ratio: float = 0.03
    watch_post_action_cooldown_s: float = 0.8
    active_stream_min_interval_s: float = 0.12
    active_stream_min_change_ratio: float = 0.012
    think_frame_interval_ms: int = 180
    watch_max_edge: int = 1470
    jpeg_quality: int = 65
    # Streaming partial-speech speculative early execution
    early_action_on_partial: bool = True
    early_action_min_chars: int = 3
    early_action_max_per_utterance: int = 5
    # Slow-model memory recall & controlled bash tool loop
    allow_slow_bash: bool = True
    slow_bash_timeout_s: float = 30.0
    slow_max_tool_rounds: int = 12


@dataclass
class AppConfig:
    server: ServerConfig = field(default_factory=ServerConfig)
    llm: LLMConfig = field(default_factory=LLMConfig)
    context: ContextConfig = field(default_factory=ContextConfig)
    vad: VADConfig = field(default_factory=VADConfig)
    asr: ASRConfig = field(default_factory=ASRConfig)
    tts: TTSConfig = field(default_factory=TTSConfig)
    agent: AgentConfig = field(default_factory=AgentConfig)
    # Only names and origins, never the contents of environment variables.
    env_overrides: dict[str, tuple[str, str]] = field(default_factory=dict, compare=False)


def _apply_section(target: Any, data: dict[str, Any]) -> None:
    for k, v in data.items():
        if hasattr(target, k):
            setattr(target, k, v)


# A second load sees previously imported keys in os.environ. Remember the
# source path only, and compare against the file on reload without caching values.
_local_env_origins: dict[str, Path] = {}


def _load_local_env(env_path: Path, local_keys: set[str]) -> None:
    """Populate missing env vars from a local gitignored `.env.local` file."""
    if not env_path.is_file():
        return
    try:
        for raw in env_path.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[7:].strip()
            if "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
                val = val[1:-1]
            if key and key not in os.environ:
                os.environ[key] = val
                _local_env_origins[key] = env_path
            if _local_env_origins.get(key) == env_path and os.environ.get(key) == val:
                local_keys.add(key.upper() if os.name == "nt" else key)
    except OSError:
        pass


def load_config(path: str | Path | None = None) -> AppConfig:
    cfg = AppConfig()
    local_keys: set[str] = set()
    if path is not None:
        p = Path(path).expanduser().resolve()
        in_app_bundle = ".app/Contents/" in p.as_posix()
        if in_app_bundle:
            _load_local_env(_default_user_data_dir() / ".env.local", local_keys)
        _load_local_env(p.parent / ".env.local", local_keys)
        with p.open("rb") as fh:
            raw = tomllib.load(fh)
        for sec in ("server", "llm", "context", "vad", "asr", "tts", "agent"):
            if isinstance(raw.get(sec), dict):
                _apply_section(getattr(cfg, sec), raw[sec])
        # Resolve relative runs_dir safely: never write inside a signed/read-only `.app` bundle or read-only DMG!
        runs_p = Path(cfg.context.runs_dir).expanduser()
        if not runs_p.is_absolute():
            base_dir = _default_user_data_dir() if (in_app_bundle or not os.access(p.parent, os.W_OK)) else p.parent
            cfg.context.runs_dir = str((base_dir / runs_p).resolve())
    else:
        runs_p = Path(cfg.context.runs_dir).expanduser()
        if not runs_p.is_absolute():
            cwd = _safe_cwd()
            if cwd is None or not os.access(cwd, os.W_OK):
                cfg.context.runs_dir = str((_default_user_data_dir() / runs_p).resolve())

    def record(field_name: str, key: str) -> None:
        cfg.env_overrides[field_name] = (key, ".env.local" if key in local_keys else "env")

    def override(field_name: str, *keys: str) -> str | None:
        for key in keys:
            if value := os.environ.get(key):
                record(field_name, key)
                return value
        return None

    if v := override("server.host", "SKYDIVE_DS_HOST"):
        cfg.server.host = v
    if v := override("server.port", "SKYDIVE_DS_PORT"):
        cfg.server.port = int(v)
    if v := override("llm.dialect", "SKYDIVE_DS_DIALECT"):
        cfg.llm.dialect = v
    if v := override("llm.base_url", "SKYDIVE_API_BASE_URL", "SKYDIVE_DS_LLM_BASE_URL", "OPENAI_BASE_URL"):
        cfg.llm.base_url = v.rstrip("/")
    if v := override("llm.model", "SKYDIVE_MODEL", "SKYDIVE_DS_LLM_MODEL"):
        cfg.llm.model = v
    if v := override("llm.api_key_value", "SKYDIVE_LLM_API_KEY", "SKYDIVE_API_TOKEN", "SKYDIVE_DS_LLM_API_KEY", "OPENAI_API_KEY"):
        cfg.llm.api_key_value = v
    if v := override("llm.fallback_base_url", "SKYDIVE_FALLBACK_API_BASE_URL", "SKYDIVE_FALLBACK_LLM_BASE_URL"):
        cfg.llm.fallback_base_url = v.rstrip("/")
    if v := override("llm.fallback_model", "SKYDIVE_FALLBACK_MODEL", "SKYDIVE_FALLBACK_LLM_MODEL"):
        cfg.llm.fallback_model = v
    if v := override("llm.fallback_api_key_value", "SKYDIVE_FALLBACK_API_TOKEN", "SKYDIVE_FALLBACK_API_KEY"):
        cfg.llm.fallback_api_key_value = v
    for env_key, attr in (("SKYDIVE_ACTION_TEMPERATURE", "action_temperature"), ("SKYDIVE_REFLECT_TEMPERATURE", "reflect_temperature")):
        raw_temp = os.environ.get(env_key)
        if raw_temp is not None and raw_temp.strip():
            record(f"llm.{attr}", env_key)
            setattr(cfg.llm, attr, None if raw_temp.strip().lower() in ("none", "off", "omit") else float(raw_temp))
    if v := override("llm.fast_reasoning_effort", "SKYDIVE_FAST_REASONING_EFFORT"):
        cfg.llm.fast_reasoning_effort = v
    if v := override("asr.mode", "SKYDIVE_ASR_MODE", "SKYDIVE_DS_ASR_MODE"):
        cfg.asr.mode = v
    if v := override("asr.local_profile", "SKYDIVE_ASR_PROFILE"):
        cfg.asr.local_profile = v.strip().lower()
    if v := override("asr.local_model_dir", "SKYDIVE_LOCAL_ASR_DIR"):
        cfg.asr.local_model_dir = v
    if v := override("asr.endpoint", "SKYDIVE_ASR_URL", "SKYDIVE_DS_ASR_ENDPOINT"):
        cfg.asr.endpoint = v
    if v := override("asr.model", "SKYDIVE_ASR_MODEL", "SKYDIVE_DS_ASR_MODEL"):
        cfg.asr.model = v
    if v := override("asr.api_key_value", "SKYDIVE_ASR_API_KEY", "SKYDIVE_ASR_TOKEN", "SKYDIVE_DS_ASR_API_KEY"):
        cfg.asr.api_key_value = v
    if v := override("tts.enabled", "SKYDIVE_TTS_ENABLED"):
        cfg.tts.enabled = v.strip().lower() in {"1", "true", "yes", "on"}
    if v := override("tts.mode", "SKYDIVE_TTS_MODE"):
        cfg.tts.mode = v.strip().lower()
    if v := override("tts.endpoint", "SKYDIVE_TTS_URL"):
        cfg.tts.endpoint = v.strip()
    if v := override("tts.model", "SKYDIVE_TTS_MODEL"):
        cfg.tts.model = v.strip()
    if v := override("tts.voice", "SKYDIVE_TTS_VOICE"):
        cfg.tts.voice = v.strip()
    if v := override("tts.api_key_value", "SKYDIVE_TTS_TOKEN", "SKYDIVE_TTS_API_KEY"):
        cfg.tts.api_key_value = v.strip()
    if v := override("agent.dry_run", "SKYDIVE_DS_DRY_RUN"):
        cfg.agent.dry_run = v.lower() in {"1", "true", "yes", "on"}
    if v := override("agent.device_target", "SKYDIVE_TARGET", "SKYDIVE_DEVICE_TARGET"):
        cfg.agent.device_target = v.strip().lower()
    if v := override("agent.display_target", "SKYDIVE_DISPLAY_TARGET"):
        cfg.agent.display_target = v.strip()
    if v := override("agent.adb_serial", "SKYDIVE_ADB_SERIAL", "ANDROID_SERIAL"):
        cfg.agent.adb_serial = v.strip()
    if v := override("agent.adb_path", "SKYDIVE_ADB_PATH"):
        cfg.agent.adb_path = v.strip()
    return cfg
