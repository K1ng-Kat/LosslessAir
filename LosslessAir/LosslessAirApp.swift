import SwiftUI
import Combine
import IOBluetooth
import AppKit
import CoreAudio
import Foundation

@main
struct LosslessAirApp: App {
    var body: some Scene {
        WindowGroup("LosslessAir") {
            Dashboard()
                .frame(minWidth: 700, minHeight: 510)
        }
        .defaultSize(width: 920, height: 650)
    }
}

struct AudioRoute: Sendable {
    let name: String
    let sampleRate: Double?
    let transport: String

    static func current() -> AudioRoute {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else {
            return AudioRoute(name: "No default output", sampleRate: nil, transport: "Unavailable")
        }
        address.mSelector = kAudioObjectPropertyName
        var rawName: CFString? = nil
        size = UInt32(MemoryLayout<CFString?>.size)
        let nameStatus = withUnsafeMutablePointer(to: &rawName) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        let name = nameStatus == noErr ? (rawName.map { $0 as String } ?? "Unknown device") : "Unknown device"
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        var rate: Float64 = 0
        size = UInt32(MemoryLayout<Float64>.size)
        let rateStatus = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        address.mSelector = kAudioDevicePropertyTransportType
        var kind: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let transportStatus = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &kind)
        let transport: String
        if transportStatus != noErr { transport = "Unknown" }
        else {
            switch kind {
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = "Bluetooth"
            case kAudioDeviceTransportTypeBuiltIn: transport = "Built-in"
            case kAudioDeviceTransportTypeUSB: transport = "USB"
            case kAudioDeviceTransportTypeAirPlay: transport = "AirPlay"
            default: transport = "Other"
            }
        }
        return AudioRoute(name: name, sampleRate: rateStatus == noErr && rate > 0 ? rate : nil, transport: transport)
    }
}

struct ProbeResult: Sendable {
    let output: String
    let success: Bool
}

enum ResearchProbe {
    // Arguments are fixed, not shell-interpolated. Output stays on this Mac.
    nonisolated static func run(_ executable: String, _ arguments: [String]) -> ProbeResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            // Drain the pipe before waiting to avoid blocking on a full buffer.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ProbeResult(output: String(decoding: data, as: UTF8.self), success: process.terminationStatus == 0)
        } catch {
            return ProbeResult(output: error.localizedDescription, success: false)
        }
    }

    nonisolated static func scan() -> (ProbeResult, ProbeResult) {
        let hardware = run("/usr/sbin/system_profiler", ["SPHardwareDataType", "SPBluetoothDataType", "-detailLevel", "mini", "-timeout", "15"])
        let filtered = hardware.output.split(separator: "\n").filter { line in
            let lower = line.lowercased()
            return ["model identifier:", "model name:", "chip:", "chipset:", "firmware version:", "transport:", "bluetooth power:", "state:", "vendor id:", "product id:"].contains { lower.contains($0) }
        }.joined(separator: "\n")
        let safeHardware = ProbeResult(output: hardware.success ? (filtered.isEmpty ? "No matching hardware fields returned." : filtered) : hardware.output, success: hardware.success)
        let logs = run("/usr/bin/log", ["show", "--last", "5m", "--info", "--style", "compact", "--predicate", "process == \"bluetoothd\" AND (eventMessage CONTAINS[c] \"ulla\" OR eventMessage CONTAINS[c] \"HRB\" OR category == \"Server.BandSwitchManager\")"])
        return (safeHardware, logs)
    }
}

@MainActor
final class Diagnostics: ObservableObject {
    @Published var route = AudioRoute.current()
    @Published var hardware = "Run a scan to inspect your Mac."
    @Published var logs = "Run a scan while audio is playing."
    @Published var scanning = false
    @Published var scannedAt: Date?
    @Published var scanStatus = "Not scanned"

    func refreshRoute() { route = AudioRoute.current() }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        refreshRoute()
        let result = await Task.detached(priority: .utility) { ResearchProbe.scan() }.value
        hardware = result.0.output
        logs = result.1.output.isEmpty ? "No matching log output. This is not proof of absence." : result.1.output
        scannedAt = Date()
        scanStatus = result.0.success && result.1.success ? "Scan finished" : "Scan incomplete — inspect output"
        refreshRoute()
    }

    var report: String {
        """
        LosslessAir research report
        Default output: \(route.name)
        Transport: \(route.transport)
        Nominal sample rate: \(route.sampleRate.map { String($0) } ?? "Unknown")
        Wireless lossless: NOT VERIFIED
        Scan: \(scanStatus)

        Hardware:
        \(hardware)

        Protocol logs:
        \(logs)
        """
    }
}

