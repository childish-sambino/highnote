import Foundation

/// Every sentence the report card and the take header say.
public enum ReportCopy {
    public static func levelWord(_ level: GradeLevel) -> String {
        switch level {
        case .spotOn: "Spot on"
        case .close: "Close"
        case .gettingThere: "Getting there"
        case .workOnIt: "Let's work on this one"
        }
    }

    /// A share from 0 to 1 as a whole percent. Something that isn't a number reads as 0.
    public static func percent(_ share: Double) -> Int {
        Numeric.int(share * 100) ?? 0
    }

    public static func inTune(_ grade: SectionGrade) -> String {
        "\(percent(grade.inTune))% in tune"
    }

    /// How far off the notes sat, in words sized to the amount, and which way to aim. Nil from a median offset under the
    /// lean limit, which is on the note for a singer's purposes.
    public static func leanSentence(_ grade: SectionGrade) -> String? {
        let amount = abs(grade.medianCents)
        guard amount >= TakeScorer.leanCents else { return nil }
        let low = grade.medianCents < 0
        let side = low ? "low" : "high"
        let aim = low ? "higher" : "lower"
        switch amount {
        case ..<60: return "Your notes sat a little \(side), so aim a touch \(aim)."
        case ..<150: return "Your notes sat about a half step \(side), so aim a little \(aim)."
        case ..<250: return "Your notes sat about a whole step \(side), so aim \(aim)."
        default: return "Your notes sat more than a whole step \(side), so aim \(aim)."
        }
    }

    /// What a part's result says, in the words its detail leads with: the grade word and the in-tune number, or why
    /// there is none.
    public static func partResult(_ outcome: SectionOutcome) -> String {
        switch outcome {
        case .graded(let grade): "\(levelWord(grade.level)). \(inTune(grade))."
        case .couldntHear, .noMelody: text(for: outcome)
        case .notSung: retryNotGraded
        }
    }

    public static func heard(_ coverage: Double) -> String {
        "Heard you \(percent(coverage))% of this part"
    }

    /// The short text for a part that has no pitch grade.
    public static func text(for outcome: SectionOutcome) -> String {
        switch outcome {
        case .graded(let grade): levelWord(grade.level)
        case .couldntHear:
            "Couldn't hear you well here. Sing out a little more, or move closer to the mic, and try again."
        case .noMelody: "Highnote couldn't find the melody here, so this part isn't graded."
        case .notSung: notSungDetail
        }
    }

    public static let fixedWindowsNotice =
        "No synced lyrics found for this song, so Highnote split it into 15-second parts and grades wherever it hears a melody, instrumental parts included."

    public static func stoppedNotice(at seconds: Double) -> String {
        "You stopped at \(SongTime.clock(seconds)), so the parts after that aren't graded yet."
    }

    public static let nothingGraded =
        "Thanks for singing! Highnote couldn't hear you well enough to grade this take. Try singing a little louder or moving closer to the mic."

    public static let noMelodyToGrade =
        "Thanks for singing! The parts you finished don't have a melody Highnote can grade, so try another part of the song."

    public static func stoppedBeforeAPart(at seconds: Double) -> String {
        "You stopped at \(SongTime.clock(seconds)), before the first part finished. Start a take and sing through a part to see how it went."
    }

    /// The whole percent a part's best share has to reach for the summary to call a full run good.
    static let praisePercent = 30

    private static let nextToPractice = "The list starts with the part to practice next."

