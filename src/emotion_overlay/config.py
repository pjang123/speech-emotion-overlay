"""Typed configuration loaded from YAML (config.yaml; every key is optional)."""

import logging
from pathlib import Path
from typing import Any, Literal

import yaml
from pydantic import BaseModel, Field, field_validator, model_validator

from emotion_overlay.emotions import EMOTIONS

log = logging.getLogger(__name__)

Device = Literal["cpu", "cuda", "auto"]


class AudioConfig(BaseModel):
    device: int | None = None  # PortAudio index; only used when no name is saved
    # The mic is remembered by name (and audio API), because indexes shift when
    # devices are plugged in or removed.
    device_name: str | None = None
    device_hostapi: str | None = None


class VadConfig(BaseModel):
    threshold: float = Field(0.5, ge=0.05, le=0.95)
    min_silence_ms: int = Field(400, ge=50, le=5000)
    speech_pad_ms: int = Field(150, ge=0, le=1000)
    min_utterance_ms: int = Field(250, ge=0)
    max_utterance_s: float = Field(6.0, ge=1.0, le=30.0)


OLD_GPU_MODEL = "small.en"
DEFAULT_GPU_MODEL = "large-v3-turbo"


class AsrConfig(BaseModel):
    backend: Literal["auto", "faster-whisper", "transformers"] = "auto"
    model: str = "base.en"  # used on the CPU
    # Used when speech-to-text runs on the GPU. Measured on an RTX 5070: ~110 ms per
    # sentence, as fast as small.en there and better on accents and noisy speech; on a
    # CPU it would take ~5 s, so the CPU keeps the small model.
    gpu_model: str = DEFAULT_GPU_MODEL
    device: Device = "auto"  # GPU if PyTorch can use one (see compute.py), else CPU
    compute_type: str = "int8"
    language: str | None = "en"
    beam_size: int = Field(1, ge=1, le=10)
    no_speech_threshold: float = Field(0.6, ge=0.0, le=1.0)


class ClassifierConfig(BaseModel):
    model: str = "j-hartmann/emotion-english-distilroberta-base"
    device: Device = "auto"  # GPU if PyTorch can use one (see compute.py), else CPU
    window_seconds: float = Field(6.0, ge=0.0, le=60.0)
    slang: bool = True  # translate slang ("lol" -> "haha") before the text model; see slang.py
    # While someone is still talking, re-check the words every this many seconds of
    # speech, so the image can change before the sentence ends. 0 = only after it ends.
    # None = automatic: INTERIM_GPU_S when speech-to-text runs on the GPU, else INTERIM_CPU_S.
    interim_s: float | None = Field(None, ge=0.0, le=10.0)


# Audio model label -> the emotions it stands for. If a label lists several, its
# probability is shared among them in proportion to the text model's scores (the
# voice says "agitated", the words say which kind). Labels left out are ignored.
# The default model (Vox-Profile, trained on podcast speech) knows all seven emotions
# plus "contempt" and "other", which have no image group here.
DEFAULT_VOICE_MODEL = "tiantiaf/wavlm-large-categorical-emotion"
DEFAULT_AUDIO_LABEL_MAP: dict[str, list[str]] = {
    "anger": ["anger"],
    "disgust": ["disgust"],
    "fear": ["fear"],
    "happiness": ["joy"],
    "neutral": ["neutral"],
    "sadness": ["sadness"],
    "surprise": ["surprise"],
}

# The previous default (4 coarse moods). Config files that still have it saved
# unchanged are moved to the new default when loaded; see load_config.
OLD_VOICE_MODEL = "superb/hubert-base-superb-er"
OLD_AUDIO_LABEL_MAP: dict[str, list[str]] = {
    "neu": ["neutral"],
    "hap": ["joy", "surprise"],
    "ang": ["anger", "disgust", "fear"],
    "sad": ["sadness"],
}