struct Dashboard: View {
    @StateObject private var model = Diagnostics()
    @StateObject private var ulla = ULLAConnection()
    @State private var confirmExperiment = false
    @State private var selection: String? = "Overview"
    private var section: String { selection ?? "Overview" }
    @State private var copied = false
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Overview", systemImage: "waveform").tag("Overview")
                Label("Connect", systemImage: "antenna.radiowaves.left.and.right").tag("Connect")
                Label("Hardware", systemImage: "cpu").tag("Hardware")
                Label("Protocol Logs", systemImage: "terminal").tag("Protocol Logs")
            }
            .navigationTitle("LosslessAir")
            .navigationSplitViewColumnWidth(min: 180, ideal: 195)
            .safeAreaInset(edge: .bottom) {
                Text("Research Preview · 0.1")
                    .font(.caption).foregroundStyle(.secondary).padding()
            }
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(section).font(.largeTitle.bold())
                    if section == "Overview" {
                        GroupBox {
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: "waveform.path").font(.system(size: 34)).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Wireless lossless not verified").font(.title2.bold())
                                    Text("Use Connect to attempt a real ULLA session. Lossless audio remains unverified.")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.padding(10)
                        }
                        GroupBox("Current audio output") {
                            VStack(alignment: .leading, spacing: 12) {
                                LabeledContent("Device", value: model.route.name)
                                LabeledContent("Core Audio transport", value: model.route.transport)
                                LabeledContent("Nominal sample rate", value: model.route.sampleRate.map { String(format: "%.1f kHz", $0 / 1000) } ?? "Unknown")
                                Divider()
                                Text("The nominal sample rate is the host audio format, not a measurement of the wireless codec or transmitted bitrate.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(8)
                        }
                        GroupBox("Research checklist") {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("Connect AirPods and select them as your audio output.", systemImage: "airpodspro")
                                Label("Play a track, then run diagnostics.", systemImage: "play.circle")
                                Label("Inspect hardware and ULLA / HRB log messages.", systemImage: "magnifyingglass")
                                Label("Attempt a real accessory-protocol connection in Connect.", systemImage: "antenna.radiowaves.left.and.right")
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                    } else if section == "Connect" {
                        GroupBox("Experimental connection") {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(ulla.status).font(.title3.bold())
                                Text("This reconnects your selected paired AirPods and attempts a real ULLA session during connection establishment. Audio will briefly stop. It does not force a radio mode or establish lossless playback.")
                                    .foregroundStyle(.secondary)
                                Picker("AirPods", selection: $ulla.selected) {
                                    Text("Select paired AirPods").tag("")
                                    ForEach(ulla.devices) { item in Text(item.name).tag(item.id) }
                                }.disabled(ulla.active)
                                HStack {
                                    Button("Refresh devices") { ulla.refresh() }.disabled(ulla.active)
                                    Button("Attempt ULLA") { confirmExperiment = true }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(ulla.active || ulla.selected.isEmpty)
                                    Button("Stop") { ulla.stop() }.disabled(!ulla.active)
                                }
                            }.padding(8)
                        }
                        GroupBox("Handshake transcript") {
                            Text(ulla.transcript.isEmpty ? "No live connection attempt yet." : ulla.transcript)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                        Text("A successful accessory session reply is not a radio-mode switch, an audio stream, or proof of lossless.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(section == "Hardware" ? "Local system profiler fields. Radio capability does not prove ULLA support." : "Matching bluetoothd messages from the last five minutes. Logs may be redacted or unavailable; no matching lines is not proof of absence.")
                            .foregroundStyle(.secondary)
                        GroupBox {
                            Text(section == "Hardware" ? model.hardware : model.logs)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                    }
                    HStack {
                        Text(model.scanStatus).foregroundStyle(.secondary)
                        Spacer()
                        if let date = model.scannedAt {
                            Text(date, style: .time).foregroundStyle(.secondary)
                        }
                    }.font(.caption)
                }.padding(26)
            }
            .toolbar {
                ToolbarItemGroup {
                    if model.scanning { ProgressView().controlSize(.small) }
                    Button {
                        Task { await model.scan() }
                    } label: { Label("Run Diagnostics", systemImage: "arrow.clockwise") }
                    .disabled(model.scanning)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.report + "\n\nULLA attempt:\n" + ulla.transcript, forType: .string)
                        copied = true
                    } label: { Label("Copy Report", systemImage: "doc.on.doc") }
                    .help("Reports may contain personal device names or identifiers. Review before sharing.")
                    .disabled((model.scannedAt == nil && ulla.transcript.isEmpty) || model.scanning)
                }
            }
        }
        .onAppear { ulla.refresh() }
        .onReceive(timer) { _ in model.refreshRoute() }
        .confirmationDialog("Attempt real ULLA session?", isPresented: $confirmExperiment, titleVisibility: .visible) {
            Button("Attempt session") { ulla.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This briefly disconnects your selected AirPods to open the experimental channel as the link reconnects. Keep them awake and nearby. Reconnect in System Settings if needed.")
        }
        .alert("Report copied", isPresented: $copied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review and redact private identifiers before sharing. Nothing was uploaded.")
        }
    }
}


