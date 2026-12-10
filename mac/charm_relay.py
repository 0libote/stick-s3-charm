#!/usr/bin/env python3
"""Read recorded clips from a Stick S3 and transcribe them locally."""

import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import wave
from uuid import uuid4

import serial


SAMPLE_RATE = 18000
MAX_SAMPLES = SAMPLE_RATE * 5


def read_clip(port):
    port.write(b"C")
    deadline = time.monotonic() + 1
    while time.monotonic() < deadline:
        line = port.read_until(size=128)
        if not line:
            return None
        if line.startswith(b"CHARM "):
            header = line.strip().split()
            break
    else:
        return None
    if header == [b"CHARM", b"WAIT"]:
        return None
    if len(header) != 3 or header[:2] != [b"CHARM", b"PCM"] or not header[2].isdigit():
        raise ValueError("Unexpected USB response. Check that the Stick is running the relay firmware.")
    samples = int(header[2])
    if not 0 < samples <= MAX_SAMPLES:
        raise ValueError(f"Invalid clip size: {samples} samples")
    timeout = port.timeout
    try:
        port.timeout = 8
        audio = port.read(samples * 2)
    finally:
        port.timeout = timeout
    if len(audio) != samples * 2:
        raise ValueError("The USB audio transfer ended early.")
    return audio


def transcribe(audio, model, language):
    with tempfile.TemporaryDirectory(prefix="charm-audio-") as directory:
        source = Path(directory) / "clip.wav"
        converted = Path(directory) / "clip-16k.wav"
        output = Path(directory) / "transcript"
        with wave.open(str(source), "wb") as clip:
            clip.setnchannels(1)
            clip.setsampwidth(2)
            clip.setframerate(SAMPLE_RATE)
            clip.writeframes(audio)
        subprocess.run(
            ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(source), "-ar", "16000", str(converted)],
            check=True,
            timeout=15,
        )
        subprocess.run(
            [
                "whisper-cli", "-m", str(model), "-l", language, "-f", str(converted),
                "-otxt", "-of", str(output), "-nt",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            check=True,
            timeout=60,
        )
        return output.with_suffix(".txt").read_text(encoding="utf-8").strip()


def publish_transcript(text, port, token):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
    try:
        connection.request(
            "POST", "/voice-requests", json.dumps({"requestId": str(uuid4()), "text": text}),
            {"Authorization": "Bearer " + token, "Content-Type": "application/json"},
        )
        response = connection.getresponse()
        response.read()
        if response.status == 409:
            raise ValueError("No active Dot subscription. The transcript was not delivered.")
        if response.status != 200:
            raise ValueError(f"Event bridge returned HTTP {response.status}. Check delivery status before retrying.")
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True, help="Stick S3 USB serial port")
    parser.add_argument("--model", required=True, type=Path, help="Local whisper.cpp model")
    parser.add_argument("--language", default="en", help="Whisper language code (default: en)")
    parser.add_argument("--once", action="store_true", help="Exit after one recording")
    parser.add_argument("--publish", action="store_true", help="Send transcripts to the local MCP Events bridge")
    parser.add_argument("--event-port", default=8765, type=int, help="Local event bridge port")
    args = parser.parse_args()
    token = os.environ.get("CHARM_INGEST_TOKEN")
    if args.publish and not token:
        parser.error("--publish requires CHARM_INGEST_TOKEN")
    if not args.model.is_file():
        parser.error(f"Model file not found: {args.model}")
    for command in ("ffmpeg", "whisper-cli"):
        if not shutil.which(command):
            parser.error(f"{command} must be installed and on PATH")
    try:
        port = serial.Serial(baudrate=115200, timeout=0.35, write_timeout=1, exclusive=True)
        port.port = args.port
        port.dtr = False
        port.rts = False
        port.open()
        with port:
            port.reset_input_buffer()
            print("Ready. Hold the blue button, speak, then release.", file=sys.stderr, flush=True)
            while True:
                audio = read_clip(port)
                if audio is None:
                    time.sleep(0.2)
                    continue
                transcript = transcribe(audio, args.model, args.language)
                print(transcript or "[No speech recognized]", flush=True)
                if args.publish and transcript:
                    publish_transcript(transcript, args.event_port, token)
                    print("MCP webhook accepted the transcript.", file=sys.stderr, flush=True)
                if args.once:
                    return 0
    except KeyboardInterrupt:
        return 0
    except subprocess.CalledProcessError as error:
        print(error.stderr or str(error), file=sys.stderr)
        return 1
    except (OSError, ValueError, http.client.HTTPException, subprocess.TimeoutExpired) as error:
        print(f"Charm relay: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