    /// What the report says about the take as a whole. Only a full run with a part that went well gets praise. With
    /// nothing graded, it says what happened instead.
    public static func summary(_ report: TakeReport) -> String {
        let graded = report.rows.compactMap { row -> (row: SectionRow, grade: SectionGrade)? in
            if case .graded(let grade) = row.outcome { return (row, grade) }
            return nil
        }
        guard let best = graded.max(by: { $0.grade.inTune < $1.grade.inTune }) else {
            if report.rows.contains(where: { if case .couldntHear = $0.outcome { true } else { false } }) {
                return nothingGraded
            }
            if report.nothingSung { return stoppedBeforeAPart(at: report.songEnd) }
            return noMelodyToGrade
        }
        let label = PartLabel.text(for: best.row.section, entries: report.lyricEntries, source: report.source)

        if case .retry = report.latestKind {
            let sung = report.rows.filter { $0.outcome != .notSung }.count
            if sung >= report.rows.count { return "You've sung every part. \(nextToPractice)" }
            return "You've sung \(sung) of \(report.rows.count) parts so far. \(nextToPractice)"
        }
        let share = percent(best.grade.inTune)
        if graded.count == 1 {
            return "Thanks for singing! Highnote graded one part, \u{201C}\(label)\u{201D}, at \(share)% in tune."
        }
        if share >= praisePercent {
            return "Nice run! \u{201C}\(label)\u{201D} went best, at \(share)% in tune. \(nextToPractice)"
        }
        return "Thanks for singing! \(nextToPractice)"
    }

    public static func noSongText(_ access: MusicAccess?) -> String {
        switch access {
        case .notAsked: "Press Start Take. Highnote asks once for permission to control Music."
        case .musicNotRunning: "Open Music and pick a song."
        case .denied: message(for: .controlDenied)
        default: message(for: .noSong)
        }
    }

    public static func message(for problem: TakeProblem) -> String {
        switch problem {
        case .musicNotRunning: "Open Music and pick a song, then press Start Take."
        case .noSong: "Pick a song in Music, then press Start Take."
        case .controlDenied:
            "Highnote needs permission to control Music. Turn it on under System Settings > Privacy & Security > Automation > Highnote > Music."
        case .musicFailed(let number): "Music didn't respond (error \(number)). Try Start Take again."
        case .noMusicAudio:
            "Highnote can't hear Music. Allow it under System Settings > Privacy & Security > Screen & System Audio Recording, then try again."
        case .couldNotSync: "Highnote couldn't line up with the song. Try Start Take again."
        case .micUnavailable(let message): "The microphone isn't available. \(message)"
        case .modelNotReady(let message): "The melody model isn't ready. \(message)"
        case .outputChanged: "The headphones changed, so the take stopped. Press Start Take to go again."
        case .differentSong(let title): "Music is on a different song now. Switch it back to \(title), then try again."
        case .vocalModelNotReady:
            "Highnote can't learn the melody until the vocal model is ready, so takes use the live line for now."
        }
    }

    public static let retryNotGraded =
        "That try stopped before the part finished, so it isn't graded. Give it another go when you're ready."

    public static let notSaved =
        "This song's saved history couldn't be opened, so this take wasn't saved. Its grades show here for now."

    public static let practiceThisPart = "Practice This Part"
    public static let tryItAgain = "Try It Again"
    public static let nextPart = "Next Part"

    public static func switchBack(to title: String) -> String {
        "Switch Music back to \(title) to practice this part."
    }

    /// The change, in points, that reads as better or lower rather than about the same.
    static let bannerPoints = 3

    /// How many points the in-tune share moved from the try before, worked out from the two whole percents the banner
    /// shows so what it says always subtracts. Nil unless both tries were graded.
    public static func bannerChange(_ comparison: SectionComparison) -> Int? {
        guard case .graded(let grade) = comparison.latest, let previous = comparison.previous else { return nil }
        return percent(grade.inTune) - percent(previous.inTune)
    }

    /// Whether the banner says the try was better.
    public static func improved(_ comparison: SectionComparison) -> Bool {
        (bannerChange(comparison) ?? 0) >= bannerPoints
    }

