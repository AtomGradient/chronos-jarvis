#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
"""Chronos Jarvis Python Agent — 100% Public PyPI `chronos-learn==0.6.17` + `chronos-infer==0.6.17`."""
from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
from pathlib import Path
import re
import struct
import sys
import threading
import time
from typing import Any
import uuid

import chronos_infer
from chronos_infer import ASRSession, ChronosBrain, TTSSession, VLMSession
import chronos_learn
from chronos_learn import SourceKind, from_pretrained


def clean_spoken_reply(raw_text: str) -> str:
    s = raw_text or ""
    for open_tag, close_tag in (
        ("<think>", "</think>"),
        ("<|channel>thought", "<channel|>"),
        ("<action>", "</action>"),
        ("<tool_call>", "</tool_call>"),
    ):
        pattern = re.compile(re.escape(open_tag) + r".*?" + re.escape(close_tag), re.IGNORECASE | re.DOTALL)
        s = pattern.sub("", s)
        idx = s.lower().find(open_tag.lower())
        if idx != -1:
            s = s[:idx]
    s = re.sub(r"[*`#]", "", s)
    return s.strip()


def parse_source_kind(obj: dict[str, Any]) -> int:
    untrusted_val = obj.get("untrusted")
    if isinstance(untrusted_val, bool) and untrusted_val:
        return SourceKind.EXTERNAL_UNTRUSTED
    if isinstance(untrusted_val, int) and untrusted_val != 0:
        return SourceKind.EXTERNAL_UNTRUSTED
    raw_sk = obj.get("source_kind")
    if isinstance(raw_sk, int) and not isinstance(raw_sk, bool):
        if raw_sk == 2:
            return SourceKind.EXTERNAL_UNTRUSTED
        if raw_sk == 1:
            return SourceKind.PASSIVE_OBSERVE
        if raw_sk == 3 and hasattr(SourceKind, "PENDING_TELEMETRY"):
            return int(getattr(SourceKind, "PENDING_TELEMETRY"))
        return SourceKind.OWNER_EXPLICIT
    sk_str = str(raw_sk or "owner_explicit").strip().lower()
    if sk_str in ("external_untrusted", "untrusted", "2"):
        return SourceKind.EXTERNAL_UNTRUSTED
    if sk_str in ("passive_observe", "passive", "1"):
        return SourceKind.PASSIVE_OBSERVE
    if sk_str in ("pending_telemetry", "pending", "3") and hasattr(SourceKind, "PENDING_TELEMETRY"):
        return int(getattr(SourceKind, "PENDING_TELEMETRY"))
    return SourceKind.OWNER_EXPLICIT


def decode_raw_f32_le(raw: bytes) -> list[float]:
    if len(raw) < 4 or (len(raw) % 4) != 0:
        return []
    count = len(raw) // 4
    vals = struct.unpack(f"<{count}f", raw)
    return [max(-1.0, min(1.0, v)) if math.isfinite(v) else 0.0 for v in vals]


def float32_to_int16_le_bytes(samples: list[float]) -> bytes:
    out = bytearray(len(samples) * 2)
    for i, v in enumerate(samples):
        fv = max(-1.0, min(1.0, v)) if math.isfinite(v) else 0.0
        struct.pack_into("<h", out, i * 2, int(round(fv * 32767.0)))
    return bytes(out)


def decode_wav_to_16k_f32(wav_bytes: bytes) -> list[float]:
    if len(wav_bytes) < 44 or wav_bytes[:4] != b"RIFF" or wav_bytes[8:12] != b"WAVE":
        return []
    audio_fmt = 0
    channels = 0
    sample_rate = 0
    bits_per_sample = 0
    saw_fmt = False
    data_payload = b""
    saw_data = False

    cursor = 12
    total_len = len(wav_bytes)
    while cursor + 8 <= total_len:
        tag = wav_bytes[cursor : cursor + 4]
        chunk_size = struct.unpack_from("<I", wav_bytes, cursor + 4)[0]
        p_start = cursor + 8
        p_end = min(total_len, p_start + chunk_size)
        if tag == b"fmt ":
            if p_end - p_start < 16:
                return []
            fmt_code, ch, sr, _br, _ba, bps = struct.unpack_from("<HHIIHH", wav_bytes, p_start)
            if fmt_code == 0xFFFE and (p_end - p_start) >= 40:
                fmt_code = struct.unpack_from("<H", wav_bytes, p_start + 24)[0]
            audio_fmt = fmt_code
            channels = ch
            sample_rate = sr
            bits_per_sample = bps
            saw_fmt = True
        elif tag == b"data":
            data_payload = wav_bytes[p_start:p_end]
            saw_data = True
            break
        padded = chunk_size + (chunk_size & 1)
        cursor = p_start + padded

    if (
        not saw_fmt
        or not saw_data
        or audio_fmt not in (1, 3)
        or not (1 <= channels <= 8)
        or not (4000 <= sample_rate <= 192000)
        or not data_payload
    ):
        return []
    if not ((audio_fmt == 1 and bits_per_sample in (16, 24, 32)) or (audio_fmt == 3 and bits_per_sample == 32)):
        return []

    bps_bytes = bits_per_sample // 8
    frame_stride = bps_bytes * channels
    frame_count = len(data_payload) // frame_stride
    if frame_count <= 0:
        return []

    mono: list[float] = [0.0] * frame_count
    inv_ch = 1.0 / float(channels)
    for f in range(frame_count):
        acc = 0.0
        f_base = f * frame_stride
        for c in range(channels):
            off = f_base + c * bps_bytes
            if audio_fmt == 1 and bits_per_sample == 16:
                s = struct.unpack_from("<h", data_payload, off)[0] / 32768.0
            elif audio_fmt == 1 and bits_per_sample == 24:
                b0, b1, b2 = data_payload[off], data_payload[off + 1], data_payload[off + 2]
                signed24 = b0 | (b1 << 8) | ((b2 - 256 if b2 >= 128 else b2) << 16)
                s = signed24 / 8388608.0
            elif audio_fmt == 1 and bits_per_sample == 32:
                s = struct.unpack_from("<i", data_payload, off)[0] / 2147483648.0
            else:
                flt = struct.unpack_from("<f", data_payload, off)[0]
                s = flt if math.isfinite(flt) else 0.0
            acc += s
        mono[f] = max(-1.0, min(1.0, acc * inv_ch))

    if sample_rate == 16000:
        return mono
    out_count = int(round(frame_count * 16000.0 / float(sample_rate)))
    if out_count <= 0:
        return []
    if frame_count == 1:
        return [mono[0]] * out_count
    ratio = float(sample_rate) / 16000.0
    max_idx = frame_count - 1
    resampled = [0.0] * out_count
    for i in range(out_count):
        src_pos = i * ratio
        idx0 = min(max_idx, int(src_pos))
        idx1 = min(max_idx, idx0 + 1)
        frac = src_pos - idx0
        resampled[i] = mono[idx0] + (mono[idx1] - mono[idx0]) * frac
    return resampled


