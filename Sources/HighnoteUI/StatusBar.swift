import HighnoteCore
import SwiftUI

/// Whether the mic is off, and the way into the headphone timing. It shows on the desk, and while Highnote has been
/// listening since launch; on the stage only with telemetry on.
struct StatusBar: View {
    let source: any ScreenSource
    let kind: ScreenKind
    @State private var showsTiming = false

    var body: some View {
        if !kind.isStage || kind == .listeningAtLaunch || source.showsTelemetry {
            VStack(spacing: 0) {
                Hairline()
                HStack(spacing: Spacing.s) {
                    leading
                    Spacer(minLength: Spacing.m)
                    if source.showsTelemetry {
                        Text(source.telemetryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(source.telemetryText)
                    }
                    Button(ReportCopy.timingButton) { showsTiming = true }
                        .controlSize(.small)
                        .popover(isPresented: $showsTiming) { TimingPanel(source: source) }
                }
                .font(TypeScale.status)
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.xs)
                .background(Theme.surface)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The mic line. During a take the Listening chip says it, so the bar is silent there.
    @ViewBuilder private var leading: some View {
        if source.listensAtLaunch {
            Label(ReportCopy.listeningSinceLaunch, systemImage: "mic").lineLimit(1)
        } else if kind != .take {
            Label(ReportCopy.micOffStatus, systemImage: "mic.slash").lineLimit(1)
        }
    }
}
