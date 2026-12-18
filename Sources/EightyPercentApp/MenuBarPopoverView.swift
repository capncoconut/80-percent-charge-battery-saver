import EightyPercentCore
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var controller: AppController
    @State private var showDiagnostics = false

    var body: some View {
        VStack(spacing: 12) {
            headerCard

            if !controller.helperState.isConnected {
                helperSetupBanner
            }

            if let error = controller.lastActionError {
                errorBanner(error)
            } else if let banner = controller.statusBannerMessage {
                infoBanner(banner)
            }

            chargeLimitCard
            lowPowerModeCard

            if let snapshot = controller.snapshot {
                healthStrip(snapshot)
            }

            if showDiagnostics {
                diagnosticsCard
            }

            footerBar
        }
        .padding(14)
        .frame(width: 332)
    }

    // MARK: - Header Card

    private var headerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                batteryGauge

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(controller.menuBarTitle)
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()

                        if controller.snapshot?.isLowPowerModeEnabled == true {
                            Text("LPM")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.2))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                    }

                    Text(controller.statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                Toggle("", isOn: $controller.config.isProtectionEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Enable or disable battery protection")
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var batteryGauge: some View {
        let pct = Double(controller.snapshot?.percentage ?? 0) / 100.0
        let accent: Color = {
            if controller.snapshot?.isLowPowerModeEnabled == true { return .orange }
            if controller.isTopUpActive { return .blue }
            if controller.config.isProtectionEnabled { return .green }
            return .secondary
        }()

        return ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 5)
            Circle()
                .trim(from: 0, to: pct)
                .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: controller.snapshot?.isPluggedIn == true ? "bolt.fill" : "battery.100percent")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
        }
        .frame(width: 40, height: 40)
    }

    // MARK: - Charge Limit Card

    private var chargeLimitCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Charge Limit", systemImage: "shield.lefthalf.filled")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(controller.config.chargeLimitPercent)%")
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(controller.config.isProtectionEnabled ? .primary : .secondary)
            }

            Slider(
                value: Binding(
                    get: { Double(controller.config.chargeLimitPercent) },
                    set: { controller.config.chargeLimitPercent = Int($0.rounded()) }
                ),
                in: Double(ProtectionConfig.chargeLimitRange.lowerBound)...Double(ProtectionConfig.chargeLimitRange.upperBound),
                step: 5
            )
            .disabled(!controller.config.isProtectionEnabled)

            HStack {
                Text("60%")
                Spacer()
                Text("80% (Recommended)")
                Spacer()
                Text("95%")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            Button {
                controller.toggleTopUp()
            } label: {
                HStack {
                    Image(systemName: controller.isTopUpActive ? "xmark.circle.fill" : "arrow.up.circle.fill")
                    Text(controller.isTopUpActive ? "Cancel 100% Top-Up" : "Top Up to 100% Once")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.isTopUpActive ? .blue : .accentColor)
            .controlSize(.regular)
            .disabled(!controller.config.isProtectionEnabled)
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(controller.config.isProtectionEnabled ? 1.0 : 0.65)
    }

    // MARK: - Low Power Mode Card

    private var lowPowerModeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Auto Low Power Mode", systemImage: "bolt.batteryblock.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: $controller.config.isAutoLowPowerEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!controller.config.isProtectionEnabled)
            }

            HStack {
                Text("Activate at")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("≤ \(controller.config.lowPowerThresholdPercent)%")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
            }

            Slider(
                value: Binding(
                    get: { Double(controller.config.lowPowerThresholdPercent) },
                    set: { controller.config.lowPowerThresholdPercent = Int($0.rounded()) }
                ),
                in: Double(ProtectionConfig.lowPowerThresholdRange.lowerBound)...Double(ProtectionConfig.lowPowerThresholdRange.upperBound),
                step: 5
            )
            .disabled(!controller.config.isProtectionEnabled || !controller.config.isAutoLowPowerEnabled)

            Text("Turns off automatically on AC power or at ≥ \(controller.config.lowPowerRecoveryPercent)%.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(controller.config.isProtectionEnabled ? 1.0 : 0.65)
    }

    // MARK: - Health Telemetry Strip

    private func healthStrip(_ snapshot: BatterySnapshot) -> some View {
        HStack(spacing: 8) {
            metricPill(
                title: "Health",
                value: snapshot.healthPercent.map { "\($0)%" } ?? "—"
            )
            metricPill(
                title: "Cycles",
                value: snapshot.cycleCount.map { "\($0)" } ?? "—"
            )
            metricPill(
                title: "Temp",
                value: snapshot.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "—"
            )
        }
    }

    private func metricPill(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Banners

    private var helperSetupBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(helperBannerTitle)
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Retry") {
                    Task { await controller.refreshHelperConnection() }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            Text(helperBannerBody)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if case .requiresApproval = controller.helperState {
                    Button("Open Login Items") {
                        controller.openLoginItemsSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("Install Helper") {
                        controller.installHelperDaemon()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var helperBannerTitle: String {
        switch controller.helperState {
        case .checking: return "Connecting to Helper…"
        case .requiresApproval: return "Helper Approval Needed"
        case .notInstalled: return "Privileged Helper Required"
        case .error: return "Helper Connection Issue"
        case .connected: return "Helper Connected"
        }
    }

    private var helperBannerBody: String {
        switch controller.helperState {
        case .checking:
            return "Checking privileged helper daemon status."
        case .requiresApproval:
            return "Enable 80Percent in System Settings → General → Login Items & Extensions, then click Retry."
        case .notInstalled:
            return "Root privileges are needed to enforce charge limits and toggle Low Power Mode. Click Install Helper (or run scripts/install-helper-dev.sh for local dev)."
        case .error(let msg):
            return msg
        case .connected:
            return ""
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(8)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func infoBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.caption2)
            Spacer()
        }
        .padding(8)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Diagnostics

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Helper Diagnostics")
                .font(.caption.weight(.semibold))
            if let diag = controller.diagnostics {
                Text("Version: \(diag.helperVersion) • UID: \(diag.uid)")
                Text("Backend: \(diag.activeBackend)")
                Text("OS Limit: \(diag.chargeLimitStatus.isLimitActive ? "\(diag.chargeLimitStatus.effectiveLimitPercent)%" : "Off (100%)")")
                Text("macOS: \(diag.macOSVersion)")
            } else {
                Text("Helper disconnected.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Toggle(
                "Launch at Login",
                isOn: Binding(
                    get: { controller.launchAtLogin },
                    set: { controller.setLaunchAtLogin($0) }
                )
            )
            .toggleStyle(.checkbox)
            .font(.caption)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showDiagnostics.toggle()
                }
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .help("Show helper diagnostics")

            Button("Quit") {
                controller.quitApp()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}
