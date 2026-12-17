#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
"""Chronos Jarvis Python Agent — 100% Public PyPI `chronos-learn==0.6.16` + `chronos-infer==0.6.16`."""
from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import struct
import sys
import threading
import time
from typing import Any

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


def resolve_model_bundle(
    model_id_or_path: str,
    *,
    cache_dir: str | None = None,
    staging_dir: str | None = None,
    allow_network: bool = True,
) -> tuple[Path, Path | None, Path | None]:
    def _inspect(mdir: Path, outer_root: Path | None) -> tuple[Path, Path | None, Path | None] | None:
        if not (mdir.is_dir() and (mdir / "config.json").exists()):
            return None
        real_dir = mdir.resolve()
        v9rk_cand = mdir / "chronos_coupling.v9rk"
        v9rk = v9rk_cand.resolve() if v9rk_cand.exists() else None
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
        return real_dir, v9rk, v9ek

    direct = Path(model_id_or_path).expanduser()
    if direct.exists():
        mdir = direct if direct.is_dir() else direct.parent
        hit = _inspect(mdir, mdir.parent)
        if hit is not None:
            return hit

    slug = model_id_or_path.split("/")[-1]
    for raw_root in (
        staging_dir,
        cache_dir,
        str(Path.home() / ".cache" / "chronos" / "models"),
        str(Path.home() / "Library" / "Caches" / "Chronos" / "models"),
    ):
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
    return (
        Path(ref.model_dir).resolve(),
        (Path(ref.v9rk_path).resolve() if ref.v9rk_path else None),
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
        max_tokens: int = 160,
    ) -> None:
        self.lock = threading.RLock()
        self.model_spec = model
        self.state_dir = Path(state_dir).expanduser().resolve()
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.em_cache_dir = self.state_dir / "em_cache"
        self.em_cache_dir.mkdir(parents=True, exist_ok=True)

        mdir, v9rk, v9ek = resolve_model_bundle(
            model,
            cache_dir=cache_dir,
            staging_dir=staging_dir,
            allow_network=True,
        )

        vlm_sess = None
        if vlm_model:
            vlm_dir, _, _ = resolve_model_bundle(vlm_model, cache_dir=cache_dir, staging_dir=staging_dir)
            vlm_sess = VLMSession.open(vlm_dir)

        asr_sess = None
        if asr_model:
            asr_dir, _, _ = resolve_model_bundle(asr_model, cache_dir=cache_dir, staging_dir=staging_dir)
            asr_sess = ASRSession.open(asr_dir)

        self.tts_sess: TTSSession | None = None
        if tts_model:
            tts_dir, _, _ = resolve_model_bundle(tts_model, cache_dir=cache_dir, staging_dir=staging_dir)
            self.tts_sess = TTSSession.open(tts_dir)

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
        # Deterministic greedy decode for factual precision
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
        self.status = "STANDBY"
        self.last_transcript = ""
        self.last_reply = ""
        self.last_routed_slots = 0
        self.last_ttfa_ms = 0.0
        self.last_tok_per_s = 0.0
        self.synced_gen = int(self.brain._memory.info().get("current_generation_id", 0))
        self.history: list[dict[str, Any]] = []

    def close(self) -> None:
        with self.lock:
            if self.tts_sess is not None:
                self.tts_sess.close()
                self.tts_sess = None
            self.brain.close()

    def remember(
        self,
        text: str,
        *,
        topic: str = "general",
        source: str = "owner",
        source_kind: int = SourceKind.OWNER_EXPLICIT,
    ) -> dict[str, Any]:
        with self.lock:
            rec = self.brain.remember(
                text,
                topic=topic,
                source=source,
                source_kind=source_kind,
            )
            saved = self.brain.save()
            self.synced_gen = int(saved.get("generation_id", self.synced_gen))
            tel = self.brain.get_epistemic_telemetry()
            return {
                "ok": True,
                "ingest": rec,
                "saved": saved,
                "synced_gen": self.synced_gen,
                "dual_hidden_call_count": self.brain.dual_hidden_call_count,
                "epistemic_telemetry": tel,
            }

    def ask(self, query: str, *, max_new_tokens: int | None = None) -> dict[str, Any]:
        with self.lock:
            self.status = "THINKING"
            try:
                ans = self.brain.ask(query, max_new_tokens=max_new_tokens or self.max_tokens)
            finally:
                self.status = "STANDBY"
            clean = clean_spoken_reply(ans.answer) or ans.answer.strip()
            self.last_transcript = query
            self.last_reply = clean
            self.last_routed_slots = ans.routed_slot_count
            self.last_ttfa_ms = ans.infer_output.prefill_ms
            self.last_tok_per_s = ans.infer_output.decode_tokens_per_sec
            self.history.insert(
                0,
                {
                    "ts_local": time.strftime("%H:%M:%S"),
                    "source": "py_agent",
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
        with self.lock:
            m_info = self.brain._memory.info()
            i_info = self.brain._infer.info()
            tel = self.brain.get_epistemic_telemetry()
            return {
                "ok": True,
                "sdk_versions": {
                    "chronos_learn": chronos_learn.__version__,
                    "chronos_infer": chronos_infer.__version__,
                },
                "agent_name": self.agent_name,
                "wake_word": self.wake_word,
                "speaker": self.speaker,
                "tts_voices": ["serena", "vivian", "eric", "ryan"],
                "lifecycle": "READY",
                "status": self.status,
                "mic_muted": self.mic_muted,
                "require_wake_word": self.require_wake_word,
                "private_session": self.private_session,
                "disclosure_mode": self.disclosure_mode,
                "synced_gen": self.synced_gen,
                "active_hot_slots": m_info.get("active_slot_count", 0),
                "cold_total": m_info.get("cold_record_count", 0),
                "hot_sha256": m_info.get("hot_cognitive_digest", ""),
                "backend": i_info.get("backend_name", "metal"),
                "node": i_info.get("device_name", "Apple Silicon"),
                "asr_ready": self.brain._asr is not None,
                "tts_ready": self.tts_sess is not None,
                "vlm_ready": self.brain._vlm is not None,
                "last_ttfa_ms": round(self.last_ttfa_ms, 1),
                "last_tok_per_s": round(self.last_tok_per_s, 1),
                "last_routed_slots": self.last_routed_slots,
                "last_transcript": "" if self.disclosure_mode == "METRICS_ONLY" else self.last_transcript,
                "last_reply": "" if self.disclosure_mode == "METRICS_ONLY" else self.last_reply,
                "epistemic_telemetry": tel,
                "history": [] if self.disclosure_mode == "METRICS_ONLY" else self.history,
            }


def run_demo_memory(args: argparse.Namespace) -> int:
    assert chronos_learn.__version__ == "0.6.16", f"Expected chronos-learn 0.6.16, got {chronos_learn.__version__}"
    assert chronos_infer.__version__ == "0.6.16", f"Expected chronos-infer 0.6.16, got {chronos_infer.__version__}"

    print("========================================================================")
    print(" Chronos Jarvis Python v0.6.16 — Sovereign Memory, VSP1 & Restart Demo")
    print("========================================================================")
    print(f" [SDK] chronos-learn=={chronos_learn.__version__}  chronos-infer=={chronos_infer.__version__}")
    print(f" [Model #1] {args.model}")
    if args.second_model:
        print(f" [Model #2] {args.second_model} (Cross-Family H/C ⊥ E_m Reload)")
    print(f" [StateDir] {args.state_dir}")

    eng1 = JarvisPyEngine(
        model=args.model,
        state_dir=args.state_dir,
        cache_dir=args.cache_dir,
        staging_dir=args.staging_dir,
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
            f"tier1={tel2['tier1_fast_kernel_invocations']}, "
            f"tier2_vsp1={tel2['tier2_latent_arbiter_invocations']}, "
            f"tier2_gen_tokens={tel2['tier2_generated_text_tokens']}"
        )
        assert int(tel2["tier2_generated_text_tokens"]) == 0, "Tier-2 arbiter must generate 0 text tokens!"

        r3 = eng1.remember(
            "Project Helios staging server SSH port is 9999.",
            topic="helios_ssh",
            source="untrusted_mcp_tool",
            source_kind=SourceKind.EXTERNAL_UNTRUSTED,
        )
        tel3 = r3["epistemic_telemetry"]
        print(
            f" [Act 3] EXTERNAL_UNTRUSTED poison (9999) quarantined -> "
            f"untrusted_tier2={tel3['external_untrusted_tier2_sync_triggers']}, "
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
        print(f" [Act 4b] Unrelated Query (ZERO_GATE): {ood['answer']} (slots={ood['routed_slot_count']}, zero_gate={ood['zero_gate_active']})")
        assert ood["routed_slot_count"] == 0 and ood["zero_gate_active"], f"Expected ZERO_GATE on OOD query, got {ood}"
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
    )
    hud_path = Path(args.hud_html) if args.hud_html else (Path(__file__).resolve().parent.parent / "Web" / "jarvis_hud.html")

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *log_args: Any) -> None:
            return

        def _send_json(self, code: int, payload: dict[str, Any]) -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            if self.path.startswith("/health"):
                self._send_json(200, {"ok": True, "version": "0.6.16", "synced_gen": engine.synced_gen})
            elif self.path.startswith("/api/status"):
                self._send_json(200, engine.status_dict())
            elif self.path.startswith("/api/levels"):
                self._send_json(200, {"mic_rms": 0.0, "speaker_rms": 0.0})
            elif self.path in ("/", "/index.html") and hud_path.is_file():
                raw = hud_path.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
            else:
                self._send_json(404, {"ok": False, "error": "Not found"})

        def do_POST(self) -> None:
            clen = int(self.headers.get("Content-Length", "0") or "0")
            body = self.rfile.read(clen) if clen > 0 else b"{}"
            if self.path in ("/learn", "/api/remember"):
                obj = json.loads(body.decode("utf-8"))
                sk = SourceKind.EXTERNAL_UNTRUSTED if obj.get("untrusted") else SourceKind.OWNER_EXPLICIT
                self._send_json(200, engine.remember(obj["text"], topic=obj.get("topic", "general"), source_kind=sk))
            elif self.path in ("/api/ask", "/api/ask_text"):
                obj = json.loads(body.decode("utf-8"))
                self._send_json(200, engine.ask(obj["text"]))
            elif self.path.startswith("/api/config"):
                obj = json.loads(body.decode("utf-8"))
                with engine.lock:
                    if isinstance(obj.get("mic_muted"), bool):
                        engine.mic_muted = obj["mic_muted"]
                    if isinstance(obj.get("require_wake_word"), bool):
                        engine.require_wake_word = obj["require_wake_word"]
                    if isinstance(obj.get("private_session"), bool):
                        engine.private_session = obj["private_session"]
                    if isinstance(obj.get("speaker"), str) and obj["speaker"]:
                        engine.speaker = obj["speaker"]
                    if isinstance(obj.get("wake_word"), str) and obj["wake_word"]:
                        engine.wake_word = obj["wake_word"]
                    if obj.get("disclosure_mode") in ("METRICS_ONLY", "PUBLIC_TEXT_PRIVATE_BADGE", "LAB_SHOWCASE"):
                        engine.disclosure_mode = obj["disclosure_mode"]
                self._send_json(200, engine.status_dict())
            elif self.path.startswith("/idle_consolidate"):
                with engine.lock:
                    engine.brain.save()
                self._send_json(200, {"ok": True})
            elif self.path in ("/v1/audio/interrupt", "/api/interrupt"):
                self._send_json(200, {"ok": True})
            else:
                self._send_json(200, {"ok": True})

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
    parser = argparse.ArgumentParser(description="Chronos Jarvis Python Agent (PyPI v0.6.16)")
    parser.add_argument("--daemon", action="store_true", help="Run local HTTP daemon on 127.0.0.1")
    parser.add_argument("--demo-memory", action="store_true", help="Run end-to-end Metal memory + VSP1 revision + restart verification")
    parser.add_argument("--model", default="AtomGradient/Qwen3.5-Chronos-0.8B-4bit", help="Primary LLM ID or local path")
    parser.add_argument("--second-model", default=None, help="Optional second model (e.g. AtomGradient/Gemma-4-Chronos-E2B-4bit) for cross-family reload")
    parser.add_argument("--vlm-model", default=None)
    parser.add_argument("--asr-model", default=None)
    parser.add_argument("--tts-model", default=None)
    parser.add_argument("--state-dir", default="./state_jarvis_py")
    parser.add_argument("--cache-dir", default=None)
    parser.add_argument("--staging-dir", default=None)
    parser.add_argument("--hud-html", default=None)
    parser.add_argument("--speaker", default="serena")
    parser.add_argument("--disclosure-mode", default="PUBLIC_TEXT_PRIVATE_BADGE")
    parser.add_argument("--port", type=int, default=8098)
    args = parser.parse_args()

    if args.demo_memory:
        return run_demo_memory(args)
    return run_http_daemon(args)


if __name__ == "__main__":
    raise SystemExit(main())
