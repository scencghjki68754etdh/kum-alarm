"""Generate Kum's alarm sounds (original, synthesized - no samples, no licenses).

Writes 16-bit 44.1 kHz mono WAV files to Kum/Sounds/:
  kum_rise.wav     - "sunrise": bells climbing and speeding up, ending urgent (10 s)
  kum_classic.wav  - classic digital alarm, four-beep bursts getting louder (8 s)
  kum_urgent.wav   - two-tone pulse siren, rising (8 s)
  kum_deep.wav     - low, harmonically rich 520 Hz square-wave tone in the temporal-3
                     pattern; the tone that woke the most deep sleepers in the fire-alarm
                     studies (Bruck & Thomas; NFPA 72 low-frequency signal) (8 s)
  kum_nudge.wav    - short low "buzz-BUZZ" sting played when he goes quiet (0.8 s)
  kum_success.wav  - bright rising chime when he passes (1.4 s)

Usage: python tools/make_sounds.py [preview_png_dir]
"""
import os
import sys
import wave

import numpy as np

SR = 44_100


def t_axis(seconds):
    return np.arange(int(seconds * SR)) / SR


def fade(sig, inn=0.004, out=0.02):
    n_in, n_out = int(inn * SR), int(out * SR)
    env = np.ones_like(sig)
    if n_in:
        env[:n_in] = np.linspace(0, 1, n_in)
    if n_out:
        env[-n_out:] = np.minimum(env[-n_out:], np.linspace(1, 0, n_out))
    return sig * env


def bell(freq, seconds, decay=3.2, bright=1.0):
    """Inharmonic bell: a few partials, each decaying at its own speed."""
    t = t_axis(seconds)
    partials = [(1.0, 1.0, 1.0), (2.0, 0.55 * bright, 1.6), (2.76, 0.35 * bright, 2.2),
                (5.4, 0.18 * bright, 3.5), (8.93, 0.08 * bright, 5.0)]
    out = np.zeros_like(t)
    for ratio, amp, speed in partials:
        out += amp * np.sin(2 * np.pi * freq * ratio * t) * np.exp(-decay * speed * t)
    attack = np.minimum(1, t / 0.003)
    return fade(out * attack, 0.001, 0.03)


def beep(freq, seconds, edge=3.0):
    """Bright digital beep: a sine pushed into a soft square."""
    t = t_axis(seconds)
    s = np.tanh(edge * np.sin(2 * np.pi * freq * t)) / np.tanh(edge)
    s += 0.25 * np.sin(2 * np.pi * freq * 2 * t)
    return fade(s, 0.002, 0.006)


def place(track, sig, at, gain=1.0):
    i = int(at * SR)
    end = min(len(track), i + len(sig))
    if i < len(track):
        track[i:end] += gain * sig[: end - i]


def master(sig, drive=1.6, peak=0.97):
    """Loud but clean: soft saturation, then normalise."""
    sig = sig / (np.max(np.abs(sig)) + 1e-9)
    sig = np.tanh(drive * sig) / np.tanh(drive)
    return fade(sig / (np.max(np.abs(sig)) + 1e-9) * peak, 0.003, 0.05)


def note(name_midi):
    return 440.0 * 2 ** ((name_midi - 69) / 12)


def make_rise():
    total = 10.0
    track = np.zeros(int(total * SR))
    pent = [0, 2, 4, 7, 9]                     # major pentatonic
    notes = [60 + 12 * o + p for o in range(3) for p in pent]   # C4 .. A6
    at, gap, i = 0.0, 0.52, 0
    while at < total - 2.2:
        progress = at / (total - 2.2)
        midi = notes[min(len(notes) - 1, int(progress * len(notes)))]
        gain = 0.32 + 0.68 * progress
        place(track, bell(note(midi), 1.6, decay=2.6), at, gain)
        if progress > 0.45:
            place(track, bell(note(midi + 12), 1.0, decay=4.0, bright=0.6), at + 0.01, 0.35 * gain)
        at += gap
        gap = max(0.14, gap * 0.9)
        i += 1
    # Final urgent bursts: triplets on the top notes
    for k in range(6):
        base = total - 2.2 + k * 0.36
        for j, m in enumerate([93, 96, 100]):
            place(track, bell(note(m), 0.6, decay=5.0), base + j * 0.09, 1.0)
    return master(track, drive=1.8)


def make_classic():
    total = 8.0
    track = np.zeros(int(total * SR))
    at, burst = 0.0, 0
    while at < total - 0.6:
        gain = min(1.0, 0.45 + burst * 0.09)
        for k in range(4):
            place(track, beep(2730, 0.075), at + k * 0.13, gain)
        at += 4 * 0.13 + max(0.28, 0.55 - burst * 0.03)
        burst += 1
    return master(track, drive=1.4)


