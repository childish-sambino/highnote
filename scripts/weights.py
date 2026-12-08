"""Downloads the pinned RMVPE weights and checks their sha256."""

import hashlib
import random
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

REVISION = "e6d0c1a17da07c33557852f9dfa2bd44cc75737d"
URL = "https://huggingface.co/lj1995/VoiceConversionWebUI/resolve/{REVISION}/{name}"
FILES = {
    "rmvpe.onnx": "5370e71ac80af8b4b7c793d27efd51fd8bf962de3a7ede0766dac0befa3660fd",
    "rmvpe.pt": "6d62215f4306e3ca278246188607209f09af3dc77ed4232efdd069798c4ec193",
}
DEFAULT_DIR = Path(__file__).resolve().parent.parent / "tmp" / "models"
ATTEMPTS = 6
TIMEOUT_SECONDS = 60


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _retryable(error):
    if isinstance(error, urllib.error.HTTPError):
        return error.code == 429 or error.code >= 500
    return isinstance(error, (urllib.error.URLError, TimeoutError, ConnectionError))


def _delay(attempt, error):
    retry_after = error.headers.get("Retry-After") if isinstance(error, urllib.error.HTTPError) else None
    if retry_after and retry_after.isdigit():
        return float(retry_after)
    return min(30, 2**attempt) + random.uniform(0, 1)


def _download(name, part):
    request = urllib.request.Request(URL.format(REVISION=REVISION, name=name))
    digest = hashlib.sha256()
    with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response, open(part, "wb") as out:
        for chunk in iter(lambda: response.read(1 << 20), b""):
            digest.update(chunk)
            out.write(chunk)
    return digest.hexdigest()


def ensure(name, directory=DEFAULT_DIR):
    """Returns the path to the pinned file, downloading it when it is missing or wrong."""
    directory = Path(directory)
    path = directory / name
    expected = FILES[name]
    if path.exists() and sha256_of(path) == expected:
        return path

    directory.mkdir(parents=True, exist_ok=True)
    part = directory / (name + ".part")
    failures = 0
    for attempt in range(1, ATTEMPTS + 1):
        try:
            actual = _download(name, part)
        except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
            part.unlink(missing_ok=True)
            if not _retryable(error) or attempt == ATTEMPTS:
                raise
            failures += 1
            wait = _delay(attempt, error)
            print(f"download of {name} failed (attempt {attempt}/{ATTEMPTS}): {error}; retrying in {wait:.1f} s")
            time.sleep(wait)
            continue
        if actual != expected:
            part.unlink(missing_ok=True)
            sys.exit(f"{name} has sha256 {actual}, expected {expected}")
        part.rename(path)
        if failures:
            print(f"download of {name} succeeded after {failures} failed attempt(s)")
        return path
    raise AssertionError("unreachable")
