"""Converts RMVPE to Core ML, checks it against the ONNX model, and installs the compiled result.

The model takes a fixed [1, 128, 128] log-mel input (20,320 samples at 16 kHz) and returns [1, 128, 360] salience.
Both precisions are converted and compared with the ONNX model on synthesized audio and any --wav files you give
(local files only; nothing is copied). A variant passes with voicing agreement of at least 99.0% at the 0.03
threshold and a p99 pitch difference of at most 5 cents. Float16 is installed when it passes and runs in at most
0.8 times float32's median time, otherwise float32.

usage: convert_rmvpe.py [--models-dir DIR] [--wav PATH]... [--install-dir DIR]
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import argparse
import shutil
import statistics
import subprocess
import tempfile
import time

import coremltools as ct
import numpy as np
import onnxruntime as ort
import soundfile as sf
import soxr
import torch

import make_fixtures
import reference
import weights
from rmvpe_model import E2E

DEFAULT_INSTALL_DIR = Path.home() / "Library" / "Application Support" / "Highnote" / "Models"
THRESHOLD = 0.03
MIN_AGREEMENT = 0.99
MAX_P99_CENTS = 5.0
FLOAT16_SPEEDUP = 0.8
WAV_WINDOWS = 40
TIMING_RUNS = 20


def load_torch_model(pt_path):
    model = E2E(4, 1, (2, 2))
    model.load_state_dict(torch.load(pt_path, map_location="cpu", weights_only=True))
    return model.float().eval()


def convert(traced, precision, path):
    model = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 128, 128), dtype=np.float32)],
        outputs=[ct.TensorType(name="salience", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=precision,
        minimum_deployment_target=ct.target.macOS15,
    )
    if path.exists():
        shutil.rmtree(path)
    model.save(str(path))


def parity_inputs(wavs):
    n = reference.WINDOW_SAMPLES
    windows = [make_fixtures.make_signal()]
    rng = np.random.default_rng(3)
    windows += [0.1 * rng.standard_normal(n) for _ in range(10)]
    t = np.arange(n) / reference.RATE
    windows += [0.3 * np.sin(2 * np.pi * hz * t) for hz in np.geomspace(100, 1500, 10)]
    for wav in wavs:
        audio, rate = sf.read(wav, dtype="float32", always_2d=True)
        mono = audio.mean(axis=1)
        mono = soxr.resample(mono, rate, reference.RATE) if rate != reference.RATE else mono
        ends = np.linspace(2 * reference.RATE, len(mono), WAV_WINDOWS).astype(int)
        windows += [mono[end - n : end] for end in ends]
    return [reference.log_mel(w)[None].astype(np.float32) for w in windows]


def compare(onnx_out, ml_out):
    onnx_hz = reference.decode(onnx_out, THRESHOLD)
    ml_hz = reference.decode(ml_out, THRESHOLD)
    onnx_voiced, ml_voiced = onnx_hz > 0, ml_hz > 0
    both = onnx_voiced & ml_voiced
    cents = np.abs(1200 * np.log2(ml_hz[both] / onnx_hz[both]))
    return {
        "agree": float((onnx_voiced == ml_voiced).mean()),
        "median_cents": float(np.median(cents)) if both.any() else 0.0,
        "p99_cents": float(np.percentile(cents, 99)) if both.any() else 0.0,
        "max_salience": float(np.abs(onnx_out - ml_out).max()),
        "frames": int(onnx_out.shape[0]),
    }


def evaluate(path, inputs, onnx_outputs):
    ml = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.ALL)
    ml_outputs = [ml.predict({"input": x})["salience"].reshape(128, 360) for x in inputs]
    metrics = compare(np.concatenate(onnx_outputs), np.concatenate(ml_outputs))
    times = []
    for _ in range(TIMING_RUNS):
        started = time.perf_counter()
        ml.predict({"input": inputs[0]})
        times.append((time.perf_counter() - started) * 1000)
    metrics["median_ms"] = statistics.median(times)
    metrics["pass"] = metrics["agree"] >= MIN_AGREEMENT and metrics["p99_cents"] <= MAX_P99_CENTS
    return metrics


def compile_and_install(package, install_dir):
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), tmp], check=True)
        compiled = next(Path(tmp).glob("*.mlmodelc"))
        install_dir.mkdir(parents=True, exist_ok=True)
        staged = install_dir / "rmvpe.mlmodelc.new"
        final = install_dir / "rmvpe.mlmodelc"
        if staged.exists():
            shutil.rmtree(staged)
        shutil.move(str(compiled), staged)
        if final.exists():
            shutil.rmtree(final)
        staged.rename(final)
    return final


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models-dir", default=weights.DEFAULT_DIR)
    parser.add_argument("--wav", action="append", default=[])
    parser.add_argument("--install-dir", default=DEFAULT_INSTALL_DIR)
    args = parser.parse_args()
    models_dir = Path(args.models_dir)

    onnx_path = weights.ensure("rmvpe.onnx", models_dir)
    pt_path = weights.ensure("rmvpe.pt", models_dir)

    model = load_torch_model(pt_path)
    with torch.no_grad():
        traced = torch.jit.trace(model, torch.zeros(1, 128, 128))

    inputs = parity_inputs(args.wav)
    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    onnx_outputs = [session.run(None, {"input": x})[0].reshape(128, 360) for x in inputs]
    print(f"{len(inputs)} parity windows ({len(args.wav)} wav file(s))")

    results = {}
    for name, precision in (("float32", ct.precision.FLOAT32), ("float16", ct.precision.FLOAT16)):
        path = models_dir / f"rmvpe-{name}.mlpackage"
        convert(traced, precision, path)
        results[name] = evaluate(path, inputs, onnx_outputs)
        r = results[name]
        print(
            f"{name}: voicing agreement {r['agree']:.2%} over {r['frames']} frames, "
            f"|d cents| median {r['median_cents']:.3f} p99 {r['p99_cents']:.3f}, "
            f"max |d salience| {r['max_salience']:.5f}, median {r['median_ms']:.1f} ms, "
            f"{'pass' if r['pass'] else 'FAIL'}"
        )

    passing = [name for name, r in results.items() if r["pass"]]
    if not passing:
        print("neither precision passed the parity check; nothing installed")
        sys.exit(1)
    if "float16" in passing and (
        "float32" not in passing or results["float16"]["median_ms"] <= FLOAT16_SPEEDUP * results["float32"]["median_ms"]
    ):
        chosen = "float16"
    else:
        chosen = "float32"
    installed = compile_and_install(models_dir / f"rmvpe-{chosen}.mlpackage", Path(args.install_dir))
    print(f"installed {chosen} model at {installed}")


if __name__ == "__main__":
    main()
