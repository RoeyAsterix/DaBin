#!/usr/bin/env python3
"""Explicit headless qualification on fictional system-synthesized audio.

Does not install models, access a microphone, play sound, or run automatically.
Inference is additionally wrapped in macOS sandbox-exec with all network denied.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time
import wave

SCRIPTS = [
    ("a1", "Samantha", "Welcome to the project review. The blue bicycle website needs a clear navigation menu and a simple contact form. I will finish the illustrations on Friday and share the final artwork."),
    ("b1", "Daniel", "Thank you for the update. The orange notebook campaign has a separate budget. Please check the mobile layout, confirm the invoice total, and send the revised schedule before Tuesday afternoon."),
    ("a2", "Samantha", "I have saved the reference images and added the next tasks. The blue bicycle page is ready for another review. We can test the contact form and export the project notes together."),
]


def generate(root):
    root.mkdir(parents=True, exist_ok=True)
    entries = []
    for name, voice, text in SCRIPTS:
        aiff, wav = root / (name + ".aiff"), root / (name + ".wav")
        subprocess.run(["/usr/bin/say", "-v", voice, "-r", "155", "-o", str(aiff), text], check=True, timeout=60)
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True, timeout=30)
        with wave.open(str(wav)) as audio:
            duration = audio.getnframes() / audio.getframerate()
        entries.append({"name": name, "voice": voice, "text": text, "duration": duration,
                        "sha256": hashlib.sha256(wav.read_bytes()).hexdigest()})
    for name, parts in [("two-voices", ["a1", "b1", "a2"]), ("single-voice", ["a1", "a2"]), ("silence", [])]:
        wav, m4a = root / (name + ".wav"), root / (name + ".m4a")
        timeline, clock = [], 0
        with wave.open(str(wav), "wb") as audio:
            audio.setnchannels(1); audio.setsampwidth(2); audio.setframerate(16000)
            if not parts:
                audio.writeframes(bytes(12 * 16000 * 2))
            for part in parts:
                audio.writeframes(bytes(16000 * 2)); clock += 1
                with wave.open(str(root / (part + ".wav"))) as source:
                    frames, duration = source.readframes(source.getnframes()), source.getnframes() / source.getframerate()
                audio.writeframes(frames)
                timeline.append({"part": part, "start": clock, "end": clock + duration}); clock += duration
        subprocess.run(["/usr/bin/afconvert", "-f", "m4af", "-d", "aac@44100", "-c", "1", "-b", "64000", str(wav), str(m4a)], check=True, timeout=30)
        entries.append({"fixture": name, "timeline": timeline, "sha256": hashlib.sha256(m4a.read_bytes()).hexdigest()})
    (root / "provenance.json").write_text(json.dumps({"source": "macOS built-in speech synthesis directly to files; no microphone or personal recording",
        "PCMSourceSampleRate": 16000, "encodedM4ASampleRate": 44100, "channels": 1, "items": entries}, indent=2) + "\n")


def run_case(name, args):
    audio = args.fixtures / (name + ".m4a")
    request = {"version": 1, "command": "transcribe", "modelDirectory": str(args.models),
               "audioPath": str(audio), "detectSpeakers": True}
    command = ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)", str(args.helper)]
    start = time.monotonic(); samples = []
    with (args.output / (name + "-events.jsonl")).open("w") as output, (args.output / (name + "-diagnostics.log")).open("w") as errors:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=errors)
        process.stdin.write(json.dumps(request).encode()); process.stdin.close()
        while process.poll() is None and time.monotonic() - start < 600:
            row = subprocess.run(["/bin/ps", "-p", str(process.pid), "-o", "rss=,%cpu=,comm="], capture_output=True, text=True).stdout.strip()
            if row:
                parts = row.split(maxsplit=2)
                if len(parts) == 3:
                    samples.append({"seconds": time.monotonic() - start, "rssKiB": int(parts[0]), "cpuPercent": float(parts[1]), "command": parts[2]})
            time.sleep(0.2)
        if process.poll() is None:
            process.terminate()
            try: process.wait(timeout=5)
            except subprocess.TimeoutExpired: process.kill(); process.wait()
        code = process.returncode
    events = [json.loads(line) for line in (args.output / (name + "-events.jsonl")).read_text().splitlines()]
    result = next((event["result"] for event in events if event["kind"] == "result"), None)
    checks = {"exitSuccess": code == 0, "resultReceived": result is not None,
              "networkDeniedByOS": True}
    if result is not None:
        segments = result["segments"]
        normalized = re.sub(r"[^a-z0-9]+", " ", result["text"].lower())
        checks["timingsWithinAudio"] = all(0 <= segment["startTime"] <= segment["endTime"] <= result["duration"] + 1 for segment in segments)
        if name == "silence":
            checks.update(noInventedText=not result["text"].strip(), noInventedSpeakers=result["speakerCount"] == 0,
                          noInventedSegments=len(segments) == 0)
        else:
            phrases = ["blue bicycle", "contact form"] + (["orange notebook"] if name == "two-voices" else ["reference images"])
            checks["keyPhrasesRecognized"] = all(phrase in normalized for phrase in phrases)
            checks["timedSegmentsPresent"] = bool(segments)
            checks["expectedSpeakerCount"] = result["speakerCount"] == (2 if name == "two-voices" else 1)
            checks["genericSpeakerLabels"] = all(segment.get("speaker") is None or re.fullmatch(r"Speaker [1-9][0-9]*", segment["speaker"]) for segment in segments)
            if name == "two-voices":
                provenance = json.loads((args.fixtures / "provenance.json").read_text())
                timeline = next(item["timeline"] for item in provenance["items"] if item.get("fixture") == name)
                dominant = []
                for expected in timeline:
                    durations = {}
                    for segment in segments:
                        label = segment.get("speaker")
                        overlap = max(0, min(expected["end"], segment["endTime"]) - max(expected["start"], segment["startTime"]))
                        if label and overlap: durations[label] = durations.get(label, 0) + overlap
                    dominant.append(max(durations, key=durations.get) if durations else None)
                checks["returningVoiceKeepsIdentity"] = dominant[0] is not None and dominant[0] == dominant[2] and dominant[0] != dominant[1]
    receipt = {"fixture": name, "sha256": hashlib.sha256(audio.read_bytes()).hexdigest(), "helperPID": process.pid,
        "seconds": time.monotonic() - start, "exitCode": code, "checks": checks, "passed": all(checks.values()),
        "peakObservedRSSMiB": max((sample["rssKiB"] for sample in samples), default=0) / 1024,
        "peakObservedCPUPercent": max((sample["cpuPercent"] for sample in samples), default=0), "samples": samples,
        "measurementLimits": "200 ms sampling of this helper PID only; excludes system Core ML/ANE services and is not a battery or lowest-Mac qualification."}
    (args.output / (name + "-report.json")).write_text(json.dumps(receipt, indent=2) + "\n")
    print(name, "PASS" if receipt["passed"] else "FAIL", checks, flush=True)
    return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helper", type=Path, required=True)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--fixtures", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--generate-fixtures", action="store_true")
    args = parser.parse_args()
    for name in ["helper", "models", "fixtures", "output"]: setattr(args, name, getattr(args, name).resolve())
    args.output.mkdir(parents=True, exist_ok=False)
    if args.generate_fixtures: generate(args.fixtures)
    results = [run_case(name, args) for name in ["two-voices", "single-voice", "silence"]]
    (args.output / "report.json").write_text(json.dumps({"cases": results, "allPassed": all(result["passed"] for result in results)}, indent=2) + "\n")
    raise SystemExit(0 if all(result["passed"] for result in results) else 1)
