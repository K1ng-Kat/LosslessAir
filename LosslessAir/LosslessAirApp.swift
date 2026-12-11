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
                                Text("This reconnects your selected paired AirPods and attempts a real ULLA session during connection establishment. Audio will briefly stop. It does not force a radio mode or establish lossless playback. Connect your AirPods normally before starting. The synchronous Bluetooth API may pause the interface for up to 20 seconds; a connection timeout stops the experiment immediately.")
                                    .foregroundStyle(.secondary)
                                Picker("AirPods", selection: $ulla.selected) {
                                    Text("Select paired AirPods").tag("")
                                    ForEach(ulla.devices) { item in Text(item.name + (item.connected ? " — Connected" : " — Disconnected")).tag(item.id) }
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
final class ULLAConnection: NSObject, ObservableObject, IOBluetoothL2CAPChannelDelegate {
    struct Target: Identifiable {
        let id: String
        let name: String
        let connected: Bool
    }
    @Published var devices: [Target] = []
    @Published var selected = ""
    @Published private(set) var active = false
    @Published private(set) var status = "Ready"
    @Published private(set) var transcript = ""
    private enum Phase { case idle, reconnecting, opening, service, settling, session, observing }
    private var phase: Phase = .idle
    private var channel: IOBluetoothL2CAPChannel?
    private var timeout: DispatchWorkItem?
    private var target: IOBluetoothDevice?
    private var attemptID = UUID()
    private var openAttempts = 0
    private var sessionSentAt: Date?
    private var closePending = false
    private var accepted = false
    private var incomingPackets = 0

    func refresh() {
        guard !active else { return }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        devices = paired.compactMap { d in
            guard let name = d.name, name.localizedCaseInsensitiveContains("AirPods"),
                  let address = d.addressString else { return nil }
            return Target(id: address, name: name, connected: d.isConnected())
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
        guard device.isConnected() else {
            status = "AirPods are not connected to this Mac."
            append("Preflight stopped: selected paired device is disconnected. No L2CAP request sent.")
            append("Wear the AirPods, connect them in System Settings > Bluetooth, then refresh devices and retry.")
            refresh()
            return
        }
        active = true
        target = device
        attemptID = UUID()
        openAttempts = 0
        sessionSentAt = nil
        closePending = false
        accepted = false
        incomingPackets = 0
        let id = attemptID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.active, self.attemptID == id else { return }
            self.reconnectAndOpen()
        }
    }

    // A documented macOS interoperability observation: accessory-channel opens
    // succeed during fresh ACL establishment, but may time out in steady state.
    // https://github.com/BorgoGustavo/airpods-ctl/blob/master/docs/aap-protocol-notes.md
    private func reconnectAndOpen() {
        guard active, let device = target else { return }
        guard device.isConnected() else {
            waitForNormalConnection(id: attemptID, remaining: 20)
            return
        }
        phase = .opening
        openAttempts += 1
        status = "Opening accessory channel (attempt \(openAttempts) of 3)"
        append("Attempt \(openAttempts): initially connected = \(device.isConnected())")
        if device.isConnected() {
            let result = device.closeConnection()
            append("Disconnect request: " + hexStatus(result))
            guard result == 0 else { finish("Could not disconnect; disconnect manually and retry."); return }
        }
        // The synchronous API returns the actual completion status. Start it
        // immediately after closeConnection rather than waiting for an ACL poll:
        // the system's own automatic reconnect can otherwise win the race.
        var candidate: IOBluetoothL2CAPChannel?
        let began = Date()
        let result = device.openL2CAPChannelSync(&candidate, withPSM: 0x1001, delegate: self)
        append("Synchronous L2CAP result: " + hexStatus(result) +
               String(format: " (%.2f s)", Date().timeIntervalSince(began)))
        guard result == 0, let opened = candidate else {
            if let candidate { _ = candidate.close() }
            if UInt32(bitPattern: result) == 0xe00002d6 {
                finish("Bluetooth connection timed out (0xe00002d6). No ULLA command sent. Reconnect the AirPods normally before retrying.")
                return
            }
            retryOpen("Open did not complete successfully.")
            return
        }
        channel = opened
        phase = .service
        status = "Negotiating accessory service 4"
        append("L2CAP open succeeded; outgoing MTU: \(opened.outgoingMTU)")
        send([0,0,4,0,1,0,2,0,0,0,0,0,0,0,0,0], label: "Open service")
        if active { armTimeout(8, message: "No accepted service-open response within 8 seconds.") }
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
            finish("Three synchronous attempts failed. No ULLA command was sent. Reconnect AirPods normally and check Bluetooth permission.")
            return
        }
        let id = attemptID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.active, self.attemptID == id else { return }
            self.waitForNormalConnection(id: id, remaining: 20)
        }
    }

    private func waitForNormalConnection(id: UUID, remaining: Int) {
        guard active, attemptID == id, let device = target else { return }
        if device.isConnected() {
            append("Normal Bluetooth connection restored; retrying accessory channel.")
            reconnectAndOpen()
            return
        }
        phase = .reconnecting
        status = "Waiting for AirPods to reconnect normally"
        guard remaining > 0 else {
            finish("AirPods did not reconnect within five seconds. Connect them in Bluetooth settings and retry. No ULLA command sent.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.waitForNormalConnection(id: id, remaining: remaining - 1)
        }
    }

    func l2capChannelOpenComplete(_ opened: IOBluetoothL2CAPChannel!, status result: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, let opened, self.channel === opened else { return }
            self.append("Open delegate callback: " + self.hexStatus(result))
        }
    }

    func l2capChannelData(_ source: IOBluetoothL2CAPChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let source, let pointer, length > 0, length <= 65535 else { return }
        let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: length))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.channel === source else { return }
            self.receive(bytes)
        }
    }

    func l2capChannelClosed(_ closed: IOBluetoothL2CAPChannel!) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, let closed, self.channel === closed else { return }
            guard !self.closePending else { return }
            self.closePending = true
            let elapsed = self.sessionSentAt.map { String(format: "%.3f s after start", Date().timeIntervalSince($0)) } ?? "before start"
            self.append("L2CAP close callback: \(elapsed); baseband connected = \(self.target?.isConnected() ?? false)")
            self.timeout?.cancel()
            let id = self.attemptID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.active, self.attemptID == id, self.closePending else { return }
                self.channel = nil
                if self.accepted {
                    self.finish("Accessory accepted ULLA request, then the channel closed. Radio and lossless NOT verified.")
                } else if self.sessionSentAt != nil {
                    self.finish("Channel closed after ULLA request without a status reply. Cause unconfirmed; inspect Bluetooth logs.")
                } else {
                    self.finish("Channel closed before ULLA request. No session command sent.")
                }
            }
        }
    }

    private func receive(_ bytes: [UInt8]) {
        guard bytes.count >= 4 else { return }
        incomingPackets += 1
        let type = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        let service = UInt16(bytes[2]) | (UInt16(bytes[3]) << 8)
        if phase == .service && type == 1 && service == 4 && bytes.count >= 10 {
            append("RX service-open reply: " + hex(Array(bytes.prefix(10))))
            guard bytes[4] == 0 else { finish("Service refused, status " + hex([bytes[4]])); return }
            guard !closePending else { return }
            phase = .settling
            timeout?.cancel()
            status = "Accessory service accepted; allowing initialization"
            append("Service 4 accepted. Waiting 2 seconds before mode 0 (matching the upstream probe's default open wait).")
            let id = attemptID
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.active, self.attemptID == id, self.phase == .settling, !self.closePending else { return }
                guard self.target?.isConnected() == true else {
                    self.finish("Baseband disconnected before ULLA start. No session command sent.")
                    return
                }
                self.phase = .session
                self.status = "Requesting ULLA session"
                self.sessionSentAt = Date()
                self.append("Baseband connected; sending mode 0.")
                self.send([4,0,4,0,0x36,0,0], label: "Start ULLA session")
                if self.active && !self.closePending {
                    self.armTimeout(12, message: "No ULLA status reply within 12 seconds. No lossless connection verified.")
                }
            }
            return
        }

        // Inspect possible coalesced status signatures without logging unrelated
        // payloads. Embedded signatures are not verified frame boundaries.
        let signature: [UInt8] = [4,0,4,0,0x37,0]
        if bytes.count >= 10 {
            for offset in 0...(bytes.count - 10) {
                guard bytes[offset..<(offset+6)].elementsEqual(signature) else { continue }
                let frame = Array(bytes[offset..<(offset+10)])
                let code = UInt32(frame[6]) | (UInt32(frame[7]) << 8)
                    | (UInt32(frame[8]) << 16) | (UInt32(frame[9]) << 24)
                if phase != .session {
                    append("Status-like notification outside request window (offset \(offset)); not counted as a reply.")
                    continue
                }
                if offset != 0 {
                    append("Embedded status-like signature at offset \(offset): " + String(format: "0x%08x", code) + " (unconfirmed frame boundary)")
                    continue
                }
                append("RX ULLA status: " + hex(frame))
                switch code {
                case 0:
                    accepted = true
                    phase = .observing
                    status = "Session request accepted — observing radio"
                    append("Accessory status 0 received. Keeping channel open for 20 seconds; no stream or controller commands sent.")
                    if !closePending {
                        armTimeout(20, message: "Accessory accepted ULLA request. Controller transition and lossless audio remain unverified.")
                    }
                case 0x1776:
                    finish("Other earbud not ready (0x1776). Connect both AirPods and retry.")
                default:
                    finish("Accessory refused session: " + String(format: "0x%08x", code))
                }
                return
            }
        }
        if type == 4 && service == 4 && bytes.count >= 6 {
            let opcode = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
            append("RX accessory notification opcode " + String(format: "0x%04x", Int(opcode)) + " (\(bytes.count) bytes; payload omitted)")
        } else {
            append("RX packet (\(bytes.count) bytes; payload omitted)")
        }
    }

    private func send(_ bytes: [UInt8], label: String) {
        guard let channel else { finish("No channel available."); return }
        append("TX " + label + ": " + hex(bytes))
        var buffer = bytes
        let result = buffer.withUnsafeMutableBytes { ptr in
            channel.writeSync(ptr.baseAddress!, length: UInt16(ptr.count))
        }
        append("TX result: " + hexStatus(result))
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
        closePending = false
        append("Received packets: \(incomingPackets)")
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
