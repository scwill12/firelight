"""Settings, read once from the environment and validated before anything starts."""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

VALID_DEVICES = ("auto", "cpu", "cuda")
VALID_BACKENDS = ("local", "groq")
DEFAULT_GROQ_MODEL = "whisper-large-v3-turbo"


class ConfigError(Exception):
    """A required setting is missing or malformed."""


@dataclass(frozen=True)
class Config:
    abs_url: str
    abs_token: str
    api_token: str
    model: str
    device: str
    compute_type: str | None
    language: str | None
    data_dir: Path
    port: int
    beam_size: int
    cpu_threads: int
    backend: str
    groq_api_key: str | None
    groq_model: str

    @property
    def active_model(self) -> str:
        return self.groq_model if self.backend == "groq" else self.model

    def __repr__(self) -> str:
        # Keeps the three secrets out of any traceback or log line that prints a Config.
        return (
            f"Config(abs_url={self.abs_url!r}, backend={self.backend!r},"
            f" model={self.active_model!r})"
        )


def load_config(environ: Mapping[str, str]) -> Config:
    """Build a Config from environment variables, raising ConfigError naming the bad one."""
    device = _choice(environ, "DEVICE", VALID_DEVICES, default="auto")
    backend = _choice(environ, "BACKEND", VALID_BACKENDS, default="local")
    groq_api_key = _required(environ, "GROQ_API_KEY") if backend == "groq" else None
    return Config(
        abs_url=_required(environ, "ABS_URL").rstrip("/"),
        abs_token=_required(environ, "ABS_TOKEN"),
        api_token=_required(environ, "API_TOKEN"),
        model=_optional(environ, "MODEL") or "small",
        device=device,
        compute_type=_optional(environ, "COMPUTE_TYPE"),
        language=_optional(environ, "LANGUAGE"),
        data_dir=Path(_optional(environ, "DATA_DIR") or "/data"),
        port=_positive_int(environ, "PORT", default=8787),
        beam_size=_positive_int(environ, "BEAM_SIZE", default=1),
        # Four of the eight cores leaves the server room for Audiobookshelf itself.
        cpu_threads=_positive_int(environ, "CPU_THREADS", default=4),
        backend=backend,
        groq_api_key=groq_api_key,
        groq_model=_optional(environ, "GROQ_MODEL") or DEFAULT_GROQ_MODEL,
    )


def _choice(
    environ: Mapping[str, str], name: str, allowed: tuple[str, ...], *, default: str
) -> str:
    value = (_optional(environ, name) or default).lower()
    if value not in allowed:
        raise ConfigError(f"{name} must be one of {', '.join(allowed)}, got {value!r}")
    return value


def _optional(environ: Mapping[str, str], name: str) -> str | None:
    value = environ.get(name, "").strip()
    return value or None


def _required(environ: Mapping[str, str], name: str) -> str:
    value = _optional(environ, name)
    if value is None:
        raise ConfigError(f"{name} is not set; the service will not start without it")
    return value


def _positive_int(environ: Mapping[str, str], name: str, *, default: int) -> int:
    raw = _optional(environ, name)
    if raw is None:
        return default
    try:
        value = int(raw)
    except ValueError as error:
        raise ConfigError(f"{name} must be a whole number, got {raw!r}") from error
    if value <= 0:
        raise ConfigError(f"{name} must be greater than zero, got {value}")
    return value
