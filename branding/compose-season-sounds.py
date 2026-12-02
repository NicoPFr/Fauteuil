#!/usr/bin/env python3
"""Render Fauteuil's original entrance motifs as small, stereo AAC files."""

import array
import math
from pathlib import Path
import subprocess
import sys


RATE = 32000
LENGTH = 2.45
# The partials contain (frequency ratio, amplitude, decay). The glockenspiel
# and glass voices are deliberately inharmonic, unlike the reed and guitar.
VOICES = {
    "glass": (0.008, ((1, 0.9, 3.9), (2.76, 0.21, 7), (5.39, 0.08, 12))),
    "felt": (0.020, ((1, 1, 3.8), (2.01, 0.29, 6), (3.03, 0.09, 8), (4.11, 0.05, 11))),
    "flute": (0.12, ((1, 0.95, 1.7), (2, 0.21, 3), (3, 0.12, 4))),
    "pluck": (0.011, ((1, 0.92, 4.7), (2, 0.34, 6), (3, 0.21, 9), (4, 0.11, 15))),
    "reed": (0.076, ((1, 0.77, 2), (2, 0.27, 3.3), (3, 0.21, 4.1), (5, 0.13, 5))),
    "bell": (0.007, ((1, 1, 3.5), (2.15, 0.25, 6), (3.51, 0.15, 10), (6.2, 0.05, 16))),
}
# (onset, MIDI pitch, voice, level, pan). A shared three-note gesture
# reappears in different keys, registers and orchestrations across the year.
SCORES = {
    "hiver": [(0.00, 67, "glass", .65, -.3), (.29, 74, "glass", .51, .3),
              (.62, 79, "flute", .44, .1), (.64, 55, "felt", .28, -.2)],
    "printemps": [(0.00, 66, "flute", .77, -.2), (.22, 71, "flute", .65, .25),
                  (.52, 75, "flute", .56, .1), (.03, 54, "pluck", .31, -.5),
                  (.56, 59, "pluck", .31, .45)],
    "paques": [(0.00, 69, "pluck", .77, -.38), (.19, 76, "pluck", .67, .39),
               (.40, 73, "pluck", .65, -.2), (.67, 81, "bell", .46, .22),
               (.67, 57, "felt", .27, -.3)],
    "ete": [(0.00, 60, "pluck", .8, -.3), (.16, 67, "pluck", .66, .35),
            (.35, 72, "pluck", .59, -.3), (.58, 76, "felt", .49, .24),
            (.62, 64, "pluck", .32, .45), (.70, 55, "pluck", .3, -.35)],
    "musique": [(0.00, 55, "pluck", .64, -.4), (.13, 67, "reed", .67, .18),
                (.31, 70, "reed", .69, .16), (.56, 74, "reed", .54, .18),
                (.57, 58, "felt", .26, -.35), (.60, 65, "felt", .3, -.42)],
    "automne": [(0.00, 57, "felt", .85, -.29), (.25, 64, "felt", .58, .24),
                (.56, 69, "felt", .59, .08), (.58, 53, "felt", .33, -.25),
                (.60, 60, "felt", .34, .42)],
    "halloween": [(0.00, 54, "pluck", .71, -.38), (.21, 60, "bell", .42, .3),
                  (.45, 54, "pluck", .78, -.15), (.73, 63, "glass", .51, .42),
                  (.77, 48, "felt", .29, -.4)],
    "noel": [(0.00, 72, "bell", .77, -.27), (.25, 76, "bell", .65, .35),
             (.48, 79, "bell", .60, -.16), (.75, 84, "bell", .49, .3),
             (.75, 60, "felt", .25, -.28), (.76, 67, "felt", .28, .22)],
    "reveillon": [(0.00, 60, "felt", .38, -.3), (.22, 72, "glass", .65, .35),
                  (.38, 76, "glass", .55, -.25), (.55, 79, "bell", .57, .3),
                  (.81, 84, "glass", .53, 0), (.81, 67, "reed", .28, -.4),
                  (.82, 72, "reed", .25, .4)],
}


def render(score):
    frames = round(RATE * LENGTH)
    channels = [[0.0] * frames, [0.0] * frames]
    for onset, pitch, voice, level, pan in score:
        attack, partials = VOICES[voice]
        angular = math.tau * 440 * 2 ** ((pitch - 69) / 12)
        first = round(onset * RATE)
        gains = (math.sqrt((1 - pan) / 2), math.sqrt((1 + pan) / 2))
        for index in range(first, frames):
            elapsed = (index - first) / RATE
            envelope = min(1.0, elapsed / attack) * min(1.0, (frames - index - 1) / (RATE * .24))
            vibration = 0.13 * math.sin(math.tau * 4.8 * elapsed) if voice in ("flute", "reed") else 0
            waveform = sum(amplitude * math.exp(-decay * elapsed) *
                           math.sin(ratio * angular * elapsed + vibration)
                           for ratio, amplitude, decay in partials)
            for samples, gain in zip(channels, gains):
                samples[index] += gain * level * envelope * waveform
    peak = max(abs(value) for channel in channels for value in channel)
    pcm = array.array("h", (round(value * 15500 / peak) for frame in zip(*channels) for value in frame))
    if sys.byteorder != "little":
        pcm.byteswap()
    return pcm.tobytes()


if __name__ == "__main__":
    output = Path(__file__).with_name("seasons")
    output.mkdir(exist_ok=True)
    for scene, score in SCORES.items():
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "s16le", "-ar", str(RATE),
                        "-ac", "2", "-i", "pipe:0", "-c:a", "aac", "-b:a", "80k",
                        str(output / f"{scene}.m4a")], input=render(score), check=True)
