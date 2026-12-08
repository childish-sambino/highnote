"""The spec the Swift code matches: RMVPE's log-mel front end and salience decoder.

MelFrontEnd.swift and SalienceDecoder.swift reproduce these functions, and make_fixtures.py writes the
values the Swift tests compare against. Change this file and the Swift code together.
"""

import librosa
import numpy as np

RATE = 16000
N_FFT = 1024
HOP = 160  # 10 ms
N_MELS = 128
F_MIN = 30
F_MAX = 8000
CLAMP = 1e-5
FRAMES = 128
WINDOW_SAMPLES = (FRAMES - 1) * HOP  # 20,320 samples make exactly 128 frames with center padding
LAG_FRAMES = 15  # a frame is published once it sits this far behind the newest audio
CENTS = 20 * np.arange(360) + 1997.3794084376191


def mel_basis():
    return librosa.filters.mel(sr=RATE, n_fft=N_FFT, n_mels=N_MELS, fmin=F_MIN, fmax=F_MAX, htk=True, dtype=np.float64)


def log_mel(audio):
    """[128, 1 + len // 160], mel-major."""
    audio = np.asarray(audio, dtype=np.float64)
    magnitude = np.abs(librosa.stft(audio, n_fft=N_FFT, hop_length=HOP, window="hann", center=True, pad_mode="reflect"))
    return np.log(np.clip(mel_basis() @ magnitude, CLAMP, None))


def decode(salience, threshold):
    """Weighted average of the 9 bins around each frame's peak, as RMVPE's own decoder does. 0 means unvoiced."""
    salience = np.asarray(salience, dtype=np.float64)
    center = salience.argmax(axis=1)
    padded = np.pad(salience, ((0, 0), (4, 4)))
    cents_padded = np.pad(CENTS, 4)
    offsets = center[:, None] + np.arange(9)[None]
    local = np.take_along_axis(padded, offsets, axis=1)
    cents = (local * cents_padded[offsets]).sum(axis=1) / np.maximum(local.sum(axis=1), 1e-9)
    hz = 10 * 2 ** (cents / 1200)
    hz[salience.max(axis=1) <= threshold] = 0
    return hz
