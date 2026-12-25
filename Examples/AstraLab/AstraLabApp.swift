// Astra Lab — local-only supervised experiment.
// Uses Apache-2.0 cell-use transport APIs; see NOTICE and THIRD_PARTY_NOTICES.md.
import SwiftUI
import UIKit
import Observation
import Foundation
import DeviceHubClient
import DeviceHubCore
import DeviceHubDiagnostics
import DeviceHubLive
import DeviceHubMedia
import DeviceHubPersistence
import DeviceHubTransport
import PhoneProbeCore
import CellUse
import CellUseRuntime
import Vision

// The only allowed input is one tap of the key 7 on a recognized Calculator
// digit grid showing 0. A new observation must verify the resulting 7.
// No arbitrary coordinates, account sign-in, Internet AI, or external commands.
actor CalculatorTrial: PhoneAgent {
    private var before: Data?
    private var after: Data?

    func nextAction(for observation: PhoneObservation) async throws -> PhoneDecision {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(data: observation.screenshotPNG, options: [:]).perform([request])
        try Task.checkCancellation()
        let tokens = (request.results ?? []).compactMap { item -> ScreenText? in
            guard let candidate = item.topCandidates(1).first, candidate.confidence >= 0.70 else { return nil }
            return ScreenText(candidate.string, x: Double(item.boundingBox.midX),
                              y: Double(1 - item.boundingBox.midY))
        }
        guard let screen = CalculatorScreen.detect(tokens) else {
            return PhoneDecision(observation: observation, action: .wait(seconds: 0.8))
        }
        if observation.acceptedInputCount == 0 && screen.display == "0" {
            before = observation.screenshotPNG
            return PhoneDecision(observation: observation, action: .tap(x: screen.sevenX, y: screen.sevenY))
        }
        if observation.acceptedInputCount == 1 && screen.display == "7" {
            after = observation.screenshotPNG
            return PhoneDecision(observation: observation, action: .finish)
        }
        return PhoneDecision(observation: observation, action: .wait(seconds: 0.8))
    }

    func evidence() -> (Data?, Data?) { (before, after) }
}

@MainActor @Observable
final class AstraLabModel {
    private(set) var status = "Bật VPN loopback, Wi-Fi và bắt đầu kết nối."
    private(set) var devices: [DeviceSummary] = []
    private(set) var ready = false
    private(set) var preparing = false
    private(set) var pairing = false
    private(set) var connecting = false
    private(set) var closing = false
    private(set) var connected = false
    private(set) var code: String?
    private(set) var frameCount = 0
    private(set) var inputReady = false
    private(set) var portrait = false
    private(set) var armed = false
    private(set) var report: PhoneActionRunner.Snapshot?
    private(set) var beforeImage: Data?
    private(set) var afterImage: Data?
    private(set) var passed = false

    @ObservationIgnored private var client: DeviceHubClient?
    @ObservationIgnored private let discovery = AvailabilityObserver<[DeviceSummary]>()
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private var pairingTask: Task<Void,Never>?
    @ObservationIgnored private var connectTask: Task<Void,Never>?
    @ObservationIgnored private var eventsTask: Task<Void,Never>?
    @ObservationIgnored private var framesTask: Task<Void,Never>?
    @ObservationIgnored private var armTimeout: Task<Void,Never>?
    @ObservationIgnored private var trial: CalculatorTrial?
    @ObservationIgnored private var runtime: CellUseRuntime?
    @ObservationIgnored private var background = false
    @ObservationIgnored private var lease: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var latestFrameDate = Date.distantPast

    var busy: Bool { preparing || pairing || connecting || closing }
    var canArm: Bool {
        connected && inputReady && portrait && frameCount > 0 && !busy && !armed && runtime == nil
    }

