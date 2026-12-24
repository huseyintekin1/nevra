import AppKit
import CoreGraphics
import NevraCore
import SwiftUI

@MainActor final class ScreenMirrorModel: ObservableObject {
    @Published var displays: [MirrorDisplayInfo] = []
    @Published var selectedDisplayID: CGDirectDisplayID = CGMainDisplayID()
    @Published var preset: MirrorQualityPreset = .presentation
    @Published var requirePIN = true
    @Published var pin = ScreenMirrorUtilities.generatePin()
    @Published private(set) var isRunning = false
    @Published private(set) var isStarting = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var ipAddresses: [String] = []
    @Published var selectedAddress = ""
    @Published private(set) var viewerCount = 0
    @Published var error: String?
    @Published private(set) var permissionDenied = false
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var copiedNotice = false

    private let server = ScreenMirrorServer()
    private var copyResetTask: Task<Void, Never>?

    init() {
        server.onViewerCountChanged = { [weak self] count in
            Task { @MainActor [weak self] in
                self?.viewerCount = count
            }
        }
        server.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.error = message
                self.stop()
            }
        }
        refreshEnvironment()
    }

    var primaryAddress: String {
        if !selectedAddress.isEmpty { return selectedAddress }
        return ipAddresses.first ?? ""
    }

    var browserURLString: String {
        guard isRunning, port > 0, !primaryAddress.isEmpty else { return "" }
        return "http://\(primaryAddress):\(port)/"
    }

    var qrConnectURLString: String {
        guard !browserURLString.isEmpty else { return "" }
        if requirePIN && !pin.isEmpty {
            return "\(browserURLString)?pin=\(pin)"
        }
        return browserURLString
    }

    func refreshEnvironment() {
        ipAddresses = ScreenMirrorUtilities.localIPv4Addresses()
        if selectedAddress.isEmpty || !ipAddresses.contains(selectedAddress) {
            selectedAddress = ipAddresses.first ?? ""
        }
        updateQRCode()
        refreshDisplays()
    }

    func refreshDisplays() {
        Task {
            do {
                let found = try await ScreenMirrorServer.availableDisplays()
                self.displays = found
                self.permissionDenied = false
                if !found.contains(where: { $0.id == self.selectedDisplayID }) {
                    self.selectedDisplayID = found.first?.id ?? CGMainDisplayID()
                }
            } catch {
                self.permissionDenied = !CGPreflightScreenCaptureAccess()
                if self.displays.isEmpty {
                    let main = CGMainDisplayID()
                    self.displays = [MirrorDisplayInfo(id: main, name: L10n.text("Main Display"), width: 1920, height: 1080)]
                    self.selectedDisplayID = main
                }
            }
        }
    }

    func start() {
        guard !isStarting else { return }
        refreshIPAddresses()
        guard !primaryAddress.isEmpty else {
            error = L10n.text("No active Wi-Fi or local network IP address found.")
            return
        }

        if pin.count != 4 || !pin.allSatisfy(\.isNumber) {
            pin = ScreenMirrorUtilities.generatePin()
        }

        isStarting = true
        error = nil
        permissionDenied = false

        let targetDisplay = selectedDisplayID
        let targetPreset = preset
        let targetPin = pin
        let needsPin = requirePIN

        Task {
            defer { self.isStarting = false }
            do {
                let boundPort = try await server.start(
                    displayID: targetDisplay,
                    preset: targetPreset,
                    pin: targetPin,
                    requirePIN: needsPin
                )
                self.port = boundPort
                self.isRunning = true
                self.viewerCount = 0
                self.updateQRCode()
            } catch {
                self.server.stop()
                self.isRunning = false
                self.port = 0
                self.qrImage = nil
                self.permissionDenied = !CGPreflightScreenCaptureAccess()
                if self.permissionDenied {
                    self.error = L10n.text("Screen Recording permission is needed to share your display.")
                } else {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func stop() {
        server.stop()
        isRunning = false
        isStarting = false
        port = 0
        viewerCount = 0
        qrImage = nil
    }

    func regeneratePin() {
        pin = ScreenMirrorUtilities.generatePin()
        if isRunning {
            server.updatePin(required: requirePIN, pin: pin)
        }
        updateQRCode()
    }

    func pinPolicyChanged() {
        if isRunning {
            server.updatePin(required: requirePIN, pin: pin)
        }
        updateQRCode()
    }

    func selectedNetworkChanged() {
        updateQRCode()
    }

    func restartIfRunningForCaptureChange() {
        guard isRunning else { return }
        start()
    }

    func copyAddress() {
        guard !browserURLString.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(browserURLString, forType: .string)
        copiedNotice = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.copiedNotice = false
        }
    }

    func openScreenRecordingSettings() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func refreshIPAddresses() {
        ipAddresses = ScreenMirrorUtilities.localIPv4Addresses()
        if selectedAddress.isEmpty || !ipAddresses.contains(selectedAddress) {
            selectedAddress = ipAddresses.first ?? ""
        }
    }

    private func updateQRCode() {
        let target = qrConnectURLString
        qrImage = target.isEmpty ? nil : ScreenMirrorUtilities.makeQRCodeImage(for: target, size: 220)
    }
}

struct ScreenMirrorView: View {
    @ObservedObject var model: ScreenMirrorModel
    @AppStorage("appLanguage") private var language = L10n.defaultLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                WindowCloseButton().frame(width: 24, height: 24)
                ZStack {
                    WindowDragRegion()
                    HStack(spacing: 12) {
                        Image(systemName: "tv.and.mediabox")
                            .font(.system(size: 25))
                            .foregroundStyle(Color.nevra)
                        VStack(alignment: .leading, spacing: 3) {
                            LText("Mirror Screen to TV")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                            LText("Open any TV, tablet, or board browser on the same Wi-Fi.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.isRunning {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.nevra)
                                    .frame(width: 8, height: 8)
                                LText("Live on Wi-Fi")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(NevraPalette.forest)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(NevraPalette.sage, in: Capsule())
                        }
                    }.allowsHitTesting(false)
                }.frame(height: 50)
            }.padding(22)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.isRunning {
                        liveSessionCard
                    }

                    settingsCard

                    if model.permissionDenied {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 18))
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                LText("Screen Recording permission is needed to share your display.")
                                    .font(.callout.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button {
                                model.openScreenRecordingSettings()
                            } label: {
                                LText("Open Screen Recording Settings")
                            }
                            .buttonStyle(NevraButtonStyle(.primary, compact: true))
                        }
                        .padding(16)
                        .nevraCard()
                    }

                    if let error = model.error, !model.permissionDenied {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    LText("Same Wi-Fi required. Audio stays on this Mac; browsers show your screen live.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(22)
            }

            Divider()

            HStack {
                Button {
                    model.refreshEnvironment()
                } label: {
                    LText("Refresh Displays")
                }
                .disabled(model.isStarting)

                Spacer()

                if model.isRunning {
                    Button {
                        model.stop()
                    } label: {
                        LText("Stop Mirroring")
                    }
                    .buttonStyle(NevraButtonStyle(.primary))
                } else {
                    Button {
                        model.start()
                    } label: {
                        if model.isStarting {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                LText("Starting…")
                            }
                        } else {
                            LText("Start Mirroring")
                        }
                    }
                    .buttonStyle(NevraButtonStyle(.primary))
                    .disabled(model.isStarting || model.ipAddresses.isEmpty)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 600, minHeight: 520)
        .background(NevraPalette.canvas)
        .tint(.nevra)
        .buttonStyle(NevraButtonStyle(.secondary, compact: true))
        .onAppear {
            model.refreshEnvironment()
        }
        .onChange(of: model.selectedDisplayID) { _, _ in
            model.restartIfRunningForCaptureChange()
        }
        .onChange(of: model.preset) { _, _ in
            model.restartIfRunningForCaptureChange()
        }
        .onChange(of: model.requirePIN) { _, _ in
            model.pinPolicyChanged()
        }
        .onChange(of: model.selectedAddress) { _, _ in
            model.selectedNetworkChanged()
        }
    }

    private var liveSessionCard: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    LText("TV Browser Address")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: viewerStatusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.viewerCount > 0 ? NevraPalette.forest : .secondary)
                }

                Text(verbatim: model.browserURLString)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.nevra)
                    .textSelection(.enabled)

                LText("Open this address on your Smart TV, Android TV, or tablet browser, or scan the QR code.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        model.copyAddress()
                    } label: {
                        Label(model.copiedNotice ? L10n.text("Copied") : L10n.text("Copy Address"), systemImage: model.copiedNotice ? "checkmark" : "doc.on.doc")
                    }

                    if model.requirePIN {
                        HStack(spacing: 6) {
                            LText("CONNECTION PIN")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary)
                            Text(verbatim: model.pin)
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(NevraPalette.sand, in: RoundedRectangle(cornerRadius: 8))

                        Button {
                            model.regeneratePin()
                        } label: {
                            LText("New PIN")
                        }
                    }
                }
            }

            if let qrImage = model.qrImage {
                VStack(spacing: 6) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 132, height: 132)
                        .padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    LText("Scan QR to connect")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .nevraCard()
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.displays.isEmpty {
                HStack {
                    LText("Display")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Picker("", selection: $model.selectedDisplayID) {
                        ForEach(model.displays) { display in
                            Text(verbatim: display.name).tag(display.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
            }

            if model.ipAddresses.count > 1 {
                HStack {
                    LText("Network Interface")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Picker("", selection: $model.selectedAddress) {
                        ForEach(model.ipAddresses, id: \.self) { ip in
                            Text(verbatim: ip).tag(ip)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
            } else if model.ipAddresses.isEmpty {
                Label(L10n.text("No active Wi-Fi or local network IP address found."), systemImage: "wifi.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                LText("Quality")
                    .font(.callout.weight(.semibold))
                Spacer()
                Picker("", selection: $model.preset) {
                    Text(verbatim: L10n.text("Presentation (Sharp)")).tag(MirrorQualityPreset.presentation)
                    Text(verbatim: L10n.text("Smooth (Video)")).tag(MirrorQualityPreset.smooth)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 290)
            }

            Divider()

            HStack {
                Toggle(isOn: $model.requirePIN) {
                    LText("Require 4-digit PIN")
                        .font(.callout.weight(.semibold))
                }
                .toggleStyle(.switch)

                Spacer()

                if model.requirePIN && !model.isRunning {
                    Text(verbatim: model.pin)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NevraPalette.sand, in: RoundedRectangle(cornerRadius: 8))
                    Button {
                        model.regeneratePin()
                    } label: {
                        LText("New PIN")
                    }
                }
            }
        }
        .padding(18)
        .nevraCard()
    }

    private var viewerStatusText: String {
        if model.viewerCount == 0 {
            return L10n.text("Waiting for TV or browser…")
        } else if model.viewerCount == 1 {
            return L10n.text("1 viewer connected")
        } else {
            return L10n.text("{0} viewers connected").replacingOccurrences(of: "{0}", with: "\(model.viewerCount)")
        }
    }
}
