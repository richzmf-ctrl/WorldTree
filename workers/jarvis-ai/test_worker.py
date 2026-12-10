"""Worker tests on synthetic inputs (run: python test_worker.py [--require-whisper]).

* OCR: the synthetic birth-certificate fixture must be read back (names and the word "Born").
* PDF: a generated text PDF must be extracted.
* Speech: a sentence synthesised with espeak-ng is transcribed. With --require-whisper the faster-whisper
  backend must be the one used and the key words must be recognised; otherwise any backend is accepted and
  only a non-empty transcript is required (pocketsphinx is known to be inaccurate on synthetic speech).
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import jarvis_worker as w  # noqa: E402

FIXTURE = os.path.join(HERE, "..", "..", "tests", "WorldTree.Tests", "Fixtures", "synthetic-birth-certificate.png")


def test_ocr():
    r = w.analyze(FIXTURE)
    text = r["ocr_text"].lower()
    print("OCR:", r["ocr_text"].replace("\n", " | "))
    assert "born" in text, text
    assert "fixture" in text, text


def test_pdf():
    try:
        from pypdf import PdfWriter
    except ImportError:
        print("SKIP pdf: pypdf missing"); return
    if not shutil.which("pdftoppm"):
        print("note: pdftoppm missing; scanned-page OCR untested")
    # Build a tiny one-page PDF with real text using a raw content stream.
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "t.pdf")
        content = b"BT /F1 18 Tf 72 720 Td (Synthetic record: Ada Fixture was born in 1901.) Tj ET"
        objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
                b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream",
                b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        out = b"%PDF-1.4\n"; offs = []
        for i, o in enumerate(objs, 1):
            offs.append(len(out)); out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % x for x in offs)
        out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
        open(p, "wb").write(out)
        r = w.analyze(p)
        print("PDF:", r["ocr_text"])
        assert "born in 1901" in r["ocr_text"], r


def test_speech(require_whisper):
    if not shutil.which("espeak-ng") or not shutil.which("ffmpeg"):
        if require_whisper:
            raise AssertionError("espeak-ng and ffmpeg are required for the speech test")
        print("SKIP speech: espeak-ng/ffmpeg missing"); return
    with tempfile.TemporaryDirectory() as td:
        wav = os.path.join(td, "s.wav")
        subprocess.run(["espeak-ng", "-s", "140", "-w", wav, "My grandfather was born in Ohio in nineteen twenty."], check=True)
        r = w.analyze(wav)
        print("ASR backend:", r["asr_backend"], "| transcript:", r["transcript"])
        assert r["transcript"].strip(), r
        if require_whisper:
            assert r["asr_backend"].startswith("faster-whisper"), r["asr_backend"]
            t = r["transcript"].lower().replace(" ", "")
            assert "grandfather" in t and "ohio" in t, t


if __name__ == "__main__":
    req = "--require-whisper" in sys.argv
    test_ocr(); test_pdf(); test_speech(req)
    print("ALL WORKER TESTS PASSED")