    /// How a retry went against the try before it. Nil without a graded try before it to compare to.
    public static func banner(_ comparison: SectionComparison) -> String? {
        guard let previous = comparison.previous else { return nil }
        switch comparison.latest {
        case .graded(let grade):
            let now = percent(grade.inTune)
            let change = now - percent(previous.inTune)
            if change >= bannerPoints {
                return "Better! \(now)% in tune, up \(change) points from \(percent(previous.inTune))%."
            }
            if change <= -bannerPoints {
                return "\(now)% in tune this time, \(-change) points under your last try. Give it another go."
            }
            return "About the same as last time: \(now)% in tune."
        case .couldntHear: return "Couldn't hear you well this time. Try once more a little louder."
        case .noMelody, .notSung: return nil
        }
    }

    /// The part's in-tune shares, oldest first, from the newest graded tries that were graded against the same line as
    /// the newest one, since a grade against the mix and one against the learned melody don't measure the same thing.
    /// At most five, and nil with fewer than two. `attempts` are newest first, as `SongHistory.attempts` gives them.
    public static func trend(_ attempts: [SectionAttempt]) -> String? {
        let graded = attempts.compactMap { attempt -> (melody: MelodySource, grade: SectionGrade)? in
            if case .graded(let grade) = attempt.outcome { return (attempt.melody, grade) }
            return nil
        }
        guard let source = graded.first?.melody else { return nil }
        let shares = graded.filter { $0.melody == source }.prefix(trendTries).reversed()
            .map { "\(percent($0.grade.inTune))%" }
        guard shares.count >= 2 else { return nil }
        return "Tries so far: \(shares.joined(separator: ", ")) in tune"
    }

    static let trendTries = 5

    // MARK: Parts

    public static let notSungHeading = "Not Sung Yet"
    public static let notSungDetail = "You haven't sung this part yet. Press Practice This Part to sing it."

    /// The line a part's row leads with: its in-tune share, or why it has none. Nil for a part not sung.
    public static func rowNumber(_ outcome: SectionOutcome) -> String? {
        switch outcome {
        case .graded(let grade): inTune(grade)
        case .couldntHear: "Couldn't hear you well here"
        case .noMelody: "No melody to grade"
        case .notSung: nil
        }
    }

    /// The quieter line under a graded part's number: how much of the part the mic heard.
    public static func rowHeard(_ grade: SectionGrade) -> String {
        "Heard you \(percent(grade.coverage))%"
    }

    public static let inTuneHeading = "In Tune"
    public static let heardYouHeading = "Heard You"
    public static let whenHeading = "When"
    public static let takeHeading = "Take"

    /// A try's In Tune cell, the first column of the tries table.
    public static func tableInTune(_ outcome: SectionOutcome) -> String {
        switch outcome {
        case .graded(let grade): "\(percent(grade.inTune))%"
        case .couldntHear: "Couldn't hear you"
        case .noMelody: "No melody"
        case .notSung: ""
        }
    }

    /// A try's Heard You cell, blank for a part with no melody.
    public static func tableHeard(_ outcome: SectionOutcome) -> String {
        switch outcome {
        case .graded(let grade): "\(percent(grade.coverage))%"
        case .couldntHear(let coverage): "\(percent(coverage))%"
        case .noMelody, .notSung: ""
        }
    }

    // MARK: The plot

    public static let legendSong = "The song"
    public static let legendYou = "You"
    public static let legendInTune = "In tune"
    public static let loadingTry = "Loading your try…"
    public static let plotUnavailable = "This try's pitch line isn't available to show."
    public static let plotLabel = "Your try against the song's melody"
    public static let plotContinuesBelow = "Scroll for the rest of the plot"

    /// Which try is plotted, and when it was sung.
    public static func plotCaption(kind: TakeKind, date: Date, now: Date = Date()) -> String {
        switch kind {
        case .fullRun: "Your full run from \(takeTime(date, now: now))"
        case .retry: "Your practice try from \(takeTime(date, now: now))"
        }
    }

