"""Summarize a Highnote session trace: how much of the time each line had a pitch, where the singer's line
broke up or jumped an octave, and how close the singer was to the song.

usage: session_report.py [trace.jsonl]    (the newest trace when no path is given)
"""

import bisect
import json
import statistics
import sys
from pathlib import Path

SESSIONS = Path.home() / "Library/Application Support/Highnote/Sessions"
NOTES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
MATCH_WINDOW_S = 0.03
BLOCK_S = 10


def note(midi):
    nearest = round(midi)
    return f"{NOTES[nearest % 12]}{nearest // 12 - 1}"


def load(path):
    tracks = {"singer": [], "target": []}
    statuses = []
    header = {}
    for line in path.read_text().splitlines():
        row = json.loads(line)
        if row["type"] == "session":
            header = row
        elif row["type"] == "status":
            statuses.append(row)
        elif row["type"] in tracks:
            tracks[row["type"]] += [tuple(point) for point in row["points"]]
    return header, tracks, statuses


def describe(points):
    voiced = [midi for _, midi in points if midi is not None]
    if not voiced:
        return f"{len(points)} readings, none with a pitch"
    return (
        f"{len(voiced) / len(points):.0%} of {len(points)} readings had a pitch, "
        f"median {note(statistics.median(voiced))}, range {note(min(voiced))} to {note(max(voiced))}"
    )


def differences(singer, target, input_latency, output_latency):
    """(seconds, cents) for each sung reading with a song reading within the match window, any octave."""
    heard = [(time + output_latency, midi) for time, midi in target if midi is not None]
    times = [time for time, _ in heard]
    result = []
    for time, midi in singer:
        if midi is None or not heard:
            continue
        sung = time - input_latency
        index = bisect.bisect_left(times, sung)
        nearest = min(
            (i for i in (index - 1, index) if 0 <= i < len(heard)), key=lambda i: abs(times[i] - sung))
        if abs(times[nearest] - sung) <= MATCH_WINDOW_S:
            cents = (midi - heard[nearest][1]) * 100
            result.append((sung, (cents + 600) % 1200 - 600))
    return result


def agreement(label, cents):
    if not cents:
        return f"{label}: no sung reading had a song reading beside it"
    within = lambda limit: sum(abs(c) <= limit for c in cents) / len(cents)
    return (
        f"{label}: {within(50):.0%} within 50 cents, {within(100):.0%} within 100, "
        f"median {statistics.median(cents):+.0f} cents ({len(cents)} readings, any octave)"
    )


def main():
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else max(SESSIONS.glob("*.jsonl"), default=None)
    if path is None:
        sys.exit(f"no traces in {SESSIONS}")
    header, tracks, statuses = load(path)
    singer, target = tracks["singer"], tracks["target"]
    end = max([s["t"] for s in statuses] + [0])
    print(f"{path.name}: started {header.get('started', '?')}, {end:.0f} s")
    if statuses:
        last = statuses[-1]
        print(f"{last['microphone']}, output {last['output']}, input latency {last['inputLatency'] * 1000:.1f} ms, "
              f"output latency {last['outputLatency'] * 1000:.1f} ms")
    print(f"you:  {describe(singer)}" if singer else "you:  no readings")
    print(f"song: {describe(target)}" if target else "song: no readings")

    windows = sum(s["windows"] for s in statuses)
    if windows:
        total = lambda key: sum(s[key] for s in statuses)
        print(
            f"detector: {total('quiet') / windows:.0%} too quiet, {total('unclear') / windows:.0%} unclear, "
            f"{total('voiced') / windows:.0%} voiced, {total('octaveJumps')} octave jumps, "
            f"loudest {max(s['peakDb'] for s in statuses):.0f} dB")
        floors = sorted(s["floorDb"] for s in statuses if s.get("floorDb", -120) > -120)
        if floors:
            singing = [s["peakDb"] for s in statuses if s["voiced"] > s["windows"] / 4]
            voice = f", voice about {statistics.median(singing):.0f} dB" if singing else ""
            print(f"room: about {statistics.median(floors):.0f} dB{voice}")

    input_latency = statuses[-1]["inputLatency"] if statuses else 0
    output_latency = statuses[-1]["outputLatency"] if statuses else 0
    matched = differences(singer, target, input_latency, output_latency)
    print(agreement("you against the song", [cents for _, cents in matched]))

    print(f"\n{'from':>5}  {'you voiced':>10}  {'song voiced':>11}  {'octave jumps':>12}  {'within 50c':>10}  {'median':>7}")
    start = 0
    while start < end:
        stop = start + BLOCK_S
        mine = [m for t, m in singer if start <= t < stop]
        song = [m for t, m in target if start <= t < stop]
        cents = [c for t, c in matched if start <= t < stop]
        jumps = sum(s["octaveJumps"] for s in statuses if start < s["t"] <= stop)
        share = lambda track: f"{sum(m is not None for m in track) / len(track):.0%}" if track else "-"
        close = f"{sum(abs(c) <= 50 for c in cents) / len(cents):.0%}" if cents else "-"
        middle = f"{statistics.median(cents):+.0f}" if cents else "-"
        print(f"{start:>4}s  {share(mine):>10}  {share(song):>11}  {jumps:>12}  {close:>10}  {middle:>7}")
        start = stop


if __name__ == "__main__":
    main()