def make_urgent():
    total = 8.0
    track = np.zeros(int(total * SR))
    at, k = 0.0, 0
    while at < total - 0.3:
        f = 880.0 if k % 2 == 0 else 1174.7
        seg = beep(f, 0.22, edge=2.2)
        # a little upward glide on each tone
        t = t_axis(0.22)
        glide = np.sin(2 * np.pi * (f * t + 40 * t * t)) * 0.35
        seg = seg + fade(glide, 0.002, 0.006)
        gain = min(1.0, 0.5 + at / total * 0.7)
        place(track, seg, at, gain)
        at += 0.25
        k += 1
    pulse = 0.78 + 0.22 * np.sin(2 * np.pi * 8 * t_axis(total))
    return master(track * pulse, drive=1.5)


def square520(seconds):
    """520 Hz square wave (rich in odd harmonics, which phone speakers reproduce well)."""
    t = t_axis(seconds)
    s = np.sign(np.sin(2 * np.pi * 520 * t))
    # Soften the edges a little so it is not harsh distortion, keep the harmonics.
    s = np.tanh(4 * np.sin(2 * np.pi * 520 * t)) * 0.85 + 0.15 * s
    return fade(s, 0.004, 0.008)


def make_deep():
    total = 8.0
    track = np.zeros(int(total * SR))
    at, cycle = 0.0, 0
    # Temporal-3: three 0.5 s tones with 0.5 s gaps, then 1.5 s quiet.
    while at < total - 0.5:
        gain = min(1.0, 0.75 + cycle * 0.12)
        for k in range(3):
            if at + k * 1.0 < total - 0.5:
                place(track, square520(0.5), at + k * 1.0, gain)
        at += 3 * 1.0 + 1.5 - 0.5
        cycle += 1
    return master(track, drive=1.2)


def make_nudge():
    total = 0.8
    track = np.zeros(int(total * SR))
    place(track, square520(0.2), 0.0, 0.8)
    place(track, square520(0.32), 0.3, 1.0)
    place(track, bell(note(81), 0.5, decay=5.0, bright=0.5), 0.3, 0.35)   # A5 on top, for clarity
    return master(track, drive=1.3)


def make_success():
    total = 1.4
    track = np.zeros(int(total * SR))
    for j, m in enumerate([72, 76, 79, 84]):                  # C5 E5 G5 C6
        place(track, bell(note(m), 1.1, decay=3.0, bright=0.7), j * 0.11, 0.85 + j * 0.05)
    return master(track, drive=1.2, peak=0.9)


def write_wav(path, sig):
    data = np.clip(sig, -1, 1)
    pcm = (data * 32767).astype("<i2").tobytes()
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm)


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "Kum", "Sounds")
    os.makedirs(out_dir, exist_ok=True)
    sounds = {
        "kum_rise": make_rise(),
        "kum_classic": make_classic(),
        "kum_urgent": make_urgent(),
        "kum_deep": make_deep(),
        "kum_nudge": make_nudge(),
        "kum_success": make_success(),
    }
    for name, sig in sounds.items():
        path = os.path.join(out_dir, name + ".wav")
        write_wav(path, sig)
        rms = float(np.sqrt(np.mean(sig ** 2)))
        print(f"{name}.wav  {len(sig) / SR:.2f}s  peak={np.max(np.abs(sig)):.2f}  rms={rms:.2f}  {os.path.getsize(path) // 1024} KB")

    if len(sys.argv) > 1:
        try:
            import matplotlib
            matplotlib.use("Agg")
            import matplotlib.pyplot as plt
        except ImportError:
            print("matplotlib missing: no preview")
            return
        os.makedirs(sys.argv[1], exist_ok=True)
        fig, axes = plt.subplots(len(sounds), 2, figsize=(14, 2.2 * len(sounds)))
        for row, (name, sig) in enumerate(sounds.items()):
            axes[row][0].plot(np.arange(len(sig)) / SR, sig, linewidth=0.3)
            axes[row][0].set_title(name + " waveform", fontsize=8)
            axes[row][1].specgram(sig, NFFT=1024, Fs=SR, noverlap=512, cmap="magma")
            axes[row][1].set_ylim(0, 12000)
            axes[row][1].set_title(name + " spectrogram", fontsize=8)
        fig.tight_layout()
        path = os.path.join(sys.argv[1], "sounds-preview.png")
        fig.savefig(path, dpi=80)
        print("wrote", path)


if __name__ == "__main__":
    main()
