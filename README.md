# Highnote

A macOS app that grades your singing while a song plays in Apple Music. It listens to the song and to your mic, shows your pitch against the singer's as you go, and gives you a score, a grade, and pointers when the song ends.

Wear headphones, so the mic hears only you.

## Status

Early. The first step is a spike that checks whether the vocal melody can be read from the playing song accurately enough to grade against.

## The spike

`highnote-tap` records what Music is playing through a Core Audio process tap:

```
swift build
.build/debug/highnote-tap --muted tmp/clip.wav 75
```

Music has to be playing, since the tap delivers nothing while it's paused. `--muted` silences Music's own output during the capture. The first run asks for system audio recording permission for the app that launched it.

`spike/eval_live_pitch.py` scores RMVPE reading the full mix, hearing only the audio up to now, against SwiftF0 on an isolated vocal stem of the same clip. It needs `librosa`, `onnxruntime`, `soundfile`, `soxr`, and `swift-f0`, the `rmvpe.onnx` weights, and a vocal stem made with `audio-separator`.

## License

MIT
