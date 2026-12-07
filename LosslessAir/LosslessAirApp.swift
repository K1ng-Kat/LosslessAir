import SwiftUI
import Combine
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
    @State private var selection: String? = "Overview"
    private var section: String { selection ?? "Overview" }
    @State private var copied = false
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Overview", systemImage: "waveform").tag("Overview")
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
                                    Text("LosslessAir is a research utility. No wireless audio transport has been unlocked yet.")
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
                                Label("Wireless lossless verification is not implemented.", systemImage: "exclamationmark.circle")
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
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
                        NSPasteboard.general.setString(model.report, forType: .string)
                        copied = true
                    } label: { Label("Copy Report", systemImage: "doc.on.doc") }
                    .help("Reports may contain personal device names or identifiers. Review before sharing.")
                    .disabled(model.scannedAt == nil || model.scanning)
                }
            }
        }
        .onReceive(timer) { _ in model.refreshRoute() }
        .alert("Report copied", isPresented: $copied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review and redact private identifiers before sharing. Nothing was uploaded.")
        }
    }
}