def resolve_model_bundle(
    model_id_or_path: str,
    *,
    cache_dir: str | None = None,
    staging_dir: str | None = None,
    allow_network: bool = True,
) -> tuple[Path, Path | None, Path | None, Path | None]:
    def _inspect(mdir: Path, outer_root: Path | None) -> tuple[Path, Path | None, Path | None, Path | None] | None:
        if not (mdir.is_dir() and (mdir / "config.json").exists()):
            return None
        real_dir = mdir.resolve()
        v9rk_cand = mdir / "chronos_coupling.v9rk"
        v9rk = v9rk_cand.resolve() if v9rk_cand.exists() else None
        vis_v9rk_cand = mdir / "chronos_coupling_vision.v9rk"
        vis_v9rk = vis_v9rk_cand.resolve() if vis_v9rk_cand.exists() else None
        v9ek = None
        ek_cands = [
            mdir / "chronos_epistemic_fast_kernel.v9ek",
            mdir.parent / "chronos_epistemic_fast_kernel.v9ek",
            real_dir / "chronos_epistemic_fast_kernel.v9ek",
            real_dir.parent / "chronos_epistemic_fast_kernel.v9ek",
        ]
        if outer_root is not None:
            ek_cands.insert(1, outer_root / "chronos_epistemic_fast_kernel.v9ek")
        for cand_ek in ek_cands:
            if cand_ek.exists():
                v9ek = cand_ek.resolve()
                break
        return real_dir, v9rk, vis_v9rk, v9ek

    direct = Path(model_id_or_path).expanduser()
    if direct.exists():
        mdir = direct if direct.is_dir() else direct.parent
        hit = _inspect(mdir, mdir.parent)
        if hit is not None:
            return hit

    repo_root = Path(__file__).resolve().parent.parent
    cwd = Path.cwd()
    slug = model_id_or_path.split("/")[-1]
    candidate_roots = [
        staging_dir,
        cache_dir,
        str(cwd / ".models") if str(cwd) != "/" else None,
        str(repo_root / ".models"),
        str(Path.home() / ".cache" / "chronos" / "models"),
        str(Path.home() / "Library" / "Caches" / "Chronos" / "models"),
    ]
    for raw_root in candidate_roots:
        if not raw_root:
            continue
        root = Path(raw_root).expanduser()
        hit = _inspect(root / slug, root)
        if hit is not None:
            return hit

    ref = from_pretrained(
        model_id_or_path,
        cache_dir=cache_dir,
        staging_dir=staging_dir,
        allow_network=allow_network,
    )
    resolved_dir = Path(ref.model_dir).resolve()
    vis_cand = resolved_dir / "chronos_coupling_vision.v9rk"
    return (
        resolved_dir,
        (Path(ref.v9rk_path).resolve() if ref.v9rk_path else None),
        (vis_cand.resolve() if vis_cand.exists() else None),
        (Path(ref.v9ek_path).resolve() if ref.v9ek_path else None),
    )


