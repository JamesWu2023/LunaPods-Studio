"""Local Qwen audio inference. This process only listens on Windows loopback."""
import argparse
import base64
import hmac
import io
import json
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock

import numpy as np
import torch
from qwen_asr import Qwen3ASRModel
from qwen_tts import Qwen3TTSModel
from speech_vad import trim_trailing


CONTEXT = "Luna Ultra photography: camera, exposure compensation, EV, ISO, autofocus, shot, blur, bokeh, gimbal, AirPods, 画面, 曝光, 曝光补偿, 虚化, 对焦, 运镜, 云台。"


class Speech:
    def __init__(self, root: Path, accelerated: bool, vad: str = "off"):
        self.vad = vad
        self.silero = None
        if vad == "silero":
            try:
                from silero_vad import get_speech_timestamps, load_silero_vad
                self.silero = (load_silero_vad(onnx=True), get_speech_timestamps)
            except (ImportError, OSError, RuntimeError):
                print("Silero unavailable, using adaptive VAD", flush=True)
        if not torch.cuda.is_available():
            raise RuntimeError("A CUDA device is required for interactive local speech")
        options = dict(device_map="cuda:0", dtype=torch.bfloat16, attn_implementation="sdpa", local_files_only=True)
        self.asr = Qwen3ASRModel.from_pretrained(str(root / "Qwen3-ASR-0.6B"), max_new_tokens=192, **options)
        tts_path = str(root / "Qwen3-TTS-12Hz-0.6B-CustomVoice")
        if accelerated:
            from faster_qwen3_tts import FasterQwen3TTS
            self.tts = FasterQwen3TTS.from_pretrained(tts_path, max_seq_len=512)
        else:
            self.tts = Qwen3TTSModel.from_pretrained(tts_path, **options)
        self.asr_lock = Lock()
        self.tts_lock = Lock()
        if accelerated:
            self.speak("Camera ready.", "en")
            self.speak("相机已就绪。", "zh")

    def transcribe(self, pcm: bytes) -> str:
        if not 3200 <= len(pcm) <= 576000 or len(pcm) % 2:
            raise ValueError("invalid PCM length")
        samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
        with self.asr_lock, torch.inference_mode():
            if self.vad != "off":
                end = None
                if self.silero:
                    model, timestamps = self.silero
                    try:
                        spans = timestamps(torch.from_numpy(samples), model, sampling_rate=16000)
                    except (ValueError, RuntimeError):
                        spans = None
                    if spans:
                        end = spans[-1]["end"]
                samples = trim_trailing(samples, end)
            turn = self.asr.transcribe(audio=(samples, 16000), context=CONTEXT)[0]
        return turn.text.strip()[:320]

    def speak(self, text: str, language: str) -> bytes:
        if not isinstance(text, str) or not text.strip() or len(text) > 180 or language not in ("en", "zh"):
            raise ValueError("invalid speech request")
        # Use native voices with softer delivery for short camera confirmations.
        voice = "Serena" if language == "zh" else "Aiden"
        with self.tts_lock, torch.inference_mode():
            audio, sample_rate = self.tts.generate_custom_voice(
                text=text, language="Chinese" if language == "zh" else "English", speaker=voice,
                do_sample=False, max_new_tokens=220,
            )
        pcm = (np.clip(audio[0], -1, 1) * 32767).astype("<i2")
        result = io.BytesIO()
        with wave.open(result, "wb") as stream:
            stream.setparams((1, 2, sample_rate, len(pcm), "NONE", "not compressed"))
            stream.writeframes(pcm.tobytes())
        return result.getvalue()


def listen(speech: Speech, token: str):
    class Handler(BaseHTTPRequestHandler):
        def setup(self):
            super().setup()
            self.connection.settimeout(5)

        def log_message(self, *_):
            pass

        def send_json(self, status, payload):
            body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            try:
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError):
                pass

        def authorized(self):
            return hmac.compare_digest(self.headers.get("Authorization", "").encode("utf-8"), b"Bearer " + token.encode("utf-8"))

        def do_GET(self):
            if not self.authorized():
                self.send_json(401, {"error": "pairing_required"})
            elif self.path == "/v1/speech/status":
                self.send_json(200, {"ready": True})
            else:
                self.send_json(404, {"error": "unknown_route"})

        def do_POST(self):
            if not self.authorized():
                self.send_json(401, {"error": "pairing_required"})
                return
            if self.path not in ("/v1/speech/transcribe", "/v1/speech/speak"):
                self.send_json(404, {"error": "unknown_route"})
                return
            try:
                length = int(self.headers.get("Content-Length", "-1"))
                if not 2 <= length <= (780000 if self.path.endswith("transcribe") else 2000):
                    raise ValueError("invalid payload")
                body = json.loads(self.rfile.read(length))
                if self.path.endswith("transcribe") and set(body) == {"pcm16"}:
                    text = speech.transcribe(base64.b64decode(body["pcm16"], validate=True))
                    self.send_json(200, {"text": text})
                elif self.path.endswith("speak") and set(body) == {"text", "language"}:
                    wav = speech.speak(body["text"], body["language"])
                    self.send_json(200, {"wav": base64.b64encode(wav).decode("ascii")})
                else:
                    raise ValueError("invalid request")
            except (ValueError, TypeError, TimeoutError):
                self.send_json(400, {"error": "invalid_speech_input"})
            except Exception:
                self.send_json(503, {"error": "speech_inference_failed"})

    with ThreadingHTTPServer(("127.0.0.1", 43156), Handler) as server:
        print("Local Qwen speech ready on Windows loopback", flush=True)
        server.serve_forever()


def smoke(speech: Speech, folder: Path):
    import librosa

    folder.mkdir(parents=True, exist_ok=True)
    for lang, words in (("zh", "虚化手柄外的背景，并调亮画面。"), ("en", "Raise the exposure by one third of a stop.")):
        start = time.perf_counter()
        wav = speech.speak(words, lang)
        tts_ms = round(1000 * (time.perf_counter() - start))
        (folder / (lang + ".wav")).write_bytes(wav)
        samples, sr = librosa.load(io.BytesIO(wav), sr=16000)
        start = time.perf_counter()
        transcript = speech.transcribe((samples * 32767).astype("<i2").tobytes())
        print(json.dumps({"language": lang, "tts_ms": tts_ms, "asr_ms": round(1000 * (time.perf_counter() - start)),
                          "duration_s": round(len(samples) / sr, 2), "transcript": transcript}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("model_dir", type=Path)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--smoke", type=Path)
    modes.add_argument("--token-file", type=Path)
    parser.add_argument("--fast", action="store_true")
    parser.add_argument("--vad", choices=("off", "adaptive", "silero"), default="off")
    args = parser.parse_args()
    engine = Speech(args.model_dir, args.fast, args.vad)
    if args.smoke:
        smoke(engine, args.smoke)
    else:
        token = args.token_file.read_text(encoding="utf-8-sig").strip()
        if not token.startswith("sk-") or len(token) != 67:
            raise RuntimeError("Invalid local speech token file")
        listen(engine, token)
