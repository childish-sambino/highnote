import HighnoteCore
import SwiftUI

/// The notices that apply now, one row each under the header.
struct NoticeList: View {
    let source: any ScreenSource

    var body: some View {
        let notices = Notices.list(
            problem: source.problem, usesLiveLine: source.usesLiveLine, showsSilenceWarning: source.showsSilenceWarning,
            playsIntoTheRoom: source.outputPlaysIntoTheRoom, outputName: source.outputDeviceName,
            tapError: source.targetError, micNotice: source.micNotice, pitchModelNotice: source.pitchModelNotice,
            vocalModel: source.vocalModel)
        VStack(spacing: 0) {
            ForEach(notices) { notice in
                NoticeView(notice: notice)
                Hairline()
            }
        }
    }
}

/// A symbol and a sentence on the surface color. No hue carries the warning.
struct NoticeView: View {
    let notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Image(systemName: notice.symbol).accessibilityHidden(true)
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
            if let progress = notice.progress {
                ProgressView(value: progress).frame(width: 120)
            }
            Spacer(minLength: 0)
        }
        .font(TypeScale.body)
        .foregroundStyle(Theme.text)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .accessibilityElement(children: .combine)
    }
}
