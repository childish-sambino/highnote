"""Writes the fixtures the Swift tests compare against, from reference.py and the ONNX model.

usage: make_fixtures.py [--models-dir DIR] [--out DIR]
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import argparse

import numpy as np
import onnxruntime as ort

import reference
import weights

DEFAULT_OUT = Path(__file__).resolve().parent.parent / "Tests" / "HighnoteCoreTests" / "Fixtures"


def make_signal():
    n = reference.WINDOW_SAMPLES
    t = np.arange(n) / reference.RATE
    f0 = 196 * 2 ** (t / 1.27 * 7 / 12) * 2 ** (0.25 / 12 * np.sin(2 * np.pi * 5.5 * t))
    phase = 2 * np.pi * np.cumsum(f0) / reference.RATE
    voice = sum(0.8**k * np.sin(k * phase) for k in range(1, 11))
    noise = np.random.default_rng(7).standard_normal(n)
    signal = 0.25 * voice + 0.005 * noise
    # Exact zeros exercise the clamp. Both ends stay nonzero, which exercises reflect padding.
    signal[(t >= 0.55) & (t < 0.75)] = 0.0
    return signal


def make_salience():
    rng = np.random.default_rng(11)
    centers = [0, 1, 2, 3, 4, 100, 180, 355, 356, 357, 358, 359, 0, 359, 3, 356]
    bins = np.arange(360)
    rows = []
    for r in range(reference.FRAMES):
        row = 0.002 * rng.random(360)
        if r % 8 != 0:
            if r % 8 == 1:
                height = 0.04
                center = float(centers[r]) if r < 16 else float(round(rng.uniform(0, 359)))
            else:
                height = rng.uniform(0.08, 0.95)
                center = float(centers[r]) if r < 16 else rng.uniform(0, 359)
            width = [0.7, 1.2, 2.5][r % 3]
            row = np.maximum(row, height * np.exp(-0.5 * ((bins - center) / width) ** 2))
            if r % 8 == 7:
                second = float(np.clip(center + rng.choice([-40, 40]), 0, 359))
                row = np.maximum(row, 0.6 * height * np.exp(-0.5 * ((bins - second) / width) ** 2))
        rows.append(row)
    salience = np.array(rows)
    for r, peak in enumerate(salience.max(axis=1)):
        for threshold in (0.03, 0.05):
            assert abs(peak - threshold) >= 0.005, f"row {r} peak {peak} is too close to {threshold}"
    return salience


def write(out, name, array, dtype):
    array.astype(dtype).tofile(out / name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models-dir", default=weights.DEFAULT_DIR)
    parser.add_argument("--out", default=DEFAULT_OUT)
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    signal = make_signal()
    write(out, "signal.f32", signal, "<f4")
    write(out, "mel_filterbank.f32", reference.mel_basis(), "<f4")
    write(out, "log_mel.f32", reference.log_mel(signal), "<f4")

    salience = make_salience()
    write(out, "salience.f32", salience, "<f4")
    write(out, "decoded_030.f64", reference.decode(salience.astype(np.float64), 0.03), "<f8")
    write(out, "decoded_050.f64", reference.decode(salience.astype(np.float64), 0.05), "<f8")

    session = ort.InferenceSession(
        str(weights.ensure("rmvpe.onnx", args.models_dir)), providers=["CPUExecutionProvider"]
    )
    mel = reference.log_mel(signal)[None].astype(np.float32)
    onnx_salience = session.run(None, {"input": mel})[0][0]
    assert onnx_salience.shape == (reference.FRAMES, 360), onnx_salience.shape
    write(out, "onnx_salience.f32", onnx_salience, "<f4")
    print(f"onnx frames above 0.03: {(onnx_salience.max(axis=1) > 0.03).mean():.1%}")
    print(f"wrote fixtures to {out}")


if __name__ == "__main__":
    main()