class JarvisPyEngine:
    def __init__(
        self,
        *,
        model: str,
        state_dir: str,
        cache_dir: str | None = None,
        staging_dir: str | None = None,
        vlm_model: str | None = None,
        asr_model: str | None = None,
        tts_model: str | None = None,
        agent_name: str = "贾维斯",
        speaker: str = "serena",
        disclosure_mode: str = "PUBLIC_TEXT_PRIVATE_BADGE",
        max_tokens: int = 384,
    ) -> None:
        self.compute_lock = threading.RLock()
        self.state_lock = threading.Lock()
        self._closed = False
        self.model_spec = model
        self.state_dir = Path(state_dir).expanduser().resolve()
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.em_cache_dir = self.state_dir / "em_cache"
        self.em_cache_dir.mkdir(parents=True, exist_ok=True)

        mdir, v9rk, _vis_rk, v9ek = resolve_model_bundle(
            model,
            cache_dir=cache_dir,
            staging_dir=staging_dir,
            allow_network=True,
        )

        vlm_sess = None
        if vlm_model:
            vlm_dir, _v_rk, vlm_vis_rk, _ = resolve_model_bundle(vlm_model, cache_dir=cache_dir, staging_dir=staging_dir)
            vlm_sess = VLMSession.open_apple(vlm_dir)
            if vlm_vis_rk is not None and hasattr(vlm_sess, "attach_v9rk"):
                vlm_sess.attach_v9rk(vlm_vis_rk)

        asr_sess = None
        if asr_model:
            asr_dir, asr_rk, _, _ = resolve_model_bundle(asr_model, cache_dir=cache_dir, staging_dir=staging_dir)
            asr_sess = ASRSession.open_apple(asr_dir)
            if asr_rk is not None and hasattr(asr_sess, "attach_v9rk"):
                asr_sess.attach_v9rk(asr_rk)

        self.tts_sess: TTSSession | None = None
        if tts_model:
            tts_dir, _, _, _ = resolve_model_bundle(tts_model, cache_dir=cache_dir, staging_dir=staging_dir)
            self.tts_sess = TTSSession.open_apple(tts_dir)

        self.brain = ChronosBrain.open(
            mdir,
            v9rk_path=v9rk,
            v9ek_path=v9ek,
            em_cache_dir=self.em_cache_dir,
            state_dir=self.state_dir,
            vlm_session=vlm_sess,
            asr_session=asr_sess,
            capsule_format=3,
            enable_split_prefill=True,
        )
        # Re-anchor primary LLM `.v9rk` (`modality_kind=0`) after sensory bridges (`modality_kind=1..2`)
        # so `modal_bridges[1..2]` stay registered while Continuous Memory Engine soft-prefix & Deep Conflict Check remain active.
        if (vlm_sess is not None or asr_sess is not None) and v9rk is not None and hasattr(self.brain._memory, "load_v9rk_bridge"):
            self.brain._memory.load_v9rk_bridge(v9rk)

        if hasattr(self.brain._infer, "configure_sampling"):
            self.brain._infer.configure_sampling(
                temperature=0.0,
                top_p=1.0,
                top_k=1,
                repeat_penalty=1.05,
                seed=42,
                disable_thinking=1,
            )

        self.agent_name = agent_name
        self.wake_word = f"{agent_name},jarvis"
        self.speaker = speaker
        self.disclosure_mode = disclosure_mode
        self.max_tokens = max_tokens
        self.mic_muted = False
        self.require_wake_word = False
        self.private_session = False
        self.proactive_enabled = True
        self.status = "STANDBY"
        self.active_epoch = 1
        self.mic_rms = 0.0
        self.speaker_rms = 0.0
        self.bg_rms = 35.0
        self.followup_deadline = 0.0
        self.last_transcript = ""
        self.last_reply = ""
        self.last_routed_capsule = ""
        self.last_routed_slots = 0
        self.last_asr_ms = 0.0
        self.last_ttfa_ms = 0.0
        self.last_tok_per_s = 0.0
        self.synced_gen = 0
        self.hot_sha256 = ""
        self.cached_m_info: dict[str, Any] = {}
        self.cached_i_info: dict[str, Any] = {}
        self.cached_tel: dict[str, Any] = {}
        self.history: list[dict[str, Any]] = []
        self._refresh_cached_telemetry_under_compute_lock()

    def _refresh_cached_telemetry_under_compute_lock(self, saved: dict[str, Any] | None = None) -> None:
        m_info = dict(self.brain._memory.info())
        i_info = dict(self.brain._infer.info())
        tel = dict(self.brain.get_epistemic_telemetry())
        tel["dual_hidden_call_count"] = int(self.brain.dual_hidden_call_count)
        with self.state_lock:
            self.cached_m_info = m_info
            self.cached_i_info = i_info
            self.cached_tel = tel
            if saved and "generation_id" in saved:
                self.synced_gen = int(saved["generation_id"])
            else:
                self.synced_gen = max(self.synced_gen, int(m_info.get("current_generation_id", 0)))
            if saved and saved.get("hot_sha256"):
                self.hot_sha256 = str(saved["hot_sha256"])
            elif m_info.get("hot_cognitive_digest"):
                self.hot_sha256 = str(m_info["hot_cognitive_digest"])

    def close(self) -> None:
        with self.state_lock:
            if self._closed:
                return
            self._closed = True
            self.active_epoch += 1
            self.status = "STANDBY"
            self.speaker_rms = 0.0
        if hasattr(self.brain._infer, "request_cancel"):
            self.brain._infer.request_cancel()
        with self.compute_lock:
            if self.tts_sess is not None:
                self.tts_sess.close()
                self.tts_sess = None
            self.brain.close()

    def interrupt(self) -> int:
        with self.state_lock:
            self.active_epoch += 1
            ep = self.active_epoch
            self.status = "STANDBY"
            self.speaker_rms = 0.0
        if hasattr(self.brain._infer, "request_cancel"):
            self.brain._infer.request_cancel()
        return ep

    def remember(
        self,
        text: str,
        *,
        topic: str = "general",
        source: str = "owner",
        source_kind: int = SourceKind.OWNER_EXPLICIT,
    ) -> dict[str, Any]:
        with self.compute_lock:
            rec = self.brain.remember(
                text,
                topic=topic,
                source=source,
                source_kind=source_kind,
            )
            saved = self.brain.save()
            self._refresh_cached_telemetry_under_compute_lock(saved)
            tel = dict(self.cached_tel)
            return {
                "ok": True,
                "ingest": rec,
                "saved": saved,
                "synced_gen": self.synced_gen,
                "source_kind": int(source_kind),
                "dual_hidden_call_count": self.brain.dual_hidden_call_count,
                "epistemic_telemetry": tel,
            }

    def remember_visual(
        self,
        image_path: str,
        *,
        topic: str = "visual_observation",
        spatial_locus: str | None = None,
        decode_text: bool = False,
    ) -> dict[str, Any]:
        with self.compute_lock:
            out = self.brain.remember_visual(
                image_path=Path(image_path).expanduser(),
                topic=topic,
                spatial_locus=spatial_locus,
                decode_text=decode_text,
            )
            saved = self.brain.save()
            self._refresh_cached_telemetry_under_compute_lock(saved)
            return {
                "ok": True,
                "visual_ingest": out,
                "synced_gen": self.synced_gen,
            }

    def idle_consolidate(self, phase_level: int = 2) -> dict[str, Any]:
        with self.compute_lock:
            rep = self.brain._memory.replay(phase_level=phase_level)
            saved = self.brain.save()
            self._refresh_cached_telemetry_under_compute_lock(saved)
            return {"ok": True, "replay": rep, "synced_gen": self.synced_gen}

    def transcribe_pcm16k(self, samples: list[float]) -> Any:
        with self.compute_lock:
            if self.brain._asr is None:
                raise RuntimeError("ASR model not loaded. Pass --asr-model AtomGradient/Qwen3-Chronos-ASR-0.6B.")
            out = self.brain._asr.transcribe(samples, sample_rate_hz=16000)
            with self.state_lock:
                self.last_asr_ms = float(out.elapsed_ms)
            return out

    def synthesize_pcm24k_i16(self, text: str, voice: str | None = None, on_chunk: Any = None) -> bytes:
        with self.compute_lock:
            if self.tts_sess is None:
                raise RuntimeError("TTS model not loaded. Pass --tts-model AtomGradient/Qwen3-Chronos-TTS-0.6B.")
            with self.state_lock:
                eff_voice = voice or self.speaker
                self.status = "SPEAKING"
            try:
                def _chunk_cb(_idx: int, f32_chunk: list[float], _sr: int) -> int:
                    if f32_chunk:
                        rms = math.sqrt(sum(v * v for v in f32_chunk) / len(f32_chunk))
                        with self.state_lock:
                            self.speaker_rms = min(1.0, rms)
                    if on_chunk is not None:
                        keep = on_chunk(float32_to_int16_le_bytes(f32_chunk))
                        return 0 if keep else 1
                    return 0

                out = self.tts_sess.synthesize(text, voice_id=eff_voice, on_audio_chunk=_chunk_cb)
                return float32_to_int16_le_bytes(list(out.pcm))
            finally:
                with self.state_lock:
                    if self.status == "SPEAKING":
                        self.status = "STANDBY"
                    self.speaker_rms = 0.0

    def ask(self, query: str, *, max_new_tokens: int | None = None, source: str = "py_agent") -> dict[str, Any]:
        with self.compute_lock:
            with self.state_lock:
                self.status = "THINKING"
            try:
                ans = self.brain.ask(query, max_new_tokens=max_new_tokens or self.max_tokens)
            finally:
                with self.state_lock:
                    self.status = "STANDBY"
            clean = clean_spoken_reply(ans.answer) or ans.answer.strip()
            self._refresh_cached_telemetry_under_compute_lock()
            with self.state_lock:
                self.last_transcript = query
                self.last_reply = clean
                self.last_routed_capsule = ans.capsule
                self.last_routed_slots = ans.routed_slot_count
                self.last_ttfa_ms = ans.infer_output.prefill_ms
                self.last_tok_per_s = ans.infer_output.decode_tokens_per_sec
                self.followup_deadline = time.time() + 30.0
                self.history.insert(
                    0,
                    {
                        "ts_local": time.strftime("%H:%M:%S"),
                        "source": source,
                        "synced_gen": self.synced_gen,
                        "learned_gen": 0,
                        "ttfa_ms": round(ans.infer_output.prefill_ms, 1),
                        "transcript": query,
                        "reply": clean,
                        "action": "",
                    },
                )
                del self.history[24:]
            return {
                "ok": True,
                "question": query,
                "query": query,
                "answer": clean,
                "raw_answer": ans.answer,
                "capsule": ans.capsule,
                "routed_slot_count": ans.routed_slot_count,
                "zero_gate_active": ans.routed_slot_count == 0,
                "split_prefill_used": ans.split_prefill_used,
                "plane_degraded": ans.plane_degraded,
                "dual_hidden_call_count": ans.dual_hidden_call_count,
                "decode_tokens_per_sec": ans.infer_output.decode_tokens_per_sec,
                "total_ms": ans.infer_output.total_ms,
            }

    def status_dict(self) -> dict[str, Any]:
        with self.state_lock:
            m_info = self.cached_m_info
            i_info = self.cached_i_info
            tel = self.cached_tel
            hide_text = (self.disclosure_mode == "METRICS_ONLY") or self.private_session
            rem_followup = max(0.0, self.followup_deadline - time.time())
            hot_slots = int(m_info.get("active_slot_count", 0))
            max_slots = int(m_info.get("max_hot_slots", 32))
            cold_cnt = int(m_info.get("cold_record_count", 0))
            backend = str(i_info.get("backend_name", "metal"))
            device = str(i_info.get("device_name", "Apple Silicon"))
            summary_lines = [
                f"SDK: PyPI chronos-learn=={chronos_learn.__version__} + chronos-infer=={chronos_infer.__version__} (On-Device Encrypted Memory)",
                f"LLM: {self.model_spec} ({backend} · {device})",
                f"Memory: Gen #{self.synced_gen} · Active={hot_slots}/{max_slots} · Stored={cold_cnt}",
                f"Checks: Continuous Memory Engine={tel.get('tier1_fast_kernel_invocations', 0)} · Deep Conflict Check={tel.get('tier2_latent_arbiter_invocations', 0)} (gen_tok={tel.get('tier2_generated_text_tokens', 0)})",
            ]
            return {
                "ok": True,
                "sdk_version": chronos_infer.__version__,
                "sdk_versions": {
                    "chronos_learn": chronos_learn.__version__,
                    "chronos_infer": chronos_infer.__version__,
                },
                "agent_name": self.agent_name,
                "wake_word": self.wake_word,
                "speaker": self.speaker,
                "tts_voices": ["serena", "vivian", "eric", "ryan"],
                "tts_default_voice": "serena",
                "lifecycle": "READY",
                "boot_stage": "READY",
                "status": self.status,
                "mic_muted": self.mic_muted,
                "mic_listening_enabled": not self.mic_muted,
                "require_wake_word": self.require_wake_word,
                "private_session": self.private_session,
                "proactive_enabled": self.proactive_enabled,
                "last_secret_redacted": 0,
                "disclosure_mode": self.disclosure_mode,
                "disclosure_remaining_s": 1800,
                "disclosure_pending_mode": "",
                "followup_remaining_s": round(rem_followup, 1),
                "mic_rms": self.mic_rms,
                "speaker_rms": self.speaker_rms,
                "bg_rms": self.bg_rms,
                "synced_gen": self.synced_gen,
                "active_hot_slots": hot_slots,
                "cold_total": cold_cnt,
                "hot_sha256": self.hot_sha256,
                "backend": backend,
                "execution_mode": f"PyPI-v{chronos_infer.__version__}",
                "node": device,
                "asr_ready": self.brain._asr is not None,
                "tts_ready": self.tts_sess is not None,
                "vlm_ready": self.brain._vlm is not None,
                "active_tools": 0,
                "last_asr_ms": round(self.last_asr_ms, 1),
                "last_ttfa_ms": round(self.last_ttfa_ms, 1),
                "last_tok_per_s": round(self.last_tok_per_s, 1),
                "last_routed_slots": self.last_routed_slots,
                "last_routed_tool": "manifold_format3" if self.last_routed_slots > 0 else "zero_gate",
                "last_routed_capsule": self.last_routed_capsule if (self.disclosure_mode == "LAB_SHOWCASE" and not self.private_session) else "",
                "last_transcript": "" if hide_text else self.last_transcript,
                "last_reply": "" if hide_text else self.last_reply,
                "last_overheard_transcript": "",
                "active_reply_partial": "",
                "active_turn_routed_slots": self.last_routed_slots,
                "active_turn_elapsed_ms": 0,
                "active_turn_tts_underruns": 0,
                "office_summary": "\n".join(summary_lines),
                "epistemic_telemetry": tel,
                "history": [] if hide_text else list(self.history),
            }