    /// What VoiceOver reads for the plot's value.
    public static func plotValue(_ outcome: SectionOutcome) -> String {
        rowNumber(outcome) ?? ""
    }

    public static func takeKind(_ kind: TakeKind) -> String {
        switch kind {
        case .fullRun: "Full run"
        case .retry: "Practice"
        }
    }

    // MARK: Learning a song

    public static let learningTitle = "Learning this song"
    public static let finishingTitle = "Finishing this song"
    public static let learningBody =
        "Highnote is playing the song once with Music muted, to learn its melody. Your microphone stays off."
    public static let finishingBody =
        "Highnote is playing only the parts it hasn't learned yet, with Music muted. Your microphone stays off."
    public static let singNowInstead = "Sing Now Instead"
    public static let singNowInsteadNote = "Highnote keeps what it has heard so far and learns the rest from your take."
    public static let firstBatchCaption = "The melody appears here about a minute at a time."
    /// The learning strip's two ends: the start of the song, and its length.
    public static let stripStart = SongTime.clock(0)
    public static func stripEnd(duration: Double) -> String { SongTime.clock(duration) }
    public static let muteHint = "If you can hear the song, Music isn't muted. Press Stop."
    public static let wrappingUp = "Wrapping up…"
    public static let checkingCleanMelody = "Checking against the clean melody…"
    public static let gradedAgainstMix = "Graded against the song's mix, from before Highnote learned this part."
    public static let gradedOnTheClock =
        "Highnote lined this take up with the song using Music's clock, which can be a few hundredths of a second off."
    public static let allSet = "All set! Highnote learned this song's melody. Press Start Take to sing along."

    /// The time a silent listen has left, or "Starting…" before its first tick.
    public static func listenCount(_ progress: ListenProgress?) -> String {
        guard let progress else { return "Starting…" }
        return "\(SongTime.clock(max(0, progress.total - progress.heard))) left"
    }

    public static func finishLearning(secondsLeft: Double) -> String {
        "Finish Learning (\(SongTime.clock(secondsLeft)) left)"
    }

    /// What the header says under the controls while the learner works on the song on screen.
    public static func learning(_ progress: LearningProgress) -> String {
        let percent = percent(min(max(progress.fraction, 0), 1))
        return progress.fromTake ? "Learning the melody from your take… \(percent)%" : "Learning the melody… \(percent)%"
    }

    /// The vocal model's state in the status bar.
    public static func vocalModel(_ status: VocalModelStatus) -> String {
        switch status {
        case .missing:
            "Vocal model: not downloaded yet. Highnote downloads it (287 MB) the first time you press Start Take."
        case .downloading(let received): "Vocal model: downloading, \(received / 1_000_000) of 287 MB"
        case .installing: "Vocal model: getting it ready…"
        case .ready: "Vocal model ready"
        case .failed(.network):
            "Vocal model: the download stopped. Highnote tries again the next time you press Start Take."
        case .failed(.checksum):
            "Vocal model: the download didn't check out, so Highnote deleted it and will try again the next time you press Start Take."
        case .failed(.install(let code)), .failed(.load(let code)):
            "Vocal model: couldn't be set up (\(code)). Takes use the song's line straight from the mix."
        }
    }

    // MARK: The window

    public static let startTake = "Start Take"
    public static let finishLearningItem = "Finish Learning"
    public static let biggerLyrics = "Bigger Lyrics"
    public static let smallerLyrics = "Smaller Lyrics"
    public static let defaultLyricSize = "Default Lyric Size"
    public static let stop = "Stop"
    public static let waitingForPermission = "Waiting for permission to control Music…"
    public static let gettingMusicReady = "Getting Music ready…"
    public static let gradingYourTake = "Grading your take…"

    public static let idleInstruction =
        "Pick a song in Music, put on headphones, and press Start Take. Highnote listens only while the song plays."
    public static let orPressSpace = "Or press Space."

    public static let listeningChip = "Listening"
    public static let micOffChip = "Mic off"