    func prepare() async {
        guard !busy, !connected else { return }
        preparing = true
        defer { preparing = false }
        do {
            let route = try ConnectionRoute(mode: .localVPN, peer: "10.7.0.1")
            guard VPNRouteCheck.status(for: route) == .tunnel else {
                status = "Chưa thấy đường VPN nội bộ 10.7.0.1. Kiểm tra Clash Mi / loopback."
                return
            }
            if client == nil {
                let dir = try FileManager.default.url(for: .applicationSupportDirectory,
                    in: .userDomainMask, appropriateFor: nil, create: true)
                let diagnostics = try DeviceHubDiagnosticsRuntime.live(applicationSupportDirectory: dir)
                let native = RoutedNativeClient.wrap(try NativeSessionClient.deviceHubLive(probeScreenshots: true),
                    route: route, diagnostics: RouteDiagnostics(mode: route.mode))
                let configuration = try DeviceHubTransportConfiguration(controllerDisplayName: "Astra Lab",
                    controllerModel: "Mac17,7", remoteTargetPolicy: .authenticatedDevices)
                let persistence = PairingPersistenceClient.live(
                    descriptor: .pairingVault(service: "\(Bundle.main.bundleIdentifier ?? "AstraLab").pairing"))
                client = DeviceHubClient.live(nativeSessions: native, configuration: configuration,
                    diagnostics: diagnostics.recorder, pairingPersistence: persistence)
            }
            guard let client else { return }
            devices = try await client.pairedDevices()
            ready = true
            status = devices.isEmpty ? "Chưa ghép đôi. Nhấn Ghép đôi iPhone." : "Đang tìm thiết bị đã ghép đôi."
            discover()
        } catch { fail(error) }
    }

    private func discover() {
        guard let client, !discovery.isRunning else { return }
        discovery.start(source: { client.availability() }, onValue: { [weak self] list in
            self?.devices = list
        }, onEnd: { [weak self] _ in
            guard let self, !self.closing else { return }
            self.status = "Tìm thiết bị đã dừng. Có thể thử tìm lại."
        })
    }

