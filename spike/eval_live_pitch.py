"""Measure how well RMVPE reads a vocal melody from a full mix when it only hears audio up to now.

The reference is SwiftF0 run on the isolated vocal stem of the same clip. It stands in for ground truth, so
read the numbers as agreement with a good offline pipeline.

usage: eval_live_pitch.py <mix.wav> <vocals.wav> <rmvpe.onnx>
"""

import sys
import time

import librosa
import numpy as np
import onnxruntime as ort
import soundfile as sf
import soxr
from swift_f0 import SwiftF0

RATE = 16000
HOP = 160  # 10 ms
FRAME_S = HOP / RATE
STEP_S = 0.1
LAGS_MS = [0, 60, 100, 150, 200, 300]
WINDOW_FRAMES = [64]  # the model wants a multiple of 32 frames; 64 was as accurate as 128 and faster
VOICING_THRESHOLD = 0.2  # RMVPE's own default of 0.03 reports pitch through a lot of soft and backing vocals
REFERENCE_CONFIDENCE = 0.9
CENTS = 20 * np.arange(360) + 1997.3794084376191
MEL_BASIS = librosa.filters.mel(sr=RATE, n_fft=1024, n_mels=128, fmin=30, fmax=8000, htk=True)


def load(path):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    mono = audio.mean(axis=1)
    mono = soxr.resample(mono, rate, RATE) if rate != RATE else mono
    return mono / max(np.abs(mono).max(), 1e-9) * 0.9


def log_mel(audio):
    magnitude = np.abs(librosa.stft(audio, n_fft=1024, hop_length=HOP, window="hann", center=True))
    return np.log(np.clip(MEL_BASIS @ magnitude, 1e-5, None)).astype(np.float32)


def salience(session, mel):
    frames = mel.shape[1]
    padded = np.pad(mel, ((0, 0), (0, -frames % 32)), mode="constant")
    return session.run(None, {"input": padded[None]})[0][0][:frames]


def decode(sal, threshold=VOICING_THRESHOLD):
    """Weighted average of the 9 bins around each frame's peak, as RMVPE's own decoder does. 0 means unvoiced."""
    center = sal.argmax(axis=1)
    padded = np.pad(sal, ((0, 0), (4, 4)))
    cents_padded = np.pad(CENTS, 4)
    offsets = center[:, None] + np.arange(9)[None]
    local = np.take_along_axis(padded, offsets, axis=1)
    cents = (local * cents_padded[offsets]).sum(axis=1) / np.maximum(local.sum(axis=1), 1e-9)
    hz = 10 * 2 ** (cents / 1200)
    hz[sal.max(axis=1) <= threshold] = 0
    return hz


def score(label, times, hz, reference):
    ref_times, ref_hz, ref_voiced = reference
    index = np.clip(np.searchsorted(ref_times, times), 1, len(ref_times) - 1)
    index -= (times - ref_times[index - 1]) < (ref_times[index] - times)
    target, target_voiced = ref_hz[index], ref_voiced[index]
    voiced = hz > 0
    both = target_voiced & voiced
    cents = np.zeros(len(times))
    cents[both] = 1200 * np.log2(hz[both] / target[both])
    folded = (cents + 600) % 1200 - 600
    total = max(target_voiced.sum(), 1)
    print(
        f"{label:<34}"
        f" within 50c: {(both & (np.abs(cents) <= 50)).sum() / total:5.1%}"
        f"  any octave 50c: {(both & (np.abs(folded) <= 50)).sum() / total:5.1%}"
        f"  any octave 100c: {(both & (np.abs(folded) <= 100)).sum() / total:5.1%}"
        f"  missed: {(target_voiced & ~voiced).sum() / total:5.1%}"
        f"  false voiced: {(~target_voiced & voiced).sum() / max((~target_voiced).sum(), 1):5.1%}"
    )


def main(mix_path, vocals_path, model_path):
    mix, vocals = load(mix_path), load(vocals_path)
    duration = len(mix) / RATE

    tracker = SwiftF0()
    stem = tracker.detect(vocals, RATE)
    reference = (stem.timestamps, stem.pitch_hz, stem.confidence >= REFERENCE_CONFIDENCE)
    print(f"{duration:.1f} s clip, reference voiced in {reference[2].mean():.0%} of frames\n")

    session = ort.InferenceSession(model_path, providers=["CPUExecutionProvider"])

    whole = decode(salience(session, log_mel(mix)))
    score("RMVPE on mix, whole clip at once", np.arange(len(whole)) * FRAME_S, whole, reference)
    stem_rmvpe = decode(salience(session, log_mel(vocals)))
    score("RMVPE on stem, whole clip at once", np.arange(len(stem_rmvpe)) * FRAME_S, stem_rmvpe, reference)
    on_mix = tracker.detect(mix, RATE)
    swift = np.where(on_mix.confidence >= REFERENCE_CONFIDENCE, on_mix.pitch_hz, 0)
    score("SwiftF0 on mix, whole clip at once", on_mix.timestamps, swift, reference)

    for frames in WINDOW_FRAMES:
        window = frames * HOP
        steps = np.arange(window / RATE, duration, STEP_S)
        tracks = {lag: np.zeros(len(steps)) for lag in LAGS_MS}
        elapsed = []
        for k, now in enumerate(steps):
            end = int(round(now * RATE))
            started = time.perf_counter()
            hz = decode(salience(session, log_mel(mix[end - window : end])))
            elapsed.append(time.perf_counter() - started)
            for lag in LAGS_MS:
                tracks[lag][k] = hz[-1 - lag // 10]
        print(
            f"\nlive, {window / RATE:.2f} s window, {np.median(elapsed) * 1000:.0f} ms median"
            f" ({np.percentile(elapsed, 95) * 1000:.0f} ms p95) per update on CPU"
        )
        for lag in LAGS_MS:
            score(f"  note known {lag} ms after it sounds", steps - lag / 1000, tracks[lag], reference)


if __name__ == "__main__":
    main(*sys.argv[1:4])
