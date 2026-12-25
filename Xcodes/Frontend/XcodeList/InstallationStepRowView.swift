import SwiftUI
import XcodesKit

struct InstallationStepRowView: View {
    let installationStep: XcodeInstallationStep

    var body: some View {
        ZStack {
            if case let .downloading(progress) = installationStep {
                // Observe URLSession's updates on the main actor. A retry can replace
                // the Progress without changing the installation step.
                DownloadProgressRing(progress, installationStep: installationStep)
                    .id(ObjectIdentifier(progress))
            } else {
                InstallProgressRing(fractionCompleted: nil)
                    .help(installationStep.stepDescription())
            }

            // Only the arc changes when a download starts or finishes.
            RoundedRectangle(cornerRadius: 1.5)
                .frame(width: 6, height: 6)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(Text("StopInstallation"))
        .accessibilityValue(Text(installationStep.stepDescription()))
    }
}

private struct DownloadProgressRing: View {
    let installationStep: XcodeInstallationStep
    @StateObject private var progress: ObservingProgressIndicator.ProgressWrapper

    init(_ progress: Progress, installationStep: XcodeInstallationStep) {
        _progress = StateObject(wrappedValue: ObservingProgressIndicator.ProgressWrapper(progress: progress))
        self.installationStep = installationStep
    }

    var body: some View {
        InstallProgressRing(
            fractionCompleted: progress.progress.isIndeterminate ? nil : progress.progress.fractionCompleted
        )
        .help(helpText)
    }

    private var helpText: String {
        let percent = progress.progress.fractionCompleted.formatted(.percent.precision(.fractionLength(0)))
        let stepDescription = installationStep.stepDescription(message: "\(installationStep.message) (\(percent))")
        let details = progress.progress.xcodesLocalizedDescription

        return details.isEmpty ? stepDescription : "\(stepDescription)\n\(details)"
    }
}

struct InstallProgressRing: View {
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fractionCompleted: Double?

    static let diameter: CGFloat = 20
    static let lineWidth: CGFloat = 2

    var body: some View {
        ZStack {
            if let fractionCompleted {
                ring
                    .trim(from: 0, to: fractionCompleted)
                    .stroke(style: strokeStyle)
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeInOut, value: fractionCompleted)
            } else if reduceMotion {
                ring.stroke(style: StrokeStyle(lineWidth: Self.lineWidth, dash: [2, 2]))
            } else {
                TimelineView(.animation) { context in
                    ring
                        .trim(from: 0, to: 0.3)
                        .stroke(style: strokeStyle)
                        .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        .frame(width: Self.diameter, height: Self.diameter)
    }

    private var ring: some Shape {
        Circle().inset(by: Self.lineWidth / 2)
    }

    private var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)
    }
}

private extension XcodeInstallationStep {
    func stepDescription(message: String? = nil) -> String {
        String(format: localizeString("InstallationStepDescription"), stepNumber, stepCount, message ?? self.message)
    }
}
