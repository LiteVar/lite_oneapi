"""Serve Stable Audio 3 Small-Music locally for the Lite One API adapter."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
import logging
from threading import Lock
import wave


MODEL_NAME = "small-music"
MAX_REQUEST_BYTES = 32 * 1024
MAX_SEED = 9007199254740991


def generation_parameters(body):
    allowed = {"model", "prompt", "duration", "seed", "instrumental"}
    if not isinstance(body, dict) or body.keys() - allowed:
        raise ValueError("Invalid request fields.")
    if body.get("model") != MODEL_NAME:
        raise ValueError("This server runs the small-music model.")

    prompt = body.get("prompt")
    duration = body.get("duration", 30)
    seed = body.get("seed", -1)
    instrumental = body.get("instrumental", False)
    if not isinstance(prompt, str) or not prompt.strip() or len(prompt) > 4000:
        raise ValueError("prompt must contain 1–4000 characters.")
    if type(duration) not in (int, float) or not 1 <= duration <= 120:
        raise ValueError("duration must be between 1 and 120 seconds.")
    if type(seed) is not int or not -1 <= seed <= MAX_SEED:
        raise ValueError("seed is outside the supported range.")
    if not isinstance(instrumental, bool):
        raise ValueError("instrumental must be boolean.")
    if instrumental:
        prompt = f"{prompt}\nInstrumental only, no vocals."
    return {"prompt": prompt, "duration": duration, "seed": seed}


def to_wav(audio, sample_rate):
    channels, frames = audio.shape
    samples = audio.detach().cpu().numpy().clip(-1, 1)
    pcm = (samples.T * 32767).round().astype("<i2").tobytes()
    output = BytesIO()
    with wave.open(output, "wb") as wav:
        wav.setnchannels(channels)
        wav.setsampwidth(2)
        wav.setframerate(sample_rate)
        wav.writeframes(pcm)
    return output.getbuffer(), channels, frames / sample_rate


def handler_for(model):
    inference = Lock()
    sample_rate = model.model.sample_rate

    class MusicHandler(BaseHTTPRequestHandler):
        timeout = 30

        def do_POST(self):
            if self.path != "/generate":
                self.send_error(404)
                return
            if self.headers.get_content_type() != "application/json":
                self.send_error(415)
                return
            try:
                length = int(self.headers.get("Content-Length", ""))
                if length < 1:
                    raise ValueError("Request body is required.")
                if length > MAX_REQUEST_BYTES:
                    self.send_error(413)
                    return
                parameters = generation_parameters(json.loads(self.rfile.read(length)))
            except ValueError:
                self.send_error(400, "Invalid generation request")
                return
            if not inference.acquire(blocking=False):
                self.send_error(429, "The local model is generating another track")
                return
            try:
                audio = model.generate(
                    **parameters, sample_size=model.model_config["sample_size"]
                )[0]
                wav, channels, duration = to_wav(audio, sample_rate)
            except Exception:
                logging.exception("Stable Audio 3 generation failed")
                self.send_error(500, "Music generation failed")
                return
            finally:
                inference.release()
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(wav)))
            self.send_header("X-Audio-Sample-Rate", str(sample_rate))
            self.send_header("X-Audio-Channels", str(channels))
            self.send_header("X-Audio-Duration", str(duration))
            self.end_headers()
            self.wfile.write(wav)

    return MusicHandler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8002)
    parser.add_argument("--device", choices=["cpu", "mps", "cuda"])
    args = parser.parse_args()

    from stable_audio_3 import StableAudioModel

    model = StableAudioModel.from_pretrained(
        MODEL_NAME, device=args.device, model_half=args.device not in ("cpu", "mps")
    )
    with ThreadingHTTPServer((args.host, args.port), handler_for(model)) as server:
        print(f"Stable Audio 3 Small-Music listening on {args.host}:{args.port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