    func pair() {
        guard ready, !busy, !connected, let client else { return }
        generation = UUID()
        let id = generation
        pairing = true
        code = nil
        status = "Đợi mã sáu số xuất hiện."
        discover()
        pairingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == id {
                    self.pairing = false; self.code = nil; self.endLease()
                }
            }
            do {
                for try await event in client.pair(PairingRequest()) {
                    guard !Task.isCancelled, self.generation == id else { return }
                    switch event {
                    case .advertising: self.status = "Đang chuẩn bị ghép đôi nội bộ."
                    case .waitingForCodeEntry(let value):
                        self.code = value.displayValue
                        self.status = "Nhập mã này trong Chế độ nhà phát triển của iPhone."
                    case .saving: self.code = nil; self.status = "Đang lưu ghép đôi trong Keychain."
                    case .paired(let device):
                        if !self.devices.contains(where: { $0.id == device.id }) { self.devices.append(device) }
                        self.status = "Đã ghép đôi. Quay lại Astra Lab để kết nối."
                    }
                }
            } catch {
                if !Task.isCancelled, self.generation == id { self.fail(error) }
            }
        }
    }

    func connect(_ device: DeviceSummary) {
        guard ready, !busy, !connected, let client,
              devices.contains(where: { $0.id == device.id && $0.reachability == .reachable }) else { return }
        generation = UUID()
        let id = generation
        clearEvidence()
        frameCount = 0; inputReady = false; portrait = false
        connecting = true; status = "Đang mở phiên điều khiển nội bộ."
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let opened = try await client.connect(device.id)
                guard !Task.isCancelled, self.generation == id else {
                    await opened.disconnect(); return
                }
                self.session = opened
                self.connecting = false; self.connected = true
                self.status = "Đang chờ ảnh màn hình và kênh cảm ứng."
                self.eventsTask = Task { [weak self] in
                    do {
                        for try await item in opened.events {
                            guard let self, !Task.isCancelled, self.generation == id,
                                  item.generation.rawValue == opened.id.rawValue else { return }
                            switch item.event {
                            case .phaseChanged(let phase):
                                if !self.armed && self.runtime == nil { self.status = phase.title }
                            case .hidReadinessChanged(let value):
                                self.inputReady = value == .ready
                                self.runtime?.updateInputReadiness(self.inputReady)
                            case .ended(let error):
                                if let error { self.fail(error) }
                                else { self.status = "Phiên kết nối đã đóng." }
                                await self.disconnect(keepEvidence: true, preserveStatus: true)
                                return
                            default: break
                            }
                        }
                        guard let self, !Task.isCancelled, self.generation == id else { return }
                        self.status = "Phiên kết nối đã đóng."
                        await self.disconnect(keepEvidence: true, preserveStatus: true)
                    } catch {
                        guard let self, !Task.isCancelled, self.generation == id else { return }
                        self.fail(error)
                        await self.disconnect(keepEvidence: true, preserveStatus: true)
                    }
                }
                self.framesTask = Task { [weak self] in
                    for await frame in opened.frames {
                        guard let self, !Task.isCancelled, self.generation == id,
                              frame.metadata.generation.rawValue == opened.id.rawValue else { return }
                        self.frameCount += 1
                        self.portrait = frame.metadata.orientation == .portrait
                        self.latestFrameDate = frame.metadata.receivedAt
                        // Outside an explicitly armed test, discard screenshot content.
                        if self.background { self.runtime?.receive(frame, inputReady: self.inputReady) }
                    }
                }
            } catch {
                guard !Task.isCancelled, self.generation == id else { return }
                self.connecting = false; self.fail(error)
            }
        }
    }

    func arm() {
        guard canArm, (0...2).contains(Date().timeIntervalSince(latestFrameDate)) else {
            status = "Ảnh màn hình chưa đủ mới. Chờ thêm rồi thử lại."; return
        }
        clearEvidence()
        armed = true
        status = "Trong 12 giây, mở Máy tính ở chế độ thường, xóa về 0 và giữ nguyên. Không chạm vào màn hình."
        let id = generation
        armTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.generation == id, self.armed, self.runtime == nil else { return }
            self.status = "Hết thời gian chuyển sang Máy tính. Không gửi thao tác."
            await self.disconnect(keepEvidence: false, preserveStatus: true)
        }
    }

    func scene(_ phase: ScenePhase) {
        if phase == .background {
            background = true
            if pairing || connecting || connected { beginLease() }
            if armed && runtime == nil { startTrial() }
            else if connected && runtime == nil {
                Task { await disconnect(keepEvidence: true) }
            }
        } else if phase == .active {
            let wasBackground = background
            background = false
            endLease()
            if wasBackground && runtime != nil {
                status = "Đã quay lại Astra Lab: dừng phép thử."
                runtime?.cancel("returnedToForeground")
            }
            if ready && !closing { discover() }
        }
    }

    private func startTrial() {
        guard background, armed, let session, inputReady else {
            Task { await disconnect(keepEvidence: true) }; return
        }
        armTimeout?.cancel()
        let agent = CalculatorTrial()
        trial = agent
        var config = PhoneActionRunner.Configuration()
        config.maximumTaps = 1; config.maximumInputs = 1; config.maximumDecisions = 8
        config.initialDelay = 4; config.runTimeout = 19
        let id = generation
        let run = CellUseRuntime(runID: id, session: session, agent: agent, configuration: config)
        runtime = run
        run.onUpdate = { [weak self] snapshot in
            guard let self, self.generation == id else { return }
            self.report = snapshot
        }
        run.onEnded = { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                let (before, after) = await agent.evidence()
                guard self.generation == id else { return }
                self.passed = self.report?.status == .completed && self.report?.acceptedTapCount == 1 && before != nil && after != nil
                if self.passed {
                    self.beforeImage = before; self.afterImage = after
                    self.status = "Đã xác minh: màn hình Máy tính từ 0 thành 7 sau một lần chạm."
                } else {
                    self.status = "Chưa xác minh được 0 → 7. Không tự thử lại. Lý do: \(self.report?.stopReason ?? "thiếu kết quả")"
                }
                await self.disconnect(keepEvidence: true, preserveStatus: true)
            }
        }
        run.start()
    }

    func disconnect(keepEvidence: Bool = false, preserveStatus: Bool = false) async {
        guard !closing else { return }
        closing = true
        generation = UUID()
        armTimeout?.cancel(); pairingTask?.cancel(); connectTask?.cancel()
        eventsTask?.cancel(); framesTask?.cancel()
        runtime?.cancel("stopped", notify: false)
        runtime = nil; trial = nil; armed = false
        code = nil; pairing = false; connecting = false
        let previous = session
        session = nil; connected = false; inputReady = false; portrait = false
        endLease()
        await discovery.stop()
        if let previous { await previous.disconnect() }
        if !keepEvidence { clearEvidence(); frameCount = 0 }
        if !preserveStatus { status = "Đã dừng. Muốn thử lại, nhấn Tìm lại." }
        closing = false
    }

    func clearEvidence() {
        beforeImage = nil; afterImage = nil; report = nil; passed = false
    }

    private func beginLease() {
        guard lease == .invalid else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "Astra Lab supervised test") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status = "iOS đã hết thời gian chạy nền. Phiên thử bị dừng."
                await self.disconnect(keepEvidence: true, preserveStatus: true)
            }
        }
    }

    private func endLease() {
        guard lease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease); lease = .invalid
    }

    private func fail(_ error: Error) {
        if let failure = error as? DeviceHubError {
            status = "\(failure.userFacing.title). \(failure.userFacing.message)"
        } else { status = "Kết nối thất bại. Kiểm tra VPN, quyền mạng nội bộ và Developer Disk Image." }
    }
}

