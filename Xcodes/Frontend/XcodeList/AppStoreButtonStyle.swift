import struct Path.Path
import SwiftUI
import XcodesKit

struct XcodeInstallButton: View {
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: XcodeInstallState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                label
                    .fixedSize()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(mode)
                    .transition(labelTransition)
            }
        }
        .buttonStyle(AppStoreButtonStyle(mode: mode))
        .disabled(state.uninstalling)
    }

    @ViewBuilder
    private var label: some View {
        switch state {
        case .notInstalled:
            Text("Install")
                .textCase(.uppercase)
                .help("InstallDescription")
        case .installed:
            Text("Open")
                .textCase(.uppercase)
                .help("OpenDescription")
        case let .installing(step):
            InstallationStepRowView(installationStep: step)
        case .uninstalling:
            InstallProgressRing(fractionCompleted: nil)
                .accessibilityLabel(Text("Uninstalling"))
                .help("Uninstalling")
        }
    }

    private var labelTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        // Shrink the text with the capsule, but keep the arc aligned with its track.
        let fade = mode == .progress ? AnyTransition.opacity : .opacity.combined(with: .scale(scale: 0.75))
        return .asymmetric(
            insertion: fade.animation(.smooth(duration: 0.2).delay(0.11)),
            removal: fade.animation(.easeOut(duration: 0.08))
        )
    }

    private var mode: AppStoreButtonStyle.Mode {
        switch state {
        case .notInstalled: .install
        case .installed: .open
        case .installing, .uninstalling: .progress
        }
    }
}

extension XcodeInstallButton {
    init(xcode: Xcode, appState: AppState) {
        self.init(state: xcode.installState) {
            switch xcode.installState {
            case .notInstalled:
                appState.checkMinVersionAndInstall(id: xcode.id)
            case .installed:
                appState.open(xcode: xcode)
            case .installing:
                appState.presentedAlert = .cancelInstall(xcode: xcode)
            case .uninstalling:
                break
            }
        }
    }
}

private struct AppStoreButtonStyle: ButtonStyle {
    enum Mode { case install, open, progress }

    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.Environment(\.backgroundProminence) private var backgroundProminence
    @SwiftUI.Environment(\.isEnabled) private var isEnabled
    let mode: Mode

    func makeBody(configuration: Configuration) -> some View {
        let diameter = mode == .progress ? InstallProgressRing.diameter : nil

        // Keep the same column even when a translated label is wider than the minimum.
        ZStack {
            Text("Install")
            Text("Open")
        }
        .textCase(.uppercase)
        .hidden()
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minWidth: 65)
        .overlay {
            // The capsule's border becomes the progress track as the fill recedes.
            Capsule(style: .circular)
                .fill(fillColor)
                .strokeBorder(trackColor, lineWidth: InstallProgressRing.lineWidth)
                .frame(width: diameter, height: diameter)
                .contentShape(Capsule(style: .circular))

            configuration.label
                .foregroundStyle(foregroundColor)
        }
        .brightness(configuration.isPressed ? -0.18 : 0)
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
        .font(.caption.bold())
        .padding(1)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: mode)
        .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }

    private var fillColor: Color {
        switch mode {
        case .install: isEnabled ? Color(red: 0.95, green: 0.95, blue: 0.97) : .clear
        case .open: isEnabled ? .accentColor : Color(nsColor: .disabledControlTextColor)
        case .progress: .clear
        }
    }

    private var foregroundColor: Color {
        switch mode {
        case .install: isEnabled ? .accentColor : Color(nsColor: .disabledControlTextColor)
        case .open: .white
        case .progress: backgroundProminence == .increased ? .white : .accentColor
        }
    }

    private var trackColor: Color {
        guard mode == .progress else { return .clear }
        return backgroundProminence == .increased ? .white.opacity(0.35) : .secondary.opacity(0.3)
    }
}

#Preview("Install transitions") {
    @Previewable @State var state: XcodeInstallState = .notInstalled
    let path = Path("/Applications/Xcode.app")!

    VStack(spacing: 16) {
        XcodeInstallButton(state: state) {
            state = state.notInstalled ? .installing(.authenticating) : .notInstalled
        }

        HStack {
            Button("Install") { state = .notInstalled }
            Button("Downloading") {
                let progress = Progress(totalUnitCount: 100)
                progress.completedUnitCount = 40
                state = .installing(.downloading(progress: progress))
            }
            Button("Finishing") { state = .installing(.finishing) }
            Button("Open") { state = .installed(path) }
            Button("Uninstalling") { state = .uninstalling(path) }
        }
    }
    .padding()
}
