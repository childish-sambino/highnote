"""Check that takes line up with the song and with each other, without anyone singing.

Each take in a session trace has a `clock` line (where in the song the first tap sample after `play` falls),
`position` lines (Music's own reading once a second), and a `takeEnd` line (the song's position when Music
paused). This prints those cross-checks per take. Then, for every two takes of the same song that covered
the same stretch, it slides one take's melody line against the other's in song time and reports the lag that
fits best. Two takes of one song agree on where its notes fall, so the lag is the clocks' disagreement.

A positive lag means the later take places the same note that many milliseconds later in song time than the
earlier take does. Takes on the same output device must agree within 15 ms, or the script exits with status 1.
Takes on different devices are printed and not judged.

With `--melody melody.json`, each take is also lined up with the song's learned melody, the way the app does it
after a take: the take's own melody line slid against the stored line from -200 to +200 ms. That shift, delta,
is how far the take's song time is behind the stored song's (stored song time = take song time + delta). The
poll offset (Music's own reading minus the take's song time) shifts by the same amount, so with delta taken out
it is one number per output device, whatever the take's clock error was. Polls are independent of the lag
search, which is why the two agree only when both are right. For takes on one device, the script exits 1 when:
  - a take's aligned offset is more than 15 ms from the device's median, or
  - two takes' live-vs-live lag differs from delta_i - delta_j by more than 5 ms.
The shift over each half of a take is printed too, so a seam in the learned line shows as halves that disagree.
It is not judged. The app's own result for each take is printed beside the script's, and a take the app found no
lag for was graded on the song's clock.

usage: clock_check.py [--melody melody.json] [--threshold 0.2] [trace.jsonl ...]
(every trace from the last 3 hours when none are given)
"""

import argparse
import bisect
import json
import math
import statistics
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

SESSIONS = Path.home() / "Library/Application Support/Highnote/Sessions"
RECENT = timedelta(hours=3)
LIMIT_MS = 15
SKIP_S = 1.5
MIN_OVERLAP_S = 6
MIN_FRAMES = 300
LAG_RANGE_MS = 200
MAX_RTT_S = 0.05
MAX_NEIGHBOR_GAP_S = 0.012
CENTS_CAP = 200
MELODY_LIMIT_MS = 15
PAIR_LIMIT_MS = 5
# The app lines a take up over at most this much of its line.
MELODY_WINDOW_S = 90
FRAME_S = 0.01


def started(path):
    """The session's start from its header line, or None when it can't be read."""
    try:
        with path.open() as file:
            header = json.loads(file.readline())
        return datetime.fromisoformat(header["started"].replace("Z", "+00:00"))
    except (OSError, ValueError, KeyError):
        return None


def default_files():
    cutoff = datetime.now(timezone.utc) - RECENT
    found = [(when, path) for path in SESSIONS.glob("*.jsonl") if (when := started(path)) and when >= cutoff]
    return [path for _, path in sorted(found)]