@main
struct AstraLabApp: App {
    var body: some Scene { WindowGroup { AstraLabView() } }
}

struct AstraLabView: View {
    @State private var model = AstraLabModel()
    @Environment(\.scenePhase) private var phase
    private let accent = Color(red: 0.42, green: 0.89, blue: 0.78)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ASTRA").font(.system(size: 35, weight: .heavy, design: .monospaced))
                        Text("Phòng thử nghiệm nội bộ").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "scope").font(.system(size: 36, weight: .light)).foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Kết nối iPhone").font(.headline)
                    HStack {
                        Label(model.connected ? "Đã kết nối" : "Chưa kết nối", systemImage: "link")
                        Spacer()
                        Text("Ảnh: \(model.frameCount)").monospacedDigit()
                    }.font(.subheadline)
                    HStack {
                        Label(model.inputReady ? "Cảm ứng sẵn sàng" : "Chờ cảm ứng",
                              systemImage: model.inputReady ? "checkmark.circle" : "circle.dotted")
                        Spacer()
                        Text("Nội bộ").foregroundStyle(accent)
                    }.font(.subheadline)
                    Text(model.status).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.connected {
                        Button(model.ready ? "Tìm lại thiết bị" : "Bắt đầu kết nối") {
                            Task { await model.prepare() }
                        }.buttonStyle(.borderedProminent).disabled(model.busy)
                        if model.ready {
                            Button("Ghép đôi iPhone") { model.pair() }
                                .buttonStyle(.bordered).disabled(model.busy)
                            if let code = model.code {
                                Text(code).font(.system(size: 36, weight: .bold, design: .monospaced))
                                    .privacySensitive()
                                Text("Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển → Ghép đôi Astra Lab. Nhập mã trên chính iPhone này.")
                                    .font(.caption)
                            }
                            ForEach(model.devices) { device in
                                Button {
                                    model.connect(device)
                                } label: {
                                    HStack {
                                        Text(device.name)
                                        Spacer()
                                        Text(device.reachability == .reachable ? "Kết nối" : "Đang tìm")
                                    }.font(.subheadline)
                                }.buttonStyle(.bordered).disabled(model.busy || device.reachability != .reachable)
                            }
                        }
                    }
                    if model.busy { ProgressView() }
                }.panel()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Phép thử: Máy tính 0 → 7").font(.headline)
                    Text("Chỉ chạy một lần chạm khi đọc được đầy đủ bàn phím số và màn hình đang là 0. Sau đó đọc lại kết quả. Không dùng trong ứng dụng ngân hàng hay màn hình riêng tư.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Chạy thử trên Máy tính") { model.arm() }
                        .buttonStyle(.borderedProminent).disabled(!model.canArm)
                    if model.armed { Text("Mở Máy tính ngay, chờ khoảng 20 giây rồi quay lại.").foregroundStyle(accent) }
                    if let report = model.report {
                        Text("Thao tác được xác nhận: \(report.acceptedTapCount) / 1").font(.subheadline)
                    }
                    if model.passed, let before = model.beforeImage, let after = model.afterImage {
                        Text("Đã xác minh kết quả").font(.headline).foregroundStyle(accent)
                        HStack(alignment: .top, spacing: 12) {
                            evidenceImage(before, title: "Trước")
                            evidenceImage(after, title: "Sau")
                        }
                        Button("Xóa ảnh thử nghiệm") { model.clearEvidence() }.buttonStyle(.bordered)
                    }
                }.panel()
                Button(role: .destructive) {
                    Task { await model.disconnect() }
                } label: {
                    Label("Dừng và ngắt kết nối", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).disabled(model.closing || model.preparing)
                Text("Bản 0.1 · Không đăng nhập ChatGPT, không gửi ảnh cho mô hình AI. Ảnh kết quả chỉ lưu trong RAM và mất khi thoát hẳn ứng dụng.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }
        .background(Color(red: 0.055, green: 0.09, blue: 0.11).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(accent)
        .onChange(of: phase) { _, value in model.scene(value) }
    }

    @ViewBuilder private func evidenceImage(_ data: Data, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption)
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                    .privacySensitive()
            }
        }.frame(maxWidth: .infinity)
    }
}

private extension View {
    func panel() -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08)) }
    }
}
