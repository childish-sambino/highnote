"""Scores the melody `highnote-melody` reads against the spike's references and against a Python run of the same
pipeline.

For each clip NAME it reads:
  SWIFT/NAME.csv        the CLI's `seconds,midi,peak` lines, written by `highnote-melody NAME.wav`
  REFERENCES/NAME.npz   the reference line: `t`, `hz`, and `voiced` (SwiftF0 on a good vocal stem)
  STEMS/NAME.wav        the vocal stem the spike made for the clip. It goes through RMVPE (ONNX) here in 128-frame
                        windows that step 64 frames and keep their middle, the way the Swift code reads a stem.

Both lines are scored against the reference with the metrics `compare_targets.py`'s `describe()` printed:
  right note   the share of the reference's voiced frames where the line is within 50 cents (folded to an octave)
  wrong note   the share of frames where both are voiced and the line is more than 100 cents off
  nobody sings the share of the reference's unvoiced frames where the line still has a pitch
  stretches    voiced runs per 10 s
  jumps        voiced frame pairs more than 2 semitones apart, per 10 s
Frame agreement is the share of frames where the two lines agree on voiced or not and, when both are voiced, on the
note within 50 cents.

The CLI must have run at a threshold no higher than --threshold, since it leaves the midi empty below its own.

The Swift line matches the spike when, at the threshold, the means over the clips are:
  right note >= 95.7%, wrong note <= 1.0%, nobody sings <= 28%, jumps <= 3.0 per 10 s
and every clip's frame agreement with the Python line is >= 97%. The script exits 1 when any of that fails.

usage: melody_check.py --rmvpe PATH --references DIR --stems DIR --swift DIR [--threshold 0.2] NAME [NAME ...]
Run it with `tmp/model-venv/bin/python -I`.
"""

import argparse
import os
import sys

import numpy as np
import onnxruntime as ort
import soundfile as sf
import soxr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import reference  # noqa: E402

FRAME_S = 0.01
FRAMES = reference.FRAMES
HOP_FRAMES = FRAMES // 2
KEEP_FROM = FRAMES // 4

GATES = {"right": 95.7, "wrong": 1.0, "extra": 28.0, "jumps": 3.0}
MIN_AGREEMENT = 97.0


def midi(hz):
    out = np.full(len(hz), np.nan)
    out[hz > 0] = 69 + 12 * np.log2(hz[hz > 0] / 440)
    return out


def describe(times, hz, ref):
    """The numbers `compare_targets.describe` prints, as percentages and rates."""
    ref_times, ref_hz, ref_voiced = ref
    index = np.clip(np.searchsorted(ref_times, times), 1, len(ref_times) - 1)
    index -= (times - ref_times[index - 1]) < (ref_times[index] - times)
    target, target_voiced = ref_hz[index], ref_voiced[index]
    voiced = hz > 0
    both = voiced & target_voiced
    cents = np.zeros(len(times))
    cents[both] = 1200 * np.log2(hz[both] / target[both])
    folded = (cents + 600) % 1200 - 600
    right = (both & (np.abs(folded) <= 50)).sum() / max(target_voiced.sum(), 1)
    extra = (voiced & ~target_voiced).sum() / max((~target_voiced).sum(), 1)
    wrong = (both & (np.abs(folded) > 100)).sum() / max(both.sum(), 1)
    m = midi(hz)
    step = np.median(np.diff(times))
    edges = np.diff(np.concatenate([[0], voiced.astype(int), [0]]))
    runs = (edges == 1).sum()
    pair = voiced[1:] & voiced[:-1]
    jumps = (pair & (np.abs(np.nan_to_num(m[1:]) - np.nan_to_num(m[:-1])) > 2)).sum()
    seconds = len(times) * step
    return {
        "right": right * 100,
        "wrong": wrong * 100,
        "extra": extra * 100,
        "stretches": runs / seconds * 10,
        "jumps": jumps / seconds * 10,
    }


def read_swift(path, threshold):
    """Times and hz from the CLI's CSV. A frame is voiced when it has a midi and its peak is above the threshold."""
    times, hz = [], []
    with open(path) as f:
        for line in f:
            seconds, note, peak = line.rstrip("\n").split(",")
            times.append(float(seconds))
            voiced = note != "" and peak != "" and float(peak) > threshold
            hz.append(440 * 2 ** ((float(note) - 69) / 12) if voiced else 0.0)
    return np.array(times), np.array(hz)


