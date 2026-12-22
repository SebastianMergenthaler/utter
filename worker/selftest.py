"""End-to-end check of the worker without the app: speaks a sentence with `say`,
feeds it through the JSON protocol and prints what would be pasted.

    ~/.utter/venv/bin/python worker/selftest.py "your sentence here" [--prompt]

--prompt starts in AI prompting mode; saying "activate AI prompting mode" first works too.
"""

import json
import os
import subprocess
import sys
import tempfile
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
MODE = "prompt" if "--prompt" in sys.argv else "normal"
SENTENCE = ARGS[0] if ARGS else (
    "Um, so I want you to, uh, fix the login bug in auth dot ts, no wait, in session dot ts, "
    "and then two things: first run the tests, second open a pull request."
)


def speech(text):
    wav = tempfile.mktemp(suffix=".wav")
    subprocess.run(["say", "-o", wav, "--data-format=LEF32@16000", text], check=True)
    data = open(wav, "rb").read()
    os.remove(wav)
    start = data.index(b"data") + 8
    audio = np.frombuffer(data[start:], dtype="<f4")
    path = tempfile.mktemp(suffix=".f32")
    audio.tofile(path)
    return path, len(audio) / 16000


def main():
    worker = subprocess.Popen([sys.executable, "-u", os.path.join(HERE, "worker.py")],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    t = time.time()
    print("ready:", worker.stdout.readline().strip(), f"({time.time() - t:.1f}s)")

    for run in (1, 2):  # the second run shows steady-state speed
        path, seconds = speech(SENTENCE)
        worker.stdin.write(json.dumps({"cmd": "prewarm", "cleanup": True, "mode": MODE}) + "\n")
        worker.stdin.flush()
        time.sleep(min(seconds, 3))  # the user would still be talking here
        t = time.time()
        worker.stdin.write(json.dumps({"cmd": "transcribe", "path": path, "cleanup": True, "app": "Claude", "mode": MODE}) + "\n")
        worker.stdin.flush()
        result = json.loads(worker.stdout.readline())
        print(f"run {run}: audio {seconds:.1f}s, release-to-text {time.time() - t:.2f}s, timings {result['ms']}")
        if result.get("mode"):
            print("mode switched to:", result["mode"])
        print("raw: ", result["raw"])
        print("text:", result["text"])
    worker.stdin.close()
    worker.wait(timeout=10)


if __name__ == "__main__":
    main()
