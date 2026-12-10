#!/usr/bin/env python3
"""J.A.R.V.I.S. local AI worker — Project ALLSEEING perception service for WorldFamilyTree.

Runs entirely on the local machine. No paid/cloud inference.

  * Images / scans / screenshots : OpenCV pre-processing (grayscale, denoise, adaptive threshold,
                                   deskew) + Tesseract OCR with word boxes and layout blocks.
                                   Optional scene description with a local Ollama vision model.
  * PDF                           : embedded text via pypdf; scanned pages rasterised (pdftoppm) + OCR.
  * Audio                         : ffmpeg → 16 kHz mono WAV → faster-whisper | whisper.cpp | PocketSphinx.
  * Video                         : audio transcription + sampled frames OCR'd for captions/credits,
                                    every result timestamped.

Usage:
  python jarvis_worker.py serve [--host 127.0.0.1] [--port 8765] [--token TOKEN]
  python jarvis_worker.py analyze FILE [--kind image|pdf|audio|video|text]
  python jarvis_worker.py health

The worker never identifies people from faces. A vision model, if used, is instructed to describe
scenes and read visible text only.
"""
import argparse, base64, json, os, shutil, subprocess, sys, tempfile, threading, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "0.1.0"
MAX_FILE_BYTES = 2 * 1024 ** 3


def _try(mod):
    try:
        return __import__(mod)
    except Exception:
        return None


cv2 = _try("cv2")
np = _try("numpy")
pytesseract = _try("pytesseract")
pypdf = _try("pypdf")


def which(name):
    return shutil.which(name)


def capabilities():
    whisper_cpp = os.environ.get("WHISPER_CPP") or which("whisper-cli") or which("whisper-cpp") or which("main")
    return {
        "version": VERSION,
        "opencv": cv2 is not None,
        "tesseract": bool(which("tesseract")) and pytesseract is not None,
        "pdf_text": pypdf is not None,
        "pdf_raster": bool(which("pdftoppm")),
        "ffmpeg": bool(which("ffmpeg")),
        "faster_whisper": _try("faster_whisper") is not None,
        "whisper_cpp": bool(whisper_cpp and os.environ.get("WHISPER_MODEL")),
        "pocketsphinx": _try("pocketsphinx") is not None,
        "ollama_vision_model": os.environ.get("WFT_VISION_MODEL"),
    }


