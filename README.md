# <img src="docs/icon.png" width="44" alt="" /> Highnote

A macOS app that grades your singing while a song plays in Apple Music. It listens to the song and to your mic, shows your pitch against the singer's as you go, and gives you a score, a grade, and pointers when the song ends.

Wear headphones, so the mic hears only you.

| Singing a take | The report card | Learning a song |
|---|---|---|
| <img src="docs/screenshots/take.png" width="270" alt="The take lane: the song's melody as blue bars, the singer's voice as an amber line, and the notes sung in tune filled mint, with the lyric line above" /> | <img src="docs/screenshots/report.png" width="270" alt="The report card: each part of the song with its share in tune, advice for the selected part, and a plot of the singer's line over the song's notes" /> | <img src="docs/screenshots/learning.png" width="270" alt="The learning panel: the melody learned so far drawn across the song's length, the stretch being worked out, and the time left" /> |

The screenshots show a made-up song, drawn by the `highnote-screens` tool described under [Screens](#screens).

## Status

Early. Highnote runs takes. A take plays the song in Music from the start while both pitch lines draw live on one scrolling lane: your voice from the built-in mic as an amber line, and the song's vocal melody, read from what Music is playing, as a blue band exactly one semitone tall, which is the width of what counts as in tune. The window goes dark while a take or a listen runs, and follows the system appearance the rest of the time. Highnote listens only during a take, and each take keeps a clock that ties every reading to its place in the song. The lyric line being sung shows above the lane, and when the take ends a report card grades each part of the song. Pick a part to practice it again with a short run-up, and see how it compares with your earlier tries. Highnote also learns each song's melody from the vocal alone, by playing the song once with Music muted, and grades and draws the plots against that clean line.

## Build and run

You need Xcode 16 or later and macOS 15.

1. Convert the model. This downloads the pinned RMVPE weights, converts them to Core ML, checks the result against the ONNX model, and installs it under `~/Library/Application Support/Highnote/Models`:

   ```
   uv venv --python 3.12 tmp/model-venv
   uv pip install --python tmp/model-venv/bin/python -r scripts/requirements.txt
   tmp/model-venv/bin/python -I scripts/convert_rmvpe.py
   ```

   Pass `--wav clip.wav` (repeatable) to check the conversion on your own recordings too.

2. Build the app and open it:

   ```
   ./build-app.sh
   open .build/Highnote.app
   ```

3. Pick a song in Music and put on headphones. Press Start Take, and allow the prompt to control Music. Also allow the Microphone prompt, and allow System Audio Recording under System Settings > Privacy & Security > Screen & System Audio Recording.
4. Highnote pauses Music, moves to the start of the song, opens the mic, and plays. Sing. Press Stop or Space, or pause or skip in Music, to end the take. Highnote pauses Music when you press Stop or quit.
5. Open Timing… in the status bar and drag Extra delay until the start of each note you sing lines up with the song's.
6. Always launch the bundle with `open`, never `swift run`. Without the bundle's usage strings, macOS ends the app when it asks for the microphone.

When Music has a song loaded but is stopped rather than paused, Start Take plays it for a moment first, so there is a position to move. You may hear a short blip from the start of the song.

`build-app.sh` signs with your Apple Development identity when you have one, so the permissions you grant survive rebuilds. Without one it signs ad hoc, and macOS asks again after each build.

The app's icon is drawn in `Resources/AppIcon.svg`. After changing it, run `scripts/make-icon.sh` (it needs `rsvg-convert`, from `brew install librsvg`) to rebuild the committed `Resources/AppIcon.icns` that `build-app.sh` copies into the app.

## The report card

When a take ends, Highnote splits the song into parts of about 10 to 25 seconds, using the line times of its synced lyrics, and grades each part you sang all the way through. The list on the left starts with a sentence about the take, which praises only a full run with a part that went well. Under it come the parts weakest first, so the top one is the best thing to practice, then the parts Highnote couldn't hear or found no melody for, and last the parts no take has covered yet, under Not Sung Yet. Each part in the list shows:

- One number, "20% in tune", with a small band beside it that fills as far as the number. It is how much of what Highnote heard was within half a semitone (50 cents) of the song's melody. An octave up or down counts as on pitch.
- "Heard you 61%" in quieter type under it: how much of the part Highnote heard you sing.

Pick a part to see it on the right. Its heading and time range come first, then a grade word from the in-tune share: "Spot on" at 70% or more, "Close" at 50%, "Getting there" at 30%, and "Let's work on this one" below that. A plain sentence says which way you ran and by how much, such as "Your notes sat about a half step low, so aim a little higher.", sized to the median offset and left out when it is under 20 cents. A part with two or more tries graded against the same line lists them: "Tries so far: 4%, 20%, 19% in tune".

Under the buttons, a plot draws that try on a dark panel in either appearance: each note of the song as a flat blue bar one semitone tall, with a thin blue line joining the bars where the melody slides or scoops between notes, mint on the bars and the lines where you were in tune, and your line in amber, which leaves out short misreads of the pitch detector that jump an octave or more away and straight back. The first words of each lyric line run along the bottom. A short window says "Scroll for the rest of the plot" when the plot runs below it. A table lists every try of the part in four columns, In Tune, Heard You, When, and Take. With a wide window it sits beside the part's lyric lines.

A part where Highnote heard you less than a quarter of the time reads "Couldn't hear you well here" instead of a low grade, and a part with no melody to compare against reads "No melody to grade". A song with no synced lyrics is split into 15-second parts instead, which are labeled by their times.

`highnote-lyrics` shows how a song's lyrics will be split, and prints counts and times only, never lyrics:

```
swift build
.build/debug/highnote-lyrics "<track name>" "<artist>" "<album>" <duration in seconds>
```

## Practicing a part

Pick a part on the report card and press Practice This Part. Highnote starts Music 3 seconds before the part, plays it, and pauses about a second after it ends. While it plays, the header names the part and counts "Starts in 3", then the time through the part. When the take is over, a banner says how the try went against your last graded one, working from the whole percents it shows, and the table lists every take of the part. Click a row to plot that take. When there is a banner, the button reads Try It Again and plays the part once more, and Next Part moves on to the next one in the list. Music has to have the same song loaded, or the button says to switch back. A try that stops before the part ends isn't graded and says so, and a retry never plays past the end of the song.

Highnote keeps a history for each song in `~/Library/Application Support/Highnote/Songs/<song id>/`:

- `history.json` holds the song's parts, which are fixed at its first take so grades stay comparable, and each take's results. Each result says whether it was graded against the song's line on the mix or against its learned melody, and a take graded against the melody keeps the shift in song time that lined it up. It holds numbers and the song's title, artist, and album, never lyrics.
- `takes/<take id>.json` holds that take's two pitch lines in song time. It is numbers only, never audio. A full run takes about 1 MB and a practice run about 70 KB, and nothing is pruned.
- `lyrics.json` is the cached lyrics from LRCLIB.
- `melody.json` is the song's learned melody, described under "Learning a song".

Open Highnote with the song selected in Music and its report card comes back. With nothing loaded in Music, it shows the song saved most recently. To reset a song, quit Highnote and delete its folder. A history file that is damaged, hand-edited into numbers that make no sense, or over 16 MB is renamed `history.corrupt.<date and time>.json`, and the song starts a new history. Those copies are kept until you delete them. A history file that exists but can't be opened, such as one with its permissions removed, is never replaced: the take still runs and shows its grades, says it wasn't saved, and nothing is written for that song until the file opens again.

## Keyboard

- **Space** presses the run button you can see: Start Take on the idle screen and over the report card, and Stop during a take or a listen. It does nothing while Highnote waits for permission, gets Music ready, or grades a take, and it does nothing while Timing… is open, since that is a window of its own.
- **Return** presses Practice This Part. Right after you practice a part, when the try can be compared with an earlier graded one and a banner says how it went, the same button reads Try It Again.
- **Up and Down** move through the parts. The list has focus when a report comes up, and Tab moves on to Practice This Part, then Next Part, then the tries table.
- The **Take** menu has Start Take, Stop (⌘.), Practice This Part, Next Part, Sing Now Instead, and Finish Learning, and each is dimmed unless it applies.
- The **View** menu has Bigger Lyrics (⌘+), Smaller Lyrics (⌘−), and Default Lyric Size (⌘0). The size is kept between launches.

## Learning a song

The first time you press Start Take on a song Highnote hasn't learned, it plays the song once with Music muted, to learn its melody. The window goes dark, the header shows Mic off and Stop, and a panel says "Learning this song". The panel is a picture of the whole song, left to right, with 0:00 and the song's length under its two ends. A faint line runs across the stretches still to learn, and a marker shows the point the listen has reached. Highnote learns in pieces of a minute, so the melody trails the marker: the stretch it has heard and not learned yet is a quiet band with a dashed line drifting toward the marker (still when Reduce Motion is on). On a first listen the strip holds only that band for the first minute or so, and says "The melody appears here about a minute at a time." Then the melody's register fills in as one smooth line of gentle hills where Highnote has learned it, higher where the song goes up and lower where it comes down, and stops where learning stops. One line under the strip's right end gives the time left, such as "2:03 left", which counts down. It reads "Starting…" before the first tick, and the header says "Wrapping up…" once the listen is stopping. Your microphone stays off, nothing records your voice, and the song itself is never written to disk: the audio the tap hears stays in memory while Highnote separates the vocal, and is dropped once it has been processed. Music is muted for the whole listen, so the panel says "If you can hear the song, Music isn't muted. Press Stop." in case it isn't. A song that is learned shows the same line above Start Take on the idle screen.

- **Sing Now Instead** stops the listen and starts the take you asked for. Highnote keeps what it has heard so far, and that take learns the rest from its own audio. The panel says so beside the button. The button goes away while the listen wraps up.
- **Stop** at any point keeps what was learned so far. **Finish Learning** then plays only the parts that aren't learned yet, still muted. Each starts 12 seconds early and goes on 12 seconds past the part, so the model has song to hear on both sides and Highnote can line the new line up with what it learned before. Parts less than 24 seconds apart are one listen, so no stretch plays twice. The button and the panel both count the time the listens play, run-ups and tails included, so the panel counts down from the number on the button. "All set!" shows once the whole song is learned, which is a few seconds after the listen ends, and a song with parts still missing offers Finish Learning instead.
- A listen only starts when the vocal model is ready, and one that is under way ends if the model stops being usable. Otherwise a listen would mute Music and learn nothing.
- A take, or a practice of one part, on a song with parts that aren't learned yet learns them from its own audio when it ends. The learner holds off while a take runs and works while the report card is up. While it works on a song, that song's Finish Learning button waits, and each part still graded against the mix says "Checking against the clean melody…".
- A take on a song whose melody covers a part is graded against the melody. Highnote first lines the take up with it: it slides the take's own line on the mix against the melody, up to 0.2 s either way, and uses the shift when one fits clearly better than every other. When none does, as in a short take or a held note, the take is graded as Music's clock placed it, which can be off by up to about 50 ms, and the report says so. The take's trace line `aligned` says which happened.
- When a song's melody comes to cover a part that was graded against the mix, including parts from takes before Highnote learned melodies, that part is graded again against the melody from the readings the take saved. A part is regraded once, and a take whose readings are gone keeps its grade. A grade against the mix is never compared with one against the melody: "better than your last try" looks only at tries graded the same way.
- A take that plays any learned stretch draws the learned notes ahead of the playhead. The playhead moves to 40% of the lane, which leaves 3.6 s of the song to come, and the learned line replaces the take's own line wherever the melody has the song. Where it hasn't, and on a song with nothing learned, the lane draws the take's own line on the mix with the playhead where it always was. The take starts on Music's clock, and once a second Highnote slides the take's last 20 s of its own line against the melody. When two of those, a second apart, agree within 4 ms, the drawn notes ease toward that shift by at most 5 ms every 100 ms, so the line never jumps. Grading and saving use the shift measured over the whole take after it ends. When a take ends early, the notes ahead of the playhead end where the audio it heard does, and the playhead stays put.
- Without the vocal model, a take is graded against the song's line on the mix wherever the melody doesn't reach, and the window says so until the model is ready.
- The mute only lasts while Highnote is reading the tap. If Highnote crashes or is force-quit mid-listen, Music becomes audible and keeps playing. That is harmless: pause it by hand.
- When Music was stopped rather than paused, the listen starts with the same short blip a take has.

What is saved is `melody.json` in the song's folder, next to `history.json`. It holds numbers only: for every 10 ms of the song, a note and how sure the model was, and the stretches that are learned. A 10-minute song takes about 0.5 MB. A file that is damaged, hand-edited into numbers that make no sense, or over 32 MB is renamed `melody.corrupt.<date and time>.json`, and the song counts as not learned. Every frame the model found a note in is stored with its strength, so a stricter or looser cutoff (see Tuning) can be applied without learning the song again.

## Vocal model

Highnote can read a song's melody from the vocal alone, which keeps guitars and drums out of it. It separates the vocal with HTDemucs, running through Core ML, and then runs RMVPE on the result. The model is a Core ML conversion of Meta's HTDemucs at [slaughters85j/htdemucs-coreml](https://huggingface.co/slaughters85j/htdemucs-coreml), pinned to commit `a914c0702e346a969b1099991f93b3fceb1d38fd`. It is a 287 MB download (SHA-256 `753276a6bfe2013cf3b03ab33fd038cb6138e0d933ce985724d7cf385df66a98`) that installs as a 405 MB compiled model next to the RMVPE model. The download resumes where it stopped, retries on network errors, checks the hash, and deletes the file when it doesn't match. Only one download runs in a folder at a time: a second one waits for the first, then finds the model installed.

`highnote-melody` runs the same capture, excerpt, separation, and RMVPE path over any local audio file, and prints one `seconds,midi,peak` line per 10 ms. Its summary on stderr holds counts and times only, and nothing it does leaves the machine except the model download:

```
swift build -c release --product highnote-melody
.build/release/highnote-melody --download song.wav > melody.csv
```

`--download` fetches the vocal model when it is missing. `--threshold` sets the peak a frame needs to count as voiced (0.2 by default), `--units all|gpu|cpu` picks where Core ML runs the model, and `--memory` prints the process's memory footprint to stderr.

What it costs on an M2 with 24 GB, measured with a 4.5 minute song:

- Separation and melody take about 8 seconds per minute of audio.
- The first load, which includes Core ML's first use of the model, takes about 6 seconds. Later loads take about 1.5 seconds.
- The process's resident memory peaks near 1 GB. Its peak memory footprint, which counts what the GPU holds for it, is about 5 GB, and the same for a 75 second clip. Releasing the separator brings the footprint back to about 0.3 GB within a few seconds. Running on the GPU alone or with preallocated outputs didn't lower it.
- Core ML keeps a cache of the specialized model under `~/Library/Caches`, and each program that loads the model builds its own, about 1.2 GB for the app. Running the tests with the model installed leaves about 800 MB under `~/Library/Caches/swiftpm-testing-helper`. Delete any of them whenever you like, and the next load rebuilds it.
- While Highnote learns, its footprint peaks near 5 GB. A few seconds after the learner goes idle it lets go of the vocal model, and the footprint comes back down.

`scripts/melody_check.py` scores the command's output against reference lines and a Python run of the same pipeline, and exits 1 when the Swift line misses its gates. Its docstring lists them.

## Tuning

The song's pitch counts as voiced when RMVPE's salience peaks above 0.03. A higher value shows fewer notes in instrumental passages:

```
defaults write io.github.childish-sambino.highnote voicingThreshold -float 0.05
```

Reopen Highnote after changing it.

The learned line has its own cutoff, the salience peak a stored note needs to count as voiced. It is 0.2 by default, and it can be 0.03 to 0.9:

```
defaults write io.github.childish-sambino.highnote learnedVoicingThreshold -float 0.2
```

Stored lines are read with the new cutoff the next time Highnote opens a song, with no relearning.

The status bar holds only the mic's state and Timing…. To add the mic, Music, and model status, how long the pitch model takes per update, and how far the song's line trails now, and to keep the bar on screen during takes, set `showTelemetry`. Highnote reads it when it launches, so reopen it after changing it:

```
defaults write io.github.childish-sambino.highnote showTelemetry -bool YES
```

To try it for one launch, open the app with `open .build/Highnote.app --args -showTelemetry YES`.

## Clock check

Each take pairs the song position Music reports while paused with the first sound the tap hears after `play`. Two takes of the same stretch of the same song should therefore put each note at the same song time. `scripts/clock_check.py` slides one take's melody line against another's and reports how far apart they land. It needs no singing, only Music, headphones, and a song with singing from 0:30 to 1:30:

1. Quit Highnote, then open it with `open .build/Highnote.app --args -takeStartSeconds 30`.
2. Do two takes of about 45 seconds each. Press Stop to end each.
3. Quit, and open Highnote normally. Do one take from 0:00 to about 1:15.
4. Switch the output to AirPods, quit, open Highnote with `-takeStartSeconds 30` again, and do one more take.
5. Run `python3 -I scripts/clock_check.py`. It reads the traces from the last 3 hours, prints each take's cross-checks, and exits with status 1 when two takes on the same output device disagree by more than 15 ms.

Practice runs work as takes of the same stretch too: practice one part three times without singing, then run `clock_check.py`. The three should agree within 15 ms.

Once a song is fully learned, `--melody` also lines each take up with its stored line, the way Highnote does after a take:

```
python3 -I scripts/clock_check.py --melody ~/Library/Application\ Support/Highnote/Songs/<song id>/melody.json
```

For each take it prints the shift that fits best, the shift over each half of the take, and the app's own `aligned` result, and a take the app couldn't line up says it was graded on the song's clock. The shift is how far the take's song time is behind the stored song's. With it taken out, Music's own position readings give one number per output device. It exits 1 when a take on one device is more than 15 ms from that device's median, or when two takes' live lag differs from the difference of their shifts by more than 5 ms. `--threshold` sets the cutoff of the stored line, 0.2 by default. A melody file that is damaged, such as one with text where a number belongs, is named as the problem and the script exits 2.

`-takeStartSeconds` sets where each take starts in the song, in seconds. It needs session traces on, which is the default.

## Session traces

Highnote saves each session's pitch readings, yours and the song's, to `~/Library/Application Support/Highnote/Sessions/` as JSON Lines. The files hold numbers only, never audio. `scripts/session_report.py` summarizes the newest one, and takes add `clock`, `position`, and `takeEnd` lines for `scripts/clock_check.py`, and a take on a song with a learned melody adds an `aligned` line with the shift it found, or none. To stop saving them:

```
defaults write io.github.childish-sambino.highnote sessionTraces -bool false
```

## Smoke test

`scripts/smoke.sh` builds the app and launches it twice in the background, never in front, so it sends Music nothing. A plain launch must leave the microphone closed. A launch with `-listenAtLaunch YES` opens the mic, and the tap when it can, with no take and no control of Music, and must open the mic once and read it. It runs until quit, so it also works as a way to watch the lane without a take. Both runs save no session trace, and the second needs the microphone permission already granted.

## Screens

`highnote-screens` draws every screen of the window to PNG files without running the app, so a change to a view can be seen in seconds. It builds each screen from made-up state, a song called Lantern Weather by The Placeholder Band, or, with `--stored`, from a song folder on disk, which it only reads, and draws it offscreen. It never opens the microphone, never sends Music an Apple Event, never shows or activates a window, and writes nothing but the PNGs.

```
swift run highnote-screens --out tmp/screenshots/latest
```

Each file is `<out>/<appearance>/<size>/<state>.png`, and `<out>/sheet-<appearance>-<size>.png` holds every state of one appearance and size at a quarter of the scale, with each name under it. `tmp/` is ignored by git. The sizes are half (850 by 872 points), full (1500 by 872), and short (850 by 492). The flags are:

- `--out DIR` sets the folder, `tmp/screenshots/latest` by default.
- `--only TEXT` renders the states whose name contains the text.
- `--sizes half,full,short` and `--appearances light,dark` pick sizes and appearances.
- `--stored SONG_FOLDER` renders the report of the newest take in a folder under `~/Library/Application Support/Highnote/Songs/`, one state per part named `part-<id>`, with the song renamed and each lyric line named by its place so no title or lyrics appear. It prints how each part's plot was split into notes and moves. `--take ID` picks another take.
- `--keys` sends Space, Return, and the Down arrow into offscreen windows and checks which actions each one asked for, printing PASS or FAIL for each.
- `--transitions` walks one window from idle into a take and back, in both system appearances, and checks that the stage is dark and the desk follows the system.
- `--bench` times the lane's work for one frame on a 600 second song, and checks that the lane reads the learned notes once per take and that the learned-melody overview is built only when what it shows changes. Run it as `swift run -c release highnote-screens --bench` to hold it to its budget of 1 ms per frame, since a debug build is about 20 times slower. It also prints how long the report plot of one part takes to build.

A render fails, and the run exits with status 1, when every pixel of an image is one color.

## The spike

`highnote-tap` records what Music is playing through a Core Audio process tap:

```
swift build
.build/debug/highnote-tap --muted tmp/clip.wav 75
```

Music has to be playing, since the tap delivers nothing while it's paused. `--muted` silences Music's own output during the capture. The first run asks for system audio recording permission for the app that launched it.

`spike/eval_live_pitch.py` scores RMVPE reading the full mix, hearing only the audio up to now, against SwiftF0 on an isolated vocal stem of the same clip. It needs `librosa`, `onnxruntime`, `soundfile`, `soxr`, and `swift-f0`, the `rmvpe.onnx` weights, and a vocal stem made with `audio-separator`.

## Credits

- Synced lyrics come from [LRCLIB](https://lrclib.net), fetched while you use the app and cached on your Mac. None are stored in this repository.
- [RMVPE](https://arxiv.org/abs/2306.15412) reads the song's vocal melody. Its code is Apache-2.0.
- Vocal isolation uses HTDemucs (Meta, MIT, https://github.com/facebookresearch/demucs) through a Core ML conversion published at https://huggingface.co/slaughters85j/htdemucs-coreml (MIT), downloaded on first use and checked against a pinned SHA-256.
- The model definition in `scripts/rmvpe_model.py` and the weights come from [Retrieval-based-Voice-Conversion-WebUI](https://github.com/RVC-Project/Retrieval-based-Voice-Conversion-WebUI), under the MIT license.

## License

MIT