class AudioEmotionConfig(BaseModel):
    """Tone-of-voice emotion model, fused with the text model's scores."""

    enabled: bool = True
    model: str = DEFAULT_VOICE_MODEL
    device: Device = "auto"  # GPU if PyTorch can use one (see compute.py), else CPU
    # On the CPU, run a compressed (int8) copy of the voice model through ONNX Runtime:
    # ~3.5x less memory, ~2.6x faster, made from the model once (classify/onnx_voice.py).
    cpu_int8: bool = True
    weight: float = Field(0.25, ge=0.0, le=1.0)  # voice share of the fused score; 0 = words only
    label_map: dict[str, list[str]] = Field(
        default_factory=lambda: {k: list(v) for k, v in DEFAULT_AUDIO_LABEL_MAP.items()}
    )

    @field_validator("label_map")
    @classmethod
    def _valid_map(cls, value: dict[str, list[str]]) -> dict[str, list[str]]:
        seen: set[str] = set()
        for label, targets in value.items():
            if not targets:
                raise ValueError(f"audio label '{label}' maps to no emotions")
            for emotion in targets:
                if emotion not in EMOTIONS:
                    raise ValueError(f"unknown emotion '{emotion}' in label_map")
                if emotion in seen:
                    # Calibration needs to know which voice label each emotion belongs to.
                    raise ValueError(f"emotion '{emotion}' is mapped from two audio labels")
                seen.add(emotion)
        return value


def _emotion_thresholds(value: dict[str, float], what: str) -> dict[str, float]:
    for emotion, threshold in value.items():
        if emotion not in EMOTIONS:
            raise ValueError(f"unknown emotion '{emotion}' in {what}")
        if not 0.0 <= threshold <= 1.0:
            raise ValueError(f"{what}.{emotion} must be between 0 and 1")
    return value


class StateConfig(BaseModel):
    confidence_threshold: float = Field(0.5, ge=0.0, le=1.0)
    # Per-emotion overrides of confidence_threshold, e.g. {disgust: 0.7} makes disgust
    # need a higher score than the rest. Emotions left out use confidence_threshold.
    confidence_thresholds: dict[str, float] = Field(default_factory=dict)
    low_confidence: Literal["hold", "neutral"] = "hold"
    silence_timeout_s: float = Field(3.0, ge=0.5, le=600.0)
    # Stability (anti-flicker). The defaults switch on every window, i.e. all off.
    smoothing: float = Field(1.0, gt=0.0, le=1.0)  # EMA weight of the newest window; 1 = off
    persist_windows: int = Field(1, ge=1, le=10)  # windows a new emotion must stay on top
    instant_switch_margin: float = Field(0.0, ge=0.0, le=1.0)  # lead that skips the wait; 0 = off
    min_display_s: float = Field(0.0, ge=0.0, le=60.0)

    @field_validator("confidence_thresholds")
    @classmethod
    def _valid_thresholds(cls, value: dict[str, float]) -> dict[str, float]:
        return _emotion_thresholds(value, "confidence_thresholds")

    def threshold_for(self, emotion: str) -> float:
        return self.confidence_thresholds.get(emotion, self.confidence_threshold)


# Short animations the overlay can play when an emotion's image appears.
EFFECTS: tuple[str, ...] = ("shake", "pulse", "jump", "tremble", "droop")


class DisplayConfig(BaseModel):
    transition: Literal["fade", "cut", "bounce"] = "fade"
    fade_ms: int = Field(300, ge=0, le=5000)
    rotation: Literal["random", "cycle"] = "random"
    new_image_each_utterance: bool = False
    strong_threshold: float = Field(0.85, ge=0.0, le=1.0)  # "strong" tier at or above this
    strong_thresholds: dict[str, float] = Field(default_factory=dict)  # per-emotion overrides
    fallbacks: dict[str, str] = Field(default_factory=dict)
    effects: dict[str, str] = Field(default_factory=dict)  # emotion -> effect; none by default

    @field_validator("effects")
    @classmethod
    def _known_effects(cls, value: dict[str, str]) -> dict[str, str]:
        for emotion, effect in value.items():
            if emotion not in EMOTIONS:
                raise ValueError(f"unknown emotion '{emotion}' in effects")
            if effect not in EFFECTS:
                raise ValueError(f"unknown effect '{effect}' (use {', '.join(EFFECTS)})")
        return value

    @field_validator("strong_thresholds")
    @classmethod
    def _valid_thresholds(cls, value: dict[str, float]) -> dict[str, float]:
        return _emotion_thresholds(value, "strong_thresholds")

    def strong_threshold_for(self, emotion: str) -> float:
        return self.strong_thresholds.get(emotion, self.strong_threshold)

    @field_validator("fallbacks")
    @classmethod
    def _known_emotions(cls, value: dict[str, str]) -> dict[str, str]:
        unknown = {e for pair in value.items() for e in pair if e not in EMOTIONS}
        if unknown:
            raise ValueError(f"unknown emotions in fallbacks: {sorted(unknown)}")
        return value


class UploadConfig(BaseModel):
    max_bytes: int = Field(10 * 1024 * 1024, ge=1024)
    max_pixels: int = Field(4096 * 4096, ge=1)
    max_import_bytes: int = Field(200 * 1024 * 1024, ge=1024)