def python_line(session, stem_path, threshold):
    """RMVPE over the stem in 128-frame windows, hop 64, keeping the middle, decoded at the threshold."""
    audio, rate = sf.read(stem_path, dtype="float32", always_2d=True)
    mono = audio.mean(axis=1)
    if rate != reference.RATE:
        mono = soxr.resample(mono, rate, reference.RATE)
    mel = reference.log_mel(mono).astype(np.float32)
    total = mel.shape[1]
    salience = np.zeros((total, 360), dtype=np.float32)
    pad = np.float32(np.log(reference.CLAMP))
    start = 0
    while True:
        window = np.full((reference.N_MELS, FRAMES), pad, dtype=np.float32)
        have = min(FRAMES, total - start)
        window[:, :have] = mel[:, start : start + have]
        out = session.run(None, {"input": window[None]})[0][0]
        last = start + FRAMES >= total
        low = 0 if start == 0 else KEEP_FROM
        high = total - start if last else FRAMES - KEEP_FROM
        salience[start + low : start + high] = out[low:high]
        if last:
            break
        start += HOP_FRAMES
    return np.arange(total) * FRAME_S, reference.decode(salience, threshold)


def agreement(hz_a, hz_b):
    n = min(len(hz_a), len(hz_b))
    a, b = hz_a[:n], hz_b[:n]
    both = (a > 0) & (b > 0)
    close = np.zeros(n, dtype=bool)
    close[both] = np.abs(1200 * np.log2(a[both] / b[both])) <= 50
    same = (a > 0) == (b > 0)
    return (same & (~both | close)).sum() / n * 100


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rmvpe", required=True)
    parser.add_argument("--references", required=True)
    parser.add_argument("--stems", required=True)
    parser.add_argument("--swift", required=True)
    parser.add_argument("--threshold", type=float, default=0.2)
    parser.add_argument("names", nargs="+")
    args = parser.parse_args()

    session = ort.InferenceSession(args.rmvpe, providers=["CPUExecutionProvider"])
    rows = {"swift": {}, "python": {}}
    agreements = {}
    for name in args.names:
        data = np.load(os.path.join(args.references, f"{name}.npz"))
        ref = (data["t"], data["hz"], data["voiced"])
        swift_times, swift_hz = read_swift(os.path.join(args.swift, f"{name}.csv"), args.threshold)
        py_times, py_hz = python_line(session, os.path.join(args.stems, f"{name}.wav"), args.threshold)
        rows["swift"][name] = describe(swift_times, swift_hz, ref)
        rows["python"][name] = describe(py_times, py_hz, ref)
        agreements[name] = agreement(swift_hz, py_hz)

    for label in ("swift", "python"):
        print(f"\n{label} line at {args.threshold}")
        print(f"  {'clip':<8} {'right':>6} {'wrong':>6} {'nobody':>7} {'stretch/10s':>11} {'jumps/10s':>9} {'agree':>6}")
        for name, r in rows[label].items():
            agree = f"{agreements[name]:6.1f}" if label == "swift" else ""
            print(
                f"  {name:<8} {r['right']:6.1f} {r['wrong']:6.1f} {r['extra']:7.1f} {r['stretches']:11.1f} "
                f"{r['jumps']:9.1f} {agree}"
            )
        mean = {k: float(np.mean([r[k] for r in rows[label].values()])) for k in next(iter(rows[label].values()))}
        agree = f"{np.mean(list(agreements.values())):6.1f}" if label == "swift" else ""
        print(
            f"  {'mean':<8} {mean['right']:6.1f} {mean['wrong']:6.1f} {mean['extra']:7.1f} {mean['stretches']:11.1f} "
            f"{mean['jumps']:9.1f} {agree}"
        )
        rows[label]["mean"] = mean

    mean = rows["swift"]["mean"]
    failures = []
    if mean["right"] < GATES["right"]:
        failures.append(f"right note {mean['right']:.1f}% is under {GATES['right']}%")
    if mean["wrong"] > GATES["wrong"]:
        failures.append(f"wrong note {mean['wrong']:.1f}% is over {GATES['wrong']}%")
    if mean["extra"] > GATES["extra"]:
        failures.append(f"pitch where nobody sings {mean['extra']:.1f}% is over {GATES['extra']}%")
    if mean["jumps"] > GATES["jumps"]:
        failures.append(f"jumps {mean['jumps']:.1f} per 10 s is over {GATES['jumps']}")
    for name, value in agreements.items():
        if value < MIN_AGREEMENT:
            failures.append(f"{name} agrees with the Python line on {value:.1f}% of frames, under {MIN_AGREEMENT}%")
    print()
    if failures:
        print("FAIL")
        for line in failures:
            print(f"  {line}")
        sys.exit(1)
    print("ok: the Swift line meets every gate")


if __name__ == "__main__":
    main()