    /// The full run's clock in the header.
    public static func runClock(heard: Double, total: Double) -> String {
        "\(SongTime.clock(heard)) of \(SongTime.clock(total))"
    }

    /// The last take on the song, for the idle screen.
    public static func lastTake(title: String, start: Double, end: Double) -> String {
        "Last take: \(title), \(SongTime.clock(start))–\(SongTime.clock(end))."
    }

    /// Why Start Take can't be pressed, for its help tag.
    public static let startTakeNeedsModel = "Start Take is ready once the pitch model has loaded."
    public static let startTakeListening = "Highnote is already listening, so a take can't start."

    // MARK: Status and notices

    public static let micOffStatus = "Mic off. Highnote listens only during a take."
    public static let listeningSinceLaunch = "Listening since launch."
    public static let timingButton = "Timing…"

    public static let silenceWarning =
        "Highnote hears silence from Music. Allow it under System Settings > Privacy & Security > Screen & System Audio Recording, then reopen Highnote."

    public static func speakers(_ deviceName: String) -> String {
        "The song is playing through \(deviceName). Put on headphones: through speakers the microphone hears the song too, and your line follows the song instead of your voice."
    }

    // MARK: Announcements

    public static let announceListening = "Listening. Sing along."
    public static let announceLearning = "Learning this song. Your microphone is off."
    public static let announceStopped = "Stopped. Grading your take."
    public static let announceWrappingUp = "Wrapping up."

    public static func announcePracticing(_ label: String) -> String {
        "Listening. Practicing \u{201C}\(label)\u{201D}."
    }

    // MARK: The lane

    public static func practicing(_ label: String) -> String {
        "Practicing \u{201C}\(label)\u{201D}"
    }

    /// The header's clock for a practice take: the count-in before the part, then how far into the part it is.
    public static func practiceClock(heard: Double, section: SongSection) -> String {
        if heard < section.start {
            return "Starts in \(Numeric.int(section.start - heard, .up) ?? 0)"
        }
        let length = section.end - section.start
        let into = min(max(heard - section.start, 0), length)
        return "\(SongTime.clock(into)) of \(SongTime.clock(length))"
    }

    /// What the lane says when the singer is an octave or two off the song's note, from the shift that lines them up.
    /// Nil for a shift that isn't a whole octave or two.
    public static func octaveNote(shift: Double) -> String? {
        switch Numeric.int(shift) {
        case 12: "You're singing an octave lower. That counts."
        case -12: "You're singing an octave higher. That counts."
        case 24: "You're singing two octaves lower. That counts."
        case -24: "You're singing two octaves higher. That counts."
        default: nil
        }
    }

    public static let laneLabel = "Pitch lane"
    public static let laneOnMelody = "On the melody"
    public static let laneAbove = "Above the melody"
    public static let laneBelow = "Below the melody"
    public static let laneNoMelody = "No melody right now"
    public static let laneNotHearing = "Not hearing you"

    // MARK: Headphone timing

    public static let timingTitle = "Headphone Timing"
    public static let extraDelay = "Extra delay"
    public static let timingReset = "Reset"
    public static let timingHelp = "If your notes look early or late against the song's, drag until they line up."

    public static func reportedDelay(device: String, seconds: Double) -> String {
        let name = device.isEmpty ? "Your output" : device
        return "\(name) reports a delay of \(Numeric.int(seconds * 1000) ?? 0) ms."
    }

    /// The extra delay with its sign: "+20 ms", "−20 ms", or "0 ms".
    public static func extraDelayValue(_ milliseconds: Double) -> String {
        let value = Numeric.int(milliseconds) ?? 0
        if value > 0 { return "+\(value) ms" }
        if value < 0 { return "\u{2212}\(-value) ms" }
        return "0 ms"
    }

    /// The time of day for a take from today, else its date and time.
    public static func takeTime(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
    }
}