class ServerConfig(BaseModel):
    host: str = "127.0.0.1"
    port: int = Field(8765, ge=1, le=65535)


HotkeyAction = Literal["auto", "emotion", "image", "trigger"]
_ID_PATTERN = r"^[0-9a-f]{32}$"
# Three modifiers by default so the keys can't clash with typing (Ctrl+Alt is
# AltGr on many keyboard layouts, where AltGr + a digit types a character).
DEFAULT_HOTKEY_MODIFIERS = "ctrl+alt+shift"


class HotkeyBinding(BaseModel):
    """One key combination and what it does.

    auto: back to detected emotions. emotion: hold `emotion` (press again to release).
    image: show `image_id`, held until pressed again, or for `duration_s` seconds.
    trigger: fire the word trigger `trigger_id` as if its phrase had been said.
    """

    keys: str
    action: HotkeyAction
    emotion: str | None = None
    image_id: str | None = Field(None, pattern=_ID_PATTERN)
    trigger_id: str | None = Field(None, pattern=_ID_PATTERN)
    duration_s: float | None = Field(None, ge=0.5, le=60.0)

    @field_validator("keys")
    @classmethod
    def _valid_keys(cls, value: str) -> str:
        from emotion_overlay.hotkeys import normalize_keys

        return normalize_keys(value)

    @model_validator(mode="after")
    def _target_matches_action(self) -> "HotkeyBinding":
        needed = {"emotion": "emotion", "image": "image_id", "trigger": "trigger_id"}
        field = needed.get(self.action)
        if field and getattr(self, field) is None:
            raise ValueError(f"a '{self.action}' hotkey needs {field}")
        if self.action == "emotion" and self.emotion not in EMOTIONS:
            raise ValueError(f"unknown emotion '{self.emotion}'")
        # Drop whatever belongs to other actions, so the saved file stays readable.
        for name in ("emotion", "image_id", "trigger_id"):
            if name != field:
                setattr(self, name, None)
        if self.action != "image":
            self.duration_s = None
        return self


def default_hotkeys(modifiers: str = DEFAULT_HOTKEY_MODIFIERS) -> list[HotkeyBinding]:
    """modifiers + 1..7 hold an emotion (in EMOTIONS order), modifiers + 0 = automatic."""
    return [
        HotkeyBinding(keys=f"{modifiers}+0", action="auto"),
        *(
            HotkeyBinding(keys=f"{modifiers}+{i}", action="emotion", emotion=emotion)
            for i, emotion in enumerate(EMOTIONS, start=1)
        ),
    ]


class HotkeyConfig(BaseModel):
    """Global hotkeys (Windows). Not a live "setting": changed through its own API
    and left out of setup exports, like OBS, because keys are personal to this PC."""

    enabled: bool = True
    bindings: list[HotkeyBinding] = Field(default_factory=default_hotkeys)

    @field_validator("bindings")
    @classmethod
    def _unique_keys(cls, value: list[HotkeyBinding]) -> list[HotkeyBinding]:
        from emotion_overlay.hotkeys import MAX_BINDINGS, describe_keys

        if len(value) > MAX_BINDINGS:
            raise ValueError(f"at most {MAX_BINDINGS} hotkeys")
        seen: set[str] = set()
        for binding in value:
            if binding.keys in seen:
                raise ValueError(f"{describe_keys(binding.keys)} is used for two hotkeys")
            seen.add(binding.keys)
        return value


class ObsConfig(BaseModel):
    """Drive OBS through its WebSocket server (OBS 28+: Tools -> WebSocket Server Settings).

    Not a live "setting": changed through its own API and left out of setup exports,
    so an imported setup can't point the app at another machine.
    """

    enabled: bool = False
    host: str = "127.0.0.1"
    port: int = Field(4455, ge=1, le=65535)
    password: str = Field("", max_length=256)  # kept in config.yaml on this PC only
    scenes: dict[str, str] = Field(default_factory=dict)  # emotion -> scene to switch to
    filter_source: str = Field("", max_length=256)  # source whose filters are toggled
    filters: dict[str, str] = Field(default_factory=dict)  # emotion -> filter to turn on

    @field_validator("scenes", "filters")
    @classmethod
    def _emotion_names(cls, value: dict[str, str]) -> dict[str, str]:
        for emotion, name in value.items():
            if emotion not in EMOTIONS:
                raise ValueError(f"unknown emotion '{emotion}'")
            if not name or len(name) > 256:
                raise ValueError(f"bad OBS name for {emotion}")
        return value


