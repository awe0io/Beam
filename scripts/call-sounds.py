#!/usr/bin/env python3
"""合成通话的两个声音（都是自己写的旋律，没有版权问题），要 ffmpeg。改了重跑：python3 scripts/call-sounds.py

ring.caf：来电铃声，系统来电界面和没开着 App 时的通知都用它（通知的声音最长 30 秒）。
ringback.caf：等对方接时听到的“嘟——”，4 秒一轮，循环放。
"""
import math, os, struct, subprocess, tempfile, wave

RATE = 22050
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "App", "Resources")


def note(buffer, start, frequency, length, volume):
    """像木琴：起音快，按指数衰减，带一点高次泛音。"""
    first = int(start * RATE)
    for i in range(int(length * RATE)):
        if first + i >= len(buffer):
            return
        t = i / RATE
        attack = min(1, t / 0.004)
        tone = math.sin(2 * math.pi * frequency * t) * math.exp(-t * 5)
        tone += 0.35 * math.sin(2 * math.pi * frequency * 4 * t) * math.exp(-t * 16)
        buffer[first + i] += volume * attack * tone


def ring():
    buffer = [0.0] * (28 * RATE)
    a4, cs5, e5, a5, b5 = 440.0, 554.37, 659.26, 880.0, 987.77
    phrase = [(0, e5), (0.16, a5), (0.32, b5), (0.64, a5), (0.96, cs5), (1.12, e5), (1.28, a5)]
    for turn in range(10):
        for at, frequency in phrase:
            note(buffer, turn * 2.8 + at, frequency, 0.9, 0.42)
        note(buffer, turn * 2.8, a4, 1.2, 0.2)
        note(buffer, turn * 2.8 + 0.96, a4, 1.2, 0.2)
    return buffer


def ringback():
    buffer = [0.0] * (4 * RATE)
    length = int(1.2 * RATE)
    for i in range(length):
        t = i / RATE
        fade = min(1, t / 0.03, (length - i) / RATE / 0.06)
        buffer[i] = 0.25 * fade * (math.sin(2 * math.pi * 425 * t) + 0.3 * math.sin(2 * math.pi * 850 * t))
    return buffer


def save(name, buffer):
    peak = max(1, max(abs(sample) for sample in buffer))
    with tempfile.NamedTemporaryFile(suffix=".wav") as temp:
        with wave.open(temp.name, "wb") as file:
            file.setnchannels(1)
            file.setsampwidth(2)
            file.setframerate(RATE)
            file.writeframes(b"".join(struct.pack("<h", int(s / peak * 0.9 * 32767)) for s in buffer))
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", temp.name, "-c:a", "pcm_s16le", os.path.join(OUT, name)], check=True)


save("ring.caf", ring())
save("ringback.caf", ringback())