def load_takes(path):
    rows = [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
    clocks = sorted((r for r in rows if r["type"] == "clock"), key=lambda r: r["t"])
    ends = sorted((r for r in rows if r["type"] == "takeEnd"), key=lambda r: r["t"])
    positions = [r for r in rows if r["type"] == "position"]
    aligned = sorted((r for r in rows if r["type"] == "aligned"), key=lambda r: r["t"])
    statuses = [r for r in rows if r["type"] == "status"]
    target = sorted(
        (tuple(point) for r in rows if r["type"] == "target" for point in r["points"]), key=lambda p: p[0])
    times = [t for t, _ in target]

    takes = []
    for i, clock in enumerate(clocks):
        next_start = clocks[i + 1]["t"] if i + 1 < len(clocks) else float("inf")
        end = next((e for e in ends if clock["t"] <= e["t"] < next_start), None)
        stop = end["t"] if end else min(next_start, times[-1] if times else clock["t"])
        low = bisect.bisect_left(times, clock["t"])
        high = bisect.bisect_right(times, stop)
        line = [(clock["song"] + (t - clock["t"]), midi) for t, midi in target[low:high]]
        status = min(statuses, key=lambda s: abs(s["t"] - clock["t"]), default=None)
        offsets = [
            (p["song"] - (clock["song"] + (p["t"] - clock["t"]))) * 1000
            for p in positions
            if clock["t"] <= p["t"] <= stop and p["rtt"] <= MAX_RTT_S
        ]
        takes.append({
            "file": path.name,
            "device": status["output"] if status else "unknown",
            "duration": clock["duration"],
            "start": clock["song"],
            "end": clock["song"] + (stop - clock["t"]),
            "line": line,
            "zeros": end.get("leadingZeros") if end else None,
            "paused": end.get("paused") if end else None,
            "ended": end["song"] if end else None,
            "offsets": offsets,
            "aligned": next((a for a in aligned if clock["t"] <= a["t"] < next_start), None),
        })
    return takes


def describe(index, take):
    parts = [f"song {minutes(take['start'])} to {minutes(take['end'])} of {minutes(take['duration'])}"]
    if take["zeros"] is not None:
        parts.append(f"leading zeros {take['zeros'] * 1000:.0f} ms")
    if take["paused"] is not None and take["ended"] is not None:
        parts.append(f"paused minus song {(take['paused'] - take['ended']) * 1000:+.0f} ms")
    offsets = take["offsets"]
    if offsets:
        spread = ""
        if len(offsets) >= 2:
            quartiles = statistics.quantiles(offsets, n=4)
            spread = f", half-IQR {(quartiles[2] - quartiles[0]) / 2:.0f} ms"
        parts.append(f"position minus song {statistics.median(offsets):+.0f} ms{spread} ({len(offsets)} polls)")
    return f"take {index} ({take['file']}, {take['device']}): " + "; ".join(parts)


def minutes(seconds):
    return f"{int(seconds) // 60}:{seconds % 60:04.1f}"


def best_lag(earlier, later, span=None, max_span=None):
    """(lag in ms, frames, mean cents) for the lag that fits best, or None without enough overlap.

    `span` limits the song times of `earlier` that are scored to (low, high), and `max_span` to that many seconds
    from where the overlap starts."""
    low = max(earlier["start"], later["start"]) + SKIP_S
    high = min(earlier["end"], later["end"])
    if span:
        low, high = max(low, span[0]), min(high, span[1])
    if max_span:
        high = min(high, low + max_span)
    if high - low < MIN_OVERLAP_S:
        return None
    frames = [(s, a) for s, a in earlier["line"] if a is not None and low <= s <= high]
    times = [s for s, _ in later["line"]]
    values = [a for _, a in later["line"]]

    best = None
    for lag_ms in range(-LAG_RANGE_MS, LAG_RANGE_MS + 1):
        lag = lag_ms / 1000
        total = 0.0
        count = 0
        for s, a in frames:
            at = s + lag
            index = bisect.bisect_left(times, at)
            if index == 0 or index == len(times):
                continue
            t0, t1 = times[index - 1], times[index]
            m0, m1 = values[index - 1], values[index]
            if m0 is None or m1 is None or t1 - t0 > MAX_NEIGHBOR_GAP_S:
                continue
            b = m0 if t1 == t0 else m0 + (m1 - m0) * (at - t0) / (t1 - t0)
            total += min(abs(((a - b) * 100 + 600) % 1200 - 600), CENTS_CAP)
            count += 1
        if count < MIN_FRAMES:
            continue
        mean = total / count
        if best is None or mean < best[2] or (mean == best[2] and abs(lag_ms) < abs(best[0])):
            best = (lag_ms, count, mean)
    return best


class BadMelody(Exception):
    pass


def is_number(value):
    """A real, finite number. A bool is not one, though Python counts it as an int, and neither is an int too big for a
    float."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False


def shown(value):
    """`value` as a short piece of text, since a bad file can hold anything."""
    text = repr(value)
    return text if len(text) <= 40 else text[:37] + "..."


def load_melody(path, threshold):
    """The stored line as a pseudo-take, after checking the file the way the app does. Every number is checked before
    it is compared or used, so a file with text where a number belongs is a bad melody and not a traceback."""
    try:
        data = json.loads(path.read_text())
        duration, spans, frames = data["duration"], data["learned"], data["frames"]
        version = data["version"]
    except (OSError, ValueError, KeyError, TypeError, RecursionError) as error:
        raise BadMelody(f"{path.name} isn't a learned melody ({type(error).__name__})")
    if not is_number(version) or version != 1:
        raise BadMelody(f"{path.name} is version {shown(version)}, and this script reads version 1")
    if not is_number(duration) or not 10 < duration <= 14_400:
        raise BadMelody(f"the duration {shown(duration)} isn't one a song has")
    if not isinstance(frames, list) or len(frames) != math.ceil(duration * 100):
        raise BadMelody(f"{len(frames) if isinstance(frames, list) else 0} frames don't fit {duration} s")
    if not isinstance(spans, list):
        raise BadMelody("the learned spans aren't a list")
    previous_end = 0.0
    for span in spans:
        if not (isinstance(span, list) and len(span) == 2 and all(is_number(x) for x in span)):
            raise BadMelody(f"a learned span {shown(span)} isn't [start, end]")
        start, end = span
        if not previous_end <= start < end <= duration + 0.01:
            raise BadMelody(f"the learned span {shown(span)} is out of order or outside the song")
        previous_end = end

    learned = [False] * len(frames)
    for start, end in spans:
        for k in range(math.ceil(start / FRAME_S - 1e-6), min(len(frames), math.ceil(end / FRAME_S - 1e-6))):
            learned[k] = True
    line = []
    voiced = 0
    for k, frame in enumerate(frames):
        midi = None
        if frame is not None:
            if not (
                isinstance(frame, list) and len(frame) == 2 and all(is_number(x) for x in frame)
                and 0 <= frame[0] <= 200 and 0 < frame[1] <= 1.001
            ):
                raise BadMelody(f"frame {k} {shown(frame)} isn't [midi, peak]")
            if learned[k] and frame[1] > threshold:
                midi = frame[0]
                voiced += 1
        line.append((k * FRAME_S, midi))
    return {"start": 0.0, "end": duration, "duration": duration, "line": line, "voiced": voiced, "learned": spans}


def melody_shift(take, stored):
    """(delta in ms, frames, cents, first half, second half) for a take against the stored line, or None."""
    whole = best_lag(take, stored, max_span=MELODY_WINDOW_S)
    if whole is None:
        return None
    low = max(take["start"], stored["start"]) + SKIP_S
    high = min(low + MELODY_WINDOW_S, take["end"], stored["end"])
    mid = (low + high) / 2
    return (*whole, best_lag(take, stored, span=(low, mid)), best_lag(take, stored, span=(mid, high)))


def check_melody(takes, melody):
    """Prints each take against the learned line and returns the shifts by take number, and whether any failed."""
    shifts = {}
    failed = False
    print(
        f"learned line: {minutes(melody['duration'])} long, {len(melody['learned'])} learned stretches, "
        f"{melody['voiced']} voiced frames")
    for index, take in enumerate(takes, 1):
        if abs(take["duration"] - melody["duration"]) > 0.01:
            continue
        found = melody_shift(take, melody)
        app = take["aligned"]
        if found is None:
            print(f"take {index} vs learned line: no lag, not enough of the take's line falls on learned voiced frames")
        else:
            delta, frames, cents, first, second = found
            shifts[index] = delta
            offsets = take["offsets"]
            offset = f"{statistics.median(offsets) - delta:+.0f} ms" if offsets else "unknown (no polls)"
            print(
                f"take {index} vs learned line: runs {delta:+.0f} ms over {frames} frames (mean {cents:.0f} cents); "
                f"aligned position offset {offset}")
            if first and second:
                print(f"  first half {first[0]:+.0f} ms over {first[1]} frames, second half {second[0]:+.0f} ms over {second[1]}")
        if app is None:
            continue
        if app.get("lag") is None:
            print(
                f"  the app found no lag it could trust ({app.get('frames', 0)} readings), so it graded take {index} "
                "on the song's clock")
        else:
            print(f"  the app measured {app['lag'] * 1000:+.0f} ms over {app['frames']} frames (mean {app['cents']:.0f} cents)")

    # The aligned offsets of one device's takes should be one number.
    by_device = {}
    for index, delta in shifts.items():
        offsets = takes[index - 1]["offsets"]
        if offsets:
            by_device.setdefault(takes[index - 1]["device"], []).append((index, statistics.median(offsets) - delta))
    for device, aligned in by_device.items():
        if len(aligned) < 2:
            continue
        middle = statistics.median(value for _, value in aligned)
        for index, value in aligned:
            if abs(value - middle) > MELODY_LIMIT_MS:
                print(
                    f"take {index}: aligned position offset {value:+.0f} ms is more than {MELODY_LIMIT_MS} ms from "
                    f"the {middle:+.0f} ms of the takes on {device}")
                failed = True
    return shifts, failed


def main():
    parser = argparse.ArgumentParser(description="Check that takes line up with the song and with each other.")
    parser.add_argument("traces", nargs="*", type=Path)
    parser.add_argument("--melody", type=Path, help="a song's melody.json, to line each take up with it")
    parser.add_argument("--threshold", type=float, default=0.2, help="the voicing threshold of the stored line")
    args = parser.parse_args()
    if not is_number(args.threshold) or not 0 < args.threshold <= 1:
        parser.error("--threshold is a salience between 0 and 1")

    melody = None
    if args.melody:
        try:
            melody = load_melody(args.melody, args.threshold)
        except BadMelody as error:
            print(f"can't use the melody: {error}")
            return 2

    files = args.traces or default_files()
    takes = []
    for path in files:
        takes += load_takes(path)
    if not takes:
        print(f"no takes in {', '.join(path.name for path in files) or 'any trace from the last 3 hours'}")
        return 0

    for index, take in enumerate(takes, 1):
        print(describe(index, take))

    failed = False
    shifts = {}
    if melody:
        shifts, failed = check_melody(takes, melody)
        if not shifts:
            print("No take in these traces of this song has enough voiced overlap with the learned line.")

    compared = False
    for i, earlier in enumerate(takes, 1):
        for j, later in enumerate(takes[i:], i + 1):
            if abs(earlier["duration"] - later["duration"]) > 0.01:
                continue
            result = best_lag(earlier, later)
            if result is None:
                continue
            compared = True
            lag_ms, frames, cents = result
            same = earlier["device"] == later["device"]
            device = earlier["device"] if same else f"{earlier['device']} vs {later['device']}"
            print(
                f"take {i} vs take {j} ({device}): the later take runs {lag_ms:+.0f} ms over {frames} frames "
                f"(mean difference {cents:.0f} cents)")
            if same and abs(lag_ms) > LIMIT_MS:
                print(f"  more than {LIMIT_MS} ms apart on the same device")
                failed = True
            if same and i in shifts and j in shifts:
                # The later take's song time is the earlier's plus the lag, and each is the stored song's minus its own delta.
                expected = shifts[i] - shifts[j]
                print(f"  the learned line says {expected:+.0f} ms")
                if abs(lag_ms - expected) > PAIR_LIMIT_MS:
                    print(f"  more than {PAIR_LIMIT_MS} ms from what the learned line says")
                    failed = True
    if not compared:
        print("Need two takes of the same song covering the same 6 s.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