class SubtitlesConfig(BaseModel):
    """Where Live Subtitles (a separate, optional app) runs.

    The /subtitles page, a Browser source of its own in OBS, shows Live Subtitles'
    overlay from this port. Like OBS, not a live "setting": changed through its own
    API and left out of setup exports.
    """

    port: int = Field(8766, ge=1024, le=65535)  # Live Subtitles' server port


class DebugConfig(BaseModel):
    save_audio: bool = False
    save_transcripts: bool = False


INTERIM_GPU_S = 0.5  # each check takes ~0.1 s on a GPU
INTERIM_CPU_S = 1.0  # ~0.3 s on a CPU, which could delay the end-of-sentence result

# 2: new default voice model; 3: automatic interim_s; 4: hotkey bindings; 5: GPU Whisper
CONFIG_VERSION = 5


class AppConfig(BaseModel):
    config_version: int = CONFIG_VERSION
    audio: AudioConfig = Field(default_factory=AudioConfig)
    vad: VadConfig = Field(default_factory=VadConfig)
    asr: AsrConfig = Field(default_factory=AsrConfig)
    classifier: ClassifierConfig = Field(default_factory=ClassifierConfig)
    audio_emotion: AudioEmotionConfig = Field(default_factory=AudioEmotionConfig)
    state: StateConfig = Field(default_factory=StateConfig)
    display: DisplayConfig = Field(default_factory=DisplayConfig)
    uploads: UploadConfig = Field(default_factory=UploadConfig)
    server: ServerConfig = Field(default_factory=ServerConfig)
    hotkeys: HotkeyConfig = Field(default_factory=HotkeyConfig)
    obs: ObsConfig = Field(default_factory=ObsConfig)
    subtitles: SubtitlesConfig = Field(default_factory=SubtitlesConfig)
    debug: DebugConfig = Field(default_factory=DebugConfig)
    data_dir: Path = Path("data")


def load_config(path: Path) -> AppConfig:
    """Load config from YAML, falling back to defaults when the file does not exist."""
    if not path.exists():
        log.info("No %s found, using defaults", path)
        return AppConfig()
    raw = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    if isinstance(raw, dict):
        _migrate(raw)
    return AppConfig.model_validate(raw)


def _migrate(raw: dict[str, Any]) -> None:
    """Upgrade an older config file in place (the new version is saved on the next save).

    Every save writes all settings, so an old default can't be told apart from a
    deliberate choice except by the file's version. Each step only touches files
    from before its version that still hold the old default.
    """
    version = raw.get("config_version", 1)
    if not isinstance(version, int) or version >= CONFIG_VERSION:
        return
    voice = raw.get("audio_emotion")
    if (
        version < 2
        and isinstance(voice, dict)
        and voice.get("model", OLD_VOICE_MODEL) == OLD_VOICE_MODEL
        and voice.get("label_map", OLD_AUDIO_LABEL_MAP) == OLD_AUDIO_LABEL_MAP
    ):
        log.info("Switching the tone-of-voice model to the new default, %s", DEFAULT_VOICE_MODEL)
        voice.pop("model", None)
        voice.pop("label_map", None)
    words = raw.get("classifier")
    if version < 3 and isinstance(words, dict) and words.get("interim_s") == 1.0:
        words.pop("interim_s")  # the old fixed default becomes automatic
    keys = raw.get("hotkeys")
    if version < 4 and isinstance(keys, dict) and "modifiers" in keys:
        # Modifiers + 0..7 became a list of bindings; keep the modifiers that were chosen.
        modifiers = keys.pop("modifiers")
        if "bindings" not in keys:
            try:
                keys["bindings"] = [
                    b.model_dump(mode="json") for b in default_hotkeys(str(modifiers))
                ]
            except ValueError:
                log.warning("Ignoring unusable hotkeys.modifiers %r", modifiers)
    asr = raw.get("asr")
    if version < 5 and isinstance(asr, dict) and asr.get("gpu_model") == OLD_GPU_MODEL:
        log.info("Switching speech-to-text on the GPU to the new default, %s", DEFAULT_GPU_MODEL)
        asr.pop("gpu_model")
    raw["config_version"] = CONFIG_VERSION


def save_config(config: AppConfig, path: Path) -> None:
    """Write the full config back to YAML (comments from a hand-edited file are not kept)."""
    data = config.model_dump(mode="json")
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(yaml.safe_dump(data, sort_keys=False), encoding="utf-8")
    tmp.replace(path)