// Real accessory-layer interoperability experiment; wire frames independently
// implemented from openulla's documented protocol, not a simulated response.
// https://github.com/mstampfli/openulla/blob/main/docs/protocol.md
// PSM 0x1001, service 4, open version 1/2, opcode 0x36 mode 0.
// No controller HCI commands, firmware changes or audio-stream commands are sent.
final class ULLAConnection: NSObject, ObservableObject {
    struct Target: Identifiable {
        let id: String
        let name: String
    }
    @Published var devices: [Target] = []
    @Published var selected = ""
    @Published private(set) var active = false
    @Published private(set) var status = "Ready"
    @Published private(set) var transcript = ""
    private enum Phase { case idle, reconnecting, opening, service, session }
    private var phase: Phase = .idle
    private var channel: IOBluetoothL2CAPChannel?
    private var timeout: DispatchWorkItem?
    private var target: IOBluetoothDevice?
    private var attemptID = UUID()
    private var openAttempts = 0

    func refresh() {
        guard !active else { return }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        devices = paired.compactMap { d in
            guard let name = d.name, name.localizedCaseInsensitiveContains("AirPods"),
                  let address = d.addressString else { return nil }
            return Target(id: address, name: name)
        }
        if !devices.contains(where: { $0.id == selected }) { selected = devices.count == 1 ? devices[0].id : "" }
    }

    func start() {
        guard !active, devices.contains(where: { $0.id == selected }),
              let device = IOBluetoothDevice(addressString: selected), device.isPaired() else {
            status = "Select your paired AirPods first."
            return
        }
        transcript = ""
        active = true
        target = device
        attemptID = UUID()
        openAttempts = 0
        reconnectAndOpen()
    }

    // A documented macOS interoperability observation: accessory-channel opens
    // succeed during fresh ACL establishment, but may time out in steady state.
    // https://github.com/BorgoGustavo/airpods-ctl/blob/master/docs/aap-protocol-notes.md
    private func reconnectAndOpen() {
        guard active, let device = target else { return }
        phase = .reconnecting
        status = "Preparing a fresh Bluetooth connection"
        if device.isConnected() {
            let result = device.closeConnection()
            append("Requested AirPods disconnect: " + hexStatus(result))
            guard result == 0 else { finish("Could not disconnect. Disconnect AirPods manually and retry."); return }
        }
        waitForDisconnect(id: attemptID, remaining: 30)
    }

