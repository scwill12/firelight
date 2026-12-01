"""Entry point: `python -m transcriber`. Settings come from the environment."""

from __future__ import annotations

import logging
import os
import signal
import sys
import threading
from collections.abc import Callable
from pathlib import Path
from types import FrameType

from . import CONTRACT_VERSION
from .abs_client import HTTPABSClient, Track
from .config import Config, ConfigError, load_config
from .engine import Transcriber, WhisperTranscriber, default_compute_type, resolve_device
from .groq_engine import GroqTranscriber
from .jobs import JobQueue
from .sampling import StreamingWindowSource, WindowSource
from .server import ServiceInfo, make_server
from .work import ItemTranscriber

logger = logging.getLogger("transcriber")


def build_transcriber(config: Config) -> tuple[Transcriber, str]:
    """Return the configured backend and the device it reports in /health."""
    if config.backend == "groq":
        if config.groq_api_key is None:
            raise ConfigError("GROQ_API_KEY is not set; BACKEND=groq needs it")
        # The work happens at Groq; this machine only cuts and encodes audio.
        return GroqTranscriber(api_key=config.groq_api_key, model_name=config.groq_model), "cpu"
    device = resolve_device(config.device)
    transcriber = WhisperTranscriber(
        model_name=config.model,
        device=device,
        compute_type=config.compute_type or default_compute_type(device),
        beam_size=config.beam_size,
        cpu_threads=config.cpu_threads,
        download_root=config.data_dir / "models",
    )
    return transcriber, device


def main() -> int:
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s"
    )
    try:
        config = load_config(os.environ)
    except ConfigError as error:
        print(f"transcriber: {error}", file=sys.stderr)
        return 2
    abs_client = HTTPABSClient(base_url=config.abs_url, token=config.abs_token)
    transcriber, device = build_transcriber(config)

    def window_sources(
        track: Track, scratch: Path, should_stop: Callable[[], bool]
    ) -> WindowSource:
        return StreamingWindowSource(
            abs_client=abs_client, track=track, scratch=scratch, should_stop=should_stop
        )

    item_transcriber = ItemTranscriber(
        abs_client=abs_client,
        transcriber=transcriber,
        window_sources=window_sources,
        tmp_dir=config.data_dir / "tmp",
        language=config.language,
    )
    queue = JobQueue(
        data_dir=config.data_dir, item_transcriber=item_transcriber, model=config.active_model
    )
    worker = threading.Thread(target=queue.run_forever, name="transcriber-worker", daemon=True)
    worker.start()
    info = ServiceInfo(
        config.api_token, config.active_model, device, config.backend, CONTRACT_VERSION
    )
    server = make_server(host="0.0.0.0", port=config.port, queue=queue, info=info)
    signal.signal(signal.SIGTERM, _raise_keyboard_interrupt)
    logger.info(
        "listening on port %d, backend %s, model %s",
        config.port,
        config.backend,
        config.active_model,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("shutting down; a running job resumes at the next start")
    finally:
        queue.stop()
        server.server_close()
        worker.join(timeout=10)
    return 0


def _raise_keyboard_interrupt(signum: int, frame: FrameType | None) -> None:
    # Docker stops a container with SIGTERM; treat it like Ctrl-C so shutdown is orderly.
    raise KeyboardInterrupt


if __name__ == "__main__":
    sys.exit(main())
