import HighnoteCore
import SwiftUI

/// The headphone timing: how far to move the song's line against the singer's, for the output in use. It is
/// public so the renderer can draw it alone, since a popover is a window of its own.
public struct TimingPanel: View {
    let source: any ScreenSource

    public init(source: any ScreenSource) {
        self.source = source
    }

    public var body: some View {
        // The slider is continuous so it draws no tick marks, and the value it sets is rounded to 5 ms.
        let extra = Binding(
            get: { source.outputAdjustMilliseconds },
            set: { source.outputAdjustMilliseconds = ($0 / 5).rounded() * 5 })
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(ReportCopy.timingTitle).font(TypeScale.title)
            Text(ReportCopy.reportedDelay(device: source.outputDeviceName, seconds: source.reportedOutputLatency))
                .font(TypeScale.body)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                HStack {
                    Text(ReportCopy.extraDelay)
                    Spacer()
                    Text(ReportCopy.extraDelayValue(extra.wrappedValue)).monospacedDigit()
                }
                .font(TypeScale.body)
                Slider(value: extra, in: -100...400) { Text(ReportCopy.extraDelay) }
                    .labelsHidden()
                    .accessibilityValue(ReportCopy.extraDelayValue(extra.wrappedValue))
            }
            Button(ReportCopy.timingReset) { source.outputAdjustMilliseconds = 0 }
                .disabled(extra.wrappedValue == 0)
            Text(ReportCopy.timingHelp)
                .font(TypeScale.body)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.text)
        .padding(Spacing.m)
        .frame(width: 300)
    }
}