    private func waitForDisconnect(id: UUID, remaining: Int) {
        guard active, id == attemptID, phase == .reconnecting, let device = target else { return }
        if !device.isConnected() {
            append("Baseband disconnected; opening accessory channel before normal audio reconnect.")
            openChannel(device)
        } else if remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForDisconnect(id: id, remaining: remaining - 1)
            }
        } else {
            finish("Could not observe a disconnected link. Disconnect AirPods manually, then try again.")
        }
    }

    private func openChannel(_ device: IOBluetoothDevice) {
        phase = .opening
        status = "Opening accessory channel"
        openAttempts += 1
        append("L2CAP PSM 0x1001 — attempt " + String(openAttempts))
        var newChannel: IOBluetoothL2CAPChannel?
        let result = device.openL2CAPChannelAsync(&newChannel, withPSM: 0x1001, delegate: self)
        append("Open submission: " + hexStatus(result))
        guard result == 0, let opened = newChannel else {
            retryOpen("Channel open submission failed: " + hexStatus(result))
            return
        }
        channel = opened
        let delegateResult = opened.setDelegate(self)
        append("Delegate registration: " + hexStatus(delegateResult))
        guard delegateResult == 0 else { retryOpen("Delegate registration failed."); return }
        let id = attemptID
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active, self.attemptID == id, self.phase == .opening else { return }
            self.retryOpen("No channel-open callback.")
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func retryOpen(_ reason: String) {
        timeout?.cancel()
        timeout = nil
        let abandoned = channel
        channel = nil
        phase = .reconnecting
        if let abandoned { _ = abandoned.close() }
        append(reason)
        guard openAttempts < 3 else {
            finish("Three fresh-connection attempts failed. No ULLA command was sent.")
            return
        }
        let id = attemptID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.active, self.attemptID == id else { return }
            self.reconnectAndOpen()
        }
    }

    // ObjC selectors match Apple's IOBluetoothL2CAPChannel delegate interface.
    @objc(l2capChannelOpenComplete:status:)
    func channelOpened(_ opened: IOBluetoothL2CAPChannel, status result: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.phase == .opening, self.channel === opened else { return }
            guard result == 0 else { self.retryOpen("L2CAP rejected: " + self.hexStatus(result)); return }
            self.phase = .service
            self.status = "Negotiating accessory service 4"
            self.append("L2CAP open succeeded")
            self.send([0,0,4,0,1,0,2,0,0,0,0,0,0,0,0,0], label: "Open service")
            if self.active { self.armTimeout(8, message: "No accepted service-open response within 8 seconds.") }
        }
    }

    @objc(l2capChannelData:data:length:)
    func channelData(_ source: IOBluetoothL2CAPChannel, data pointer: UnsafeMutableRawPointer, length: Int) {
        guard length > 0, length <= 65535 else { return }
        let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: length))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.channel === source else { return }
            self.receive(bytes)
        }
    }

    @objc(l2capChannelClosed:)
    func channelClosed(_ closed: IOBluetoothL2CAPChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.channel === closed else { return }
            self.channel = nil
            if self.phase == .opening { self.retryOpen("Channel closed during opening.") }
            else { self.finish("Accessory closed the channel.") }
        }
    }

    private func receive(_ bytes: [UInt8]) {
        guard bytes.count >= 4 else { return }
        let type = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        let service = UInt16(bytes[2]) | (UInt16(bytes[3]) << 8)
        guard service == 4 else { return }
        if phase == .service && type == 1 && bytes.count >= 10 {
            append("RX service-open reply: " + hex(Array(bytes.prefix(10))))
            guard bytes[4] == 0 else { finish("Service refused, status " + hex([bytes[4]])); return }
            phase = .session
            status = "Requesting ULLA session"
            append("Service 4 accepted; sending mode 0")
            send([4,0,4,0,0x36,0,0], label: "Start ULLA session")
            if active { armTimeout(12, message: "No ULLA status reply. A busy accessory, missing sibling or controller limitations may be responsible.") }
        } else if phase == .session && type == 4 && bytes.count >= 10 && bytes[4] == 0x37 && bytes[5] == 0 {
            append("RX ULLA status: " + hex(Array(bytes.prefix(10))))
            let statusCode = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
            if statusCode == 0 {
                finish("Accessory accepted session request. Radio and lossless NOT verified.")
            } else {
                finish("Accessory refused session: " + String(format: "0x%04x", Int(statusCode)))
            }
        }
        // Ignore unrelated accessory payloads; never record private device data.
    }

    private func send(_ bytes: [UInt8], label: String) {
        guard let channel else { finish("No channel available."); return }
        append("TX " + label + ": " + hex(bytes))
        var buffer = bytes
        let result = buffer.withUnsafeMutableBytes { ptr in
            channel.writeSync(ptr.baseAddress!, length: UInt16(ptr.count))
        }
        if result != 0 { finish("Write failed: " + hexStatus(result)) }
    }

    private func armTimeout(_ seconds: Double, message: String) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active else { return }
            self.finish(message)
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func stop() { if active { finish("Stopped by user.") } }

    private func finish(_ message: String) {
        timeout?.cancel()
        timeout = nil
        let oldChannel = channel
        channel = nil
        phase = .idle
        target = nil
        attemptID = UUID()
        active = false
        status = message
        append(message)
        if let oldChannel {
            _ = oldChannel.close()
            append("Experimental channel closed; reconnect AirPods if audio was interrupted.")
        }
    }

    private func append(_ message: String) {
        transcript += (transcript.isEmpty ? "" : "\n") + message
    }
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", Int($0)) }.joined(separator: " ") }
    private func hexStatus(_ value: IOReturn) -> String { String(format: "0x%08x", UInt32(bitPattern: value)) }
}