# ----------------------------------------------------------------------------------- images / OCR
def preprocess(img):
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY) if len(img.shape) == 3 else img
    h, w = gray.shape[:2]
    if max(h, w) < 1500:  # upscale small scans for OCR
        scale = 1500.0 / max(h, w)
        gray = cv2.resize(gray, None, fx=scale, fy=scale, interpolation=cv2.INTER_CUBIC)
    gray = cv2.fastNlMeansDenoising(gray, None, 10, 7, 21)
    thr = cv2.adaptiveThreshold(gray, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY, 31, 15)
    # deskew using minimum-area rectangle of dark pixels
    coords = np.column_stack(np.where(thr < 128))
    angle = 0.0
    if len(coords) > 50:
        a = cv2.minAreaRect(coords.astype(np.float32))[-1]
        angle = -(90 + a) if a < -45 else -a
        if a > 45:
            angle = 90 - a
        if abs(angle) > 0.3 and abs(angle) < 15:
            (hh, ww) = thr.shape[:2]
            m = cv2.getRotationMatrix2D((ww // 2, hh // 2), angle, 1.0)
            thr = cv2.warpAffine(thr, m, (ww, hh), flags=cv2.INTER_CUBIC, borderMode=cv2.BORDER_REPLICATE)
        else:
            angle = 0.0
    return thr, angle


def ocr_image_array(img):
    if pytesseract is None or not which("tesseract"):
        raise RuntimeError("Tesseract OCR is not installed (install tesseract + pip install pytesseract).")
    proc, angle = preprocess(img) if cv2 is not None else (img, 0.0)
    data = pytesseract.image_to_data(proc, output_type=pytesseract.Output.DICT, config="--psm 3")
    blocks = {}
    words = 0
    confs = []
    for i, word in enumerate(data["text"]):
        if not word.strip():
            continue
        words += 1
        c = float(data["conf"][i])
        if c >= 0:
            confs.append(c)
        key = (data["block_num"][i], data["par_num"][i], data["line_num"][i])
        b = blocks.setdefault(key, {"words": [], "x": data["left"][i], "y": data["top"][i]})
        b["words"].append(word)
    lines = [{"text": " ".join(b["words"]), "x": b["x"], "y": b["y"], "block": k[0]} for k, b in sorted(blocks.items())]
    text = "\n".join(l["text"] for l in lines)
    return {"text": text, "lines": lines, "words": words, "mean_confidence": round(sum(confs) / len(confs), 1) if confs else None, "deskew_degrees": round(angle, 2)}


def analyze_image(path):
    if cv2 is None:
        raise RuntimeError("OpenCV is not installed (pip install opencv-python-headless).")
    img = cv2.imread(path)
    if img is None:
        raise RuntimeError("Unreadable image")
    h, w = img.shape[:2]
    blur = float(cv2.Laplacian(cv2.cvtColor(img, cv2.COLOR_BGR2GRAY), cv2.CV_64F).var())
    ocr = ocr_image_array(img)
    result = {
        "kind": "image",
        "image": {"width": w, "height": h, "sharpness": round(blur, 1), "likely_document": ocr["words"] > 20},
        "ocr_text": ocr["text"],
        "ocr": ocr,
        "segments": [{"text": l["text"]} for l in ocr["lines"]],
    }
    desc = describe_with_vlm(path)
    if desc:
        result["scene_description"] = desc
    return result


def describe_with_vlm(path):
    """Optional local VLM via Ollama (e.g. moondream, llava). Never asked to identify people."""
    model = os.environ.get("WFT_VISION_MODEL")
    if not model:
        return None
    import urllib.request
    with open(path, "rb") as f:
        b64 = base64.b64encode(f.read()).decode()
    body = json.dumps({
        "model": model, "stream": False,
        "prompt": "Describe the scene and transcribe any visible text, captions or diagram labels. Do NOT identify or guess the identity of any person from their appearance; refer to people only by visible captions.",
        "images": [b64],
    }).encode()
    try:
        req = urllib.request.Request(os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434") + "/api/generate", body, {"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=600) as r:
            return json.loads(r.read()).get("response")
    except Exception as e:
        return "vision model unavailable: %s" % e


# ----------------------------------------------------------------------------------- PDF
def analyze_pdf(path):
    if pypdf is None:
        raise RuntimeError("pypdf is not installed (pip install pypdf).")
    reader = pypdf.PdfReader(path)
    segments, pages = [], []
    for i, page in enumerate(reader.pages):
        text = (page.extract_text() or "").strip()
        method = "embedded-text"
        if len(text) < 20 and which("pdftoppm") and cv2 is not None:
            with tempfile.TemporaryDirectory() as td:
                subprocess.run(["pdftoppm", "-r", "200", "-f", str(i + 1), "-l", str(i + 1), "-png", path, os.path.join(td, "p")], check=True, capture_output=True)
                pngs = sorted(os.listdir(td))
                if pngs:
                    text = ocr_image_array(cv2.imread(os.path.join(td, pngs[0])))["text"]
                    method = "ocr"
        pages.append({"page": i + 1, "method": method, "chars": len(text)})
        if text:
            segments.append({"text": text, "page": i + 1})
    full = "\n\n".join(s["text"] for s in segments)
    return {"kind": "pdf", "pages": pages, "ocr_text": full, "segments": segments}


# ----------------------------------------------------------------------------------- audio / video
def to_wav(src, dst):
    if not which("ffmpeg"):
        raise RuntimeError("FFmpeg is not installed.")
    subprocess.run(["ffmpeg", "-nostdin", "-y", "-i", src, "-vn", "-ac", "1", "-ar", "16000", "-f", "wav", dst], check=True, capture_output=True)


def transcribe(wav_path):
    fw = _try("faster_whisper")
    if fw is not None and os.environ.get("WFT_WHISPER_MODEL"):
        model = fw.WhisperModel(os.environ["WFT_WHISPER_MODEL"], device="cpu", compute_type="int8")
        # Decode the 16 kHz mono WAV ourselves (stdlib + numpy) instead of letting faster-whisper use PyAV,
        # whose API changes between releases.
        import wave as _wave
        import numpy as np
        with _wave.open(wav_path, "rb") as wf:
            pcm = np.frombuffer(wf.readframes(wf.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
        segs, info = model.transcribe(pcm, vad_filter=True)
        out = [{"text": s.text.strip(), "start": round(s.start, 2), "end": round(s.end, 2)} for s in segs]
        return "faster-whisper", out
    wcpp = os.environ.get("WHISPER_CPP") or which("whisper-cli") or which("whisper-cpp")
    if wcpp and os.environ.get("WHISPER_MODEL"):
        with tempfile.TemporaryDirectory() as td:
            base = os.path.join(td, "out")
            subprocess.run([wcpp, "-m", os.environ["WHISPER_MODEL"], "-f", wav_path, "-oj", "-of", base], check=True, capture_output=True)
            data = json.load(open(base + ".json", encoding="utf-8"))
            out = [{"text": t["text"].strip(), "start": t["offsets"]["from"] / 1000.0, "end": t["offsets"]["to"] / 1000.0} for t in data.get("transcription", [])]
            return "whisper.cpp", out
    ps = _try("pocketsphinx")
    if ps is not None:
        decoder = ps.Decoder(samprate=16000, loglevel="FATAL")
        with wave.open(wav_path, "rb") as w:
            frames = w.readframes(w.getnframes())
        # Segment on silence with the endpointer so each utterance gets a timestamp.
        out = []
        ep = ps.Endpointer(vad_mode=2, sample_rate=16000)
        frame_bytes = ep.frame_bytes
        started = False
        for i in range(0, len(frames) - frame_bytes + 1, frame_bytes):
            speech = ep.process(frames[i:i + frame_bytes])
            if speech is not None:
                if not started:
                    decoder.start_utt(); started = True
                decoder.process_raw(speech, full_utt=False)
                if not ep.in_speech:
                    decoder.end_utt(); started = False
                    if decoder.hyp() and decoder.hyp().hypstr.strip():
                        out.append({"text": decoder.hyp().hypstr.strip(), "start": round(ep.speech_start, 2), "end": round(ep.speech_end, 2)})
        if started:
            decoder.end_utt()
            if decoder.hyp() and decoder.hyp().hypstr.strip():
                out.append({"text": decoder.hyp().hypstr.strip(), "start": round(ep.speech_start, 2), "end": round(len(frames) / 32000.0, 2)})
        return "pocketsphinx", out
    raise RuntimeError("No speech recognition backend installed (faster-whisper, whisper.cpp or pocketsphinx).")


def analyze_audio(path):
    with tempfile.TemporaryDirectory() as td:
        wav = os.path.join(td, "a.wav")
        to_wav(path, wav)
        backend, segs = transcribe(wav)
    return {"kind": "audio", "asr_backend": backend, "transcript": " ".join(s["text"] for s in segs), "segments": segs}


def analyze_video(path, every_seconds=None):
    every = float(every_seconds or os.environ.get("WFT_FRAME_SECONDS", 10))
    result = {"kind": "video", "segments": [], "frames": []}
    try:
        audio = analyze_audio(path)
        result.update({"asr_backend": audio["asr_backend"], "transcript": audio["transcript"]})
        result["segments"].extend(audio["segments"])
    except subprocess.CalledProcessError:
        result["transcript"] = ""  # no audio track
    if cv2 is not None:
        cap = cv2.VideoCapture(path)
        fps = cap.get(cv2.CAP_PROP_FPS) or 25.0
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
        step = max(1, int(fps * every))
        ocr_lines = []
        for idx in range(0, max(total, 1), step):
            cap.set(cv2.CAP_PROP_POS_FRAMES, idx)
            ok, frame = cap.read()
            if not ok:
                break
            t = round(idx / fps, 2)
            try:
                o = ocr_image_array(frame)
            except RuntimeError:
                break
            result["frames"].append({"t": t, "words": o["words"]})
            if o["text"].strip():
                ocr_lines.append(o["text"])
                result["segments"].append({"text": o["text"], "start": t, "end": t, "source": "on-screen text"})
        cap.release()
        result["ocr_text"] = "\n".join(ocr_lines)
    return result


def analyze(path, kind=None):
    if not os.path.isfile(path):
        raise FileNotFoundError(path)
    if os.path.getsize(path) > MAX_FILE_BYTES:
        raise RuntimeError("File too large")
    ext = os.path.splitext(path)[1].lower()
    kind = kind or ("pdf" if ext == ".pdf" else "audio" if ext in (".wav", ".mp3", ".m4a", ".flac", ".ogg") else
                    "video" if ext in (".mp4", ".mov", ".mkv", ".webm", ".avi") else "text" if ext in (".txt", ".md") else "image")
    t0 = time.time()
    if kind == "text":
        txt = open(path, encoding="utf-8", errors="replace").read()
        r = {"kind": "text", "ocr_text": txt, "segments": [{"text": txt}]}
    elif kind == "pdf":
        r = analyze_pdf(path)
    elif kind == "audio":
        r = analyze_audio(path)
    elif kind == "video":
        r = analyze_video(path)
    else:
        r = analyze_image(path)
    r["seconds"] = round(time.time() - t0, 3)
    return r


# ----------------------------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    token = None
    lock = threading.Semaphore(int(os.environ.get("WFT_WORKER_CONCURRENCY", "1")))

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _auth(self):
        if not self.token:
            return True
        return self.headers.get("Authorization", "") == "Bearer " + self.token

    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path == "/health":
            return self._send(200, {"status": "ok", **capabilities()})
        self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self._auth():
            return self._send(401, {"error": "unauthorized"})
        length = int(self.headers.get("Content-Length", "0"))
        if length > 1_000_000:
            return self._send(413, {"error": "request too large"})
        try:
            req = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self._send(400, {"error": "bad json"})
        if self.path == "/analyze":
            with self.lock:
                try:
                    return self._send(200, analyze(req["path"], req.get("kind")))
                except Exception as e:
                    return self._send(500, {"error": "%s: %s" % (type(e).__name__, e)})
        self._send(404, {"error": "not found"})


def main(argv=None):
    ap = argparse.ArgumentParser(description="JARVIS local AI worker")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve"); s.add_argument("--host", default="127.0.0.1"); s.add_argument("--port", type=int, default=8765); s.add_argument("--token", default=os.environ.get("WFT_WORKER_TOKEN"))
    a = sub.add_parser("analyze"); a.add_argument("file"); a.add_argument("--kind")
    sub.add_parser("health")
    args = ap.parse_args(argv)
    if args.cmd == "health":
        print(json.dumps(capabilities(), indent=2)); return 0
    if args.cmd == "analyze":
        print(json.dumps(analyze(args.file, args.kind), indent=2)); return 0
    if args.host not in ("127.0.0.1", "localhost", "::1"):
        print("Refusing to bind the AI worker to a non-loopback address.", file=sys.stderr); return 2
    Handler.token = args.token
    srv = ThreadingHTTPServer((args.host, args.port), Handler)
    print("JARVIS worker listening on http://%s:%d" % (args.host, args.port), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