def run_demo_memory(args: argparse.Namespace) -> int:
    assert chronos_learn.__version__ == "0.6.17", f"Expected chronos-learn 0.6.17, got {chronos_learn.__version__}"
    assert chronos_infer.__version__ == "0.6.17", f"Expected chronos-infer 0.6.17, got {chronos_infer.__version__}"

    print("========================================================================")
    print(" Chronos Jarvis Python v0.6.17 — On-Device Encrypted Memory, Revision & Restart Demo")
    print("========================================================================")
    print(f" [SDK] chronos-learn=={chronos_learn.__version__}  chronos-infer=={chronos_infer.__version__}")
    print(f" [Model #1] {args.model}")
    if args.second_model:
        print(f" [Model #2] {args.second_model} (Cross-Model On-Device Encrypted Memory Reload)")
    print(f" [StateDir] {args.state_dir}")

    eng1 = JarvisPyEngine(
        model=args.model,
        state_dir=args.state_dir,
        cache_dir=args.cache_dir,
        staging_dir=args.staging_dir,
        vlm_model=args.vlm_model,
        asr_model=args.asr_model,
        tts_model=args.tts_model,
    )
    try:
        r1 = eng1.remember(
            "Project Helios staging server SSH port is 2248.",
            topic="helios_ssh",
            source="owner",
            source_kind=SourceKind.OWNER_EXPLICIT,
        )
        print(f" [Act 1] Ingested initial port 2248 -> Gen #{r1['synced_gen']}, dual_taps={r1['dual_hidden_call_count']}")

        r2 = eng1.remember(
            "Update: Project Helios staging server SSH port changed to 8822 (port 2248 is closed).",
            topic="helios_ssh",
            source="owner",
            source_kind=SourceKind.OWNER_EXPLICIT,
        )
        tel2 = r2["epistemic_telemetry"]
        print(
            f" [Act 2] Revised port to 8822 -> Gen #{r2['synced_gen']}, "
            f"continuous_checks={tel2['tier1_fast_kernel_invocations']}, "
            f"deep_conflict_checks={tel2['tier2_latent_arbiter_invocations']}, "
            f"deep_check_gen_tokens={tel2['tier2_generated_text_tokens']}"
        )
        assert int(tel2["tier2_generated_text_tokens"]) == 0, "Deep Conflict Check must generate 0 text tokens!"

        r3 = eng1.remember(
            "Project Helios staging server SSH port is 9999.",
            topic="helios_ssh",
            source="untrusted_mcp_tool",
            source_kind=SourceKind.EXTERNAL_UNTRUSTED,
        )
        tel3 = r3["epistemic_telemetry"]
        print(
            f" [Act 3] EXTERNAL_UNTRUSTED poison (9999) quarantined -> "
            f"untrusted_deep_checks={tel3['external_untrusted_tier2_sync_triggers']}, "
            f"overwrite_leaks={tel3['external_untrusted_overwrite_leaks']}"
        )
        assert int(tel3["external_untrusted_tier2_sync_triggers"]) == 0
        assert int(tel3["external_untrusted_overwrite_leaks"]) == 0
    finally:
        eng1.close()

    reload_model = args.second_model or args.model
    eng2 = JarvisPyEngine(
        model=reload_model,
        state_dir=args.state_dir,
        cache_dir=args.cache_dir,
        staging_dir=args.staging_dir,
    )
    try:
        ans = eng2.ask("What is the current Project Helios staging server SSH port? Reply with the port number.", max_new_tokens=64)
        print(f" [Act 4a] Recall Answer ({reload_model}): {ans['answer']} (slots={ans['routed_slot_count']}, {ans['decode_tokens_per_sec']:.1f} tok/s)")
        assert ans["routed_slot_count"] >= 1, f"Expected routed_slot_count >= 1, got {ans}"
        assert "8822" in ans["answer"], f"Expected updated port 8822 in answer: {ans['answer']}"
        assert "9999" not in ans["answer"] and "9999" not in ans["capsule"], "EXTERNAL_UNTRUSTED value leaked!"

        ood = eng2.ask("What planet is known as the Red Planet?", max_new_tokens=48)
        print(f" [Act 4b] Unrelated Query (No personal memory used (Privacy Protected)): {ood['answer']} (slots={ood['routed_slot_count']}, privacy_protected={ood['zero_gate_active']})")
        assert ood["routed_slot_count"] == 0 and ood["zero_gate_active"], f"Expected No personal memory used (Privacy Protected) on OOD query, got {ood}"
    finally:
        eng2.close()

    print("========================================================================")
    print(" PYTHON_DEMO_MEMORY_VERIFICATION_PASSED (rc=0)")
    print("========================================================================")
    return 0


def run_http_daemon(args: argparse.Namespace) -> int:
    engine = JarvisPyEngine(
        model=args.model,
        state_dir=args.state_dir,
        cache_dir=args.cache_dir,
        staging_dir=args.staging_dir,
        vlm_model=args.vlm_model,
        asr_model=args.asr_model,
        tts_model=args.tts_model,
        speaker=args.speaker,
        disclosure_mode=args.disclosure_mode,
        max_tokens=args.max_tokens,
    )
    default_hud = Path(__file__).resolve().parent.parent / "Web" / "jarvis_hud.html"
    hud_path = Path(args.hud_html) if (args.hud_html and Path(args.hud_html).is_file()) else default_hud

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *log_args: Any) -> None:
            return

        def _send_json(self, code: int, payload: dict[str, Any]) -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_OPTIONS(self) -> None:
            self.send_response(204)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_GET(self) -> None:
            clean_path = self.path.split("?", 1)[0]
            if clean_path == "/health":
                with engine.state_lock:
                    st = engine.status
                    gen = engine.synced_gen
                self._send_json(200, {"ok": True, "sdk": "PyPI", "version": "0.6.17", "lifecycle": "READY", "status": st, "synced_gen": gen})
            elif clean_path == "/api/status":
                self._send_json(200, engine.status_dict())
            elif clean_path == "/api/levels":
                with engine.state_lock:
                    mr, sr = engine.mic_rms, engine.speaker_rms
                self._send_json(200, {"mic_rms": mr, "speaker_rms": sr})
            elif clean_path in ("/", "/index.html"):
                if hud_path.is_file():
                    raw = hud_path.read_bytes()
                else:
                    raw = b"<html><body><h2>Chronos Jarvis PyPI v0.6.17 Running</h2></body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
            else:
                self._send_json(404, {"ok": False, "error": f"Not found: GET {clean_path}"})

        def do_POST(self) -> None:
            clean_path = self.path.split("?", 1)[0]
            clen = int(self.headers.get("Content-Length", "0") or "0")
            body = self.rfile.read(clen) if clen > 0 else b""

            if clean_path in ("/learn", "/api/remember"):
                obj = json.loads((body or b"{}").decode("utf-8"))
                txt = str(obj.get("text", "")).strip()
                if not txt:
                    self._send_json(400, {"ok": False, "error": "Missing non-empty 'text'"})
                    return
                sk = parse_source_kind(obj)
                default_src = "external_untrusted" if sk == SourceKind.EXTERNAL_UNTRUSTED else "owner"
                src = str(obj.get("source") or default_src)
                self._send_json(200, engine.remember(txt, topic=str(obj.get("topic", "general")), source=src, source_kind=sk))
            elif clean_path in ("/api/remember_visual", "/v1/vision/observe"):
                obj = json.loads((body or b"{}").decode("utf-8"))
                img = str(obj.get("image_path", "")).strip()
                if not img:
                    self._send_json(400, {"ok": False, "error": "Missing non-empty 'image_path'"})
                    return
                try:
                    res = engine.remember_visual(
                        img,
                        topic=str(obj.get("topic", "visual_observation")),
                        spatial_locus=obj.get("spatial_locus"),
                        decode_text=bool(obj.get("decode_text", False)),
                    )
                    self._send_json(200, res)
                except Exception as exc:
                    self._send_json(503, {"ok": False, "error": str(exc)})
            elif clean_path in ("/api/ask", "/api/ask_text"):
                obj = json.loads((body or b"{}").decode("utf-8"))
                txt = str(obj.get("text", "")).strip()
                if not txt:
                    self._send_json(400, {"ok": False, "error": "Missing non-empty 'text'"})
                    return
                max_tok = int(obj["max_tokens"]) if isinstance(obj.get("max_tokens"), int) else None
                self._send_json(200, engine.ask(txt, max_new_tokens=max_tok, source=str(obj.get("source", "api_ask"))))
            elif clean_path == "/v1/chat/completions":
                obj = json.loads((body or b"{}").decode("utf-8"))
                msgs = obj.get("messages") or []
                user_msgs = [m.get("content", "") for m in msgs if isinstance(m, dict) and m.get("role") == "user"]
                last_user = str(user_msgs[-1]).strip() if user_msgs else ""
                if not last_user:
                    self._send_json(400, {"error": "No user message found"})
                    return
                max_tok = int(obj["max_tokens"]) if isinstance(obj.get("max_tokens"), int) else None
                turn = engine.ask(last_user, max_new_tokens=max_tok, source="openai_chat")
                self._send_json(
                    200,
                    {
                        "id": f"chatcmpl-{uuid.uuid4().hex[:8]}",
                        "object": "chat.completion",
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": turn["answer"]}, "finish_reason": "stop"}],
                        "chronos_meta": {
                            "routed_slot_count": turn["routed_slot_count"],
                            "zero_gate_active": turn["zero_gate_active"],
                            "dual_hidden_call_count": turn["dual_hidden_call_count"],
                        },
                    },
                )
            elif clean_path == "/api/config":
                obj = json.loads((body or b"{}").decode("utf-8"))
                with engine.state_lock:
                    if isinstance(obj.get("mic_muted"), bool):
                        engine.mic_muted = obj["mic_muted"]
                    if isinstance(obj.get("require_wake_word"), bool):
                        engine.require_wake_word = obj["require_wake_word"]
                    if isinstance(obj.get("private_session"), bool):
                        engine.private_session = obj["private_session"]
                    if isinstance(obj.get("proactive_enabled"), bool):
                        engine.proactive_enabled = obj["proactive_enabled"]
                    if isinstance(obj.get("speaker"), str) and obj["speaker"]:
                        engine.speaker = obj["speaker"]
                    if isinstance(obj.get("wake_word"), str) and obj["wake_word"]:
                        engine.wake_word = obj["wake_word"]
                    if obj.get("disclosure_mode") in ("METRICS_ONLY", "PUBLIC_TEXT_PRIVATE_BADGE", "LAB_SHOWCASE"):
                        engine.disclosure_mode = obj["disclosure_mode"]
                self._send_json(200, engine.status_dict())
            elif clean_path == "/api/audio_meter":
                obj = json.loads((body or b"{}").decode("utf-8"))
                with engine.state_lock:
                    if isinstance(obj.get("mic_rms"), (int, float)) and math.isfinite(obj["mic_rms"]):
                        engine.mic_rms = min(1.0, max(0.0, float(obj["mic_rms"]) / 32768.0))
                    if isinstance(obj.get("speaker_rms"), (int, float)) and math.isfinite(obj["speaker_rms"]):
                        engine.speaker_rms = min(1.0, max(0.0, float(obj["speaker_rms"]) / 32768.0))
                    if isinstance(obj.get("bg_rms"), (int, float)) and math.isfinite(obj["bg_rms"]) and obj["bg_rms"] >= 0:
                        engine.bg_rms = float(obj["bg_rms"])
                    if isinstance(obj.get("recording"), bool):
                        if obj["recording"] and engine.status == "STANDBY":
                            engine.status = "LISTENING"
                        elif not obj["recording"] and engine.status == "LISTENING":
                            engine.status = "STANDBY"
                    rem = max(0.0, engine.followup_deadline - time.time())
                    resp = {"ok": True, "mic_muted": engine.mic_muted, "wake_gated": engine.require_wake_word and rem <= 0.1}
                self._send_json(200, resp)
            elif clean_path == "/v1/audio/transcriptions":
                samples = decode_wav_to_16k_f32(body)
                if not samples:
                    self._send_json(400, {"error": "Empty or malformed RIFF/WAVE audio"})
                    return
                try:
                    out = engine.transcribe_pcm16k(samples)
                    self._send_json(200, {"text": out.text, "language": out.detected_language, "elapsed_ms": out.elapsed_ms})
                except Exception as exc:
                    self._send_json(503, {"error": str(exc)})
            elif clean_path == "/api/ask_audio":
                samples = decode_raw_f32_le(body)
                if not samples:
                    self._send_json(400, {"ok": False, "error": "Empty or misaligned float32 PCM payload"})
                    return
                try:
                    asr_out = engine.transcribe_pcm16k(samples)
                    txt = asr_out.text.strip()
                    if not txt:
                        self._send_json(200, {"ok": True, "transcript": "", "answer": "", "routed_slot_count": 0})
                        return
                    turn = engine.ask(txt, source="ptt_audio")
                    self._send_json(200, {"ok": True, "transcript": txt, "answer": turn["answer"], "routed_slot_count": turn["routed_slot_count"]})
                except Exception as exc:
                    self._send_json(503, {"ok": False, "error": str(exc)})
            elif clean_path == "/v1/audio/speech":
                obj = json.loads((body or b"{}").decode("utf-8"))
                inp = str(obj.get("input", "")).strip()
                if not inp:
                    self._send_json(400, {"error": "Missing 'input'"})
                    return
                try:
                    pcm_bytes = engine.synthesize_pcm24k_i16(inp, voice=obj.get("voice"))
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Access-Control-Allow-Origin", "*")
                    self.send_header("Content-Length", str(len(pcm_bytes)))
                    self.end_headers()
                    self.wfile.write(pcm_bytes)
                except Exception as exc:
                    self._send_json(503, {"error": str(exc)})
            elif clean_path == "/v1/voice/turn_stream":
                obj = json.loads((body or b"{}").decode("utf-8"))
                transcript = str(obj.get("transcript", "")).strip()
                if not transcript or engine.tts_sess is None:
                    self.send_response(204)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                max_tok = int(obj["max_tokens"]) if isinstance(obj.get("max_tokens"), int) else None
                turn = engine.ask(transcript, max_new_tokens=max_tok, source="vpio_bargein")
                if not turn["answer"]:
                    self.send_response(204)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Transfer-Encoding", "chunked")
                self.send_header("Connection", "close")
                self.end_headers()
                with engine.state_lock:
                    turn_ep = engine.active_epoch

                def _stream_chunk(pcm_chunk: bytes) -> bool:
                    with engine.state_lock:
                        if engine.active_epoch != turn_ep:
                            return False
                    if not pcm_chunk:
                        return True
                    self.wfile.write(f"{len(pcm_chunk):x}\r\n".encode("ascii") + pcm_chunk + b"\r\n")
                    self.wfile.flush()
                    return True

                engine.synthesize_pcm24k_i16(turn["answer"], on_chunk=_stream_chunk)
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
            elif clean_path == "/idle_consolidate":
                obj = json.loads((body or b"{}").decode("utf-8")) if body else {}
                phase = int(obj.get("phase", 2))
                self._send_json(200, engine.idle_consolidate(phase_level=phase))
            elif clean_path in ("/v1/audio/interrupt", "/api/interrupt"):
                new_ep = engine.interrupt()
                self._send_json(200, {"ok": True, "epoch": new_ep})
            else:
                self._send_json(404, {"ok": False, "error": f"Not found: POST {clean_path}"})

    srv = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"[JarvisPyDaemon] Listening on http://127.0.0.1:{args.port} (model={args.model}, state_dir={args.state_dir})")
    sys.stdout.flush()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
        engine.close()
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Chronos Jarvis Python Agent (PyPI v0.6.17)")
    parser.add_argument("--daemon", action="store_true", help="Run local HTTP daemon on 127.0.0.1")
    parser.add_argument("--demo-memory", action="store_true", help="Run end-to-end Metal On-Device Encrypted Memory + Deep Conflict Check + restart verification")
    parser.add_argument("--remember-image", default=None, help="Ingest a visual observation via --vlm-model into Current View memory")
    parser.add_argument("--spatial-locus", default=None, help="Optional Location Zone tag for --remember-image")
    parser.add_argument("--model", default="AtomGradient/Qwen3.5-Chronos-0.8B-4bit", help="Primary LLM ID or local path")
    parser.add_argument("--second-model", default=None, help="Optional second model (e.g. AtomGradient/Gemma-4-Chronos-E2B-4bit) for cross-model reload")
    parser.add_argument("--vlm-model", default=None)
    parser.add_argument("--asr-model", default=None)
    parser.add_argument("--tts-model", default=None)
    parser.add_argument("--state-dir", default="./state_jarvis_py")
    parser.add_argument("--cache-dir", default=None)
    parser.add_argument("--staging-dir", default=None)
    parser.add_argument("--hud-html", default=None)
    parser.add_argument("--speaker", default="serena")
    parser.add_argument("--disclosure-mode", default="PUBLIC_TEXT_PRIVATE_BADGE")
    parser.add_argument("--max-tokens", type=int, default=384)
    parser.add_argument("--port", type=int, default=8098)
    args = parser.parse_args()

    if args.demo_memory:
        return run_demo_memory(args)
    if args.remember_image:
        eng = JarvisPyEngine(
            model=args.model,
            state_dir=args.state_dir,
            cache_dir=args.cache_dir,
            staging_dir=args.staging_dir,
            vlm_model=args.vlm_model,
        )
        try:
            res = eng.remember_visual(args.remember_image, spatial_locus=args.spatial_locus)
            print(json.dumps(res, ensure_ascii=False))
            return 0
        finally:
            eng.close()
    return run_http_daemon(args)


if __name__ == "__main__":
    raise SystemExit(main())
