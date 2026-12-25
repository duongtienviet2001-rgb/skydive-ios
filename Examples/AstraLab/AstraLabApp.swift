// ASTRA 0.2 — modified from the local-only prototype. Original UI and agent.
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
import CoreGraphics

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
    private(set) var response = ""
    private(set) var requests = 0
    private(set) var extendedBackground = false
    private(set) var preview: UIImage?
    private(set) var isRunning = false

    @ObservationIgnored private var client: DeviceHubClient?
    @ObservationIgnored private let discovery = AvailabilityObserver<[DeviceSummary]>()
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private var pairingTask: Task<Void,Never>?
    @ObservationIgnored private var connectTask: Task<Void,Never>?
    @ObservationIgnored private var eventsTask: Task<Void,Never>?
    @ObservationIgnored private var framesTask: Task<Void,Never>?
    @ObservationIgnored private var armTimeout: Task<Void,Never>?
    @ObservationIgnored private var agent: AstraVisionAgent?
    @ObservationIgnored private let backgroundJob = AstraBackgroundRun()
    @ObservationIgnored private var launchTask: Task<Void,Never>?
    @ObservationIgnored private var latestImage: CGImage?
    @ObservationIgnored private var runReady = false
    @ObservationIgnored private var runBudget = 12
    @ObservationIgnored private var runtime: CellUseRuntime?
    @ObservationIgnored private var background = false
    @ObservationIgnored private var lease: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var latestFrameDate = Date.distantPast

    var busy: Bool { preparing || pairing || connecting || closing }
    var canArm: Bool {
        connected && inputReady && portrait && frameCount > 0 && !busy && !armed && !isRunning && runtime == nil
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
                        if self.background {
                            self.latestImage = nil
                            self.runtime?.receive(frame, inputReady: self.inputReady)
                        } else if !self.armed {
                            self.latestImage = frame.image
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled, self.generation == id else { return }
                self.connecting = false; self.fail(error)
            }
        }
    }

    func capturePreview() {
        guard connected, !armed, !background, let latestImage,
              (0...2).contains(Date().timeIntervalSince(latestFrameDate)) else {
            status = "Chưa có ảnh mới để xem."; return
        }
        preview = UIImage(cgImage: latestImage)
    }

    func clearPreview() { preview = nil }

    func arm(goal: String, provider: AstraProvider, modelID: String, readOnly: Bool,
             goHome: Bool, budget: Int) {
        guard canArm, (0...2).contains(Date().timeIntervalSince(latestFrameDate)) else {
            status = "Ảnh hoặc cảm ứng chưa sẵn sàng."; return
        }
        let taskGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !taskGoal.isEmpty, taskGoal.count <= 1000, !modelName.isEmpty,
              modelName.count <= 100, (4...30).contains(budget),
              let key = AstraSecrets.read(provider), !key.isEmpty else {
            status = "Nhập yêu cầu, model và lưu khóa API trước."; return
        }
        clearEvidence()
        preview = nil; latestImage = nil
        armed = true; runReady = false; runBudget = budget
        status = "Đang chuẩn bị phiên có giám sát."
        let id = generation
        let newAgent = AstraVisionAgent(provider:provider, key:key, model:modelName,
            goal:taskGoal, readOnly:readOnly, limit:budget) { [weak self] detail, count in
            await self?.agentProgress(detail, count:count, generation:id)
        }
        agent = newAgent
        backgroundJob.request(onReady: { [weak self] extended in
            guard let self, self.generation == id, self.armed else { return }
            self.extendedBackground = extended
            self.runReady = true
            self.status = extended ? "Đã có phiên nền hữu hạn." : "iOS chỉ cấp thời gian nền ngắn. Phiên có thể dừng sớm."
            if self.background {
                if !extended { self.beginLease() }
                self.startAgent()
            } else {
                self.leaveApp(goHome:goHome, generation:id)
            }
        }, onExpire: { [weak self] in
            guard let self, self.generation == id else { return }
            self.status = "iOS kết thúc phiên nền. Không gửi lại thao tác."
            if let runtime = self.runtime { runtime.cancel("backgroundExpired") }
            else { Task { await self.disconnect(keepEvidence:true,preserveStatus:true) } }
        })
    }

    private func agentProgress(_ detail: String, count: Int, generation id: UUID) {
        guard generation == id, armed, background else { return }
        status = detail; requests = count
        backgroundJob.update(done:count,total:runBudget)
    }

    private func leaveApp(goHome: Bool, generation id: UUID) {
        status = goHome ? "Đang gửi Home. Nếu chưa thoát, tự vuốt về Home." :
            "Chuyển sang ứng dụng cần điều khiển trong 15 giây."
        if goHome, let session {
            launchTask = Task { [weak self] in
                do { try await session.command(.buttonTap(.home)) }
                catch {
                    guard let self, self.generation == id, !self.background else { return }
                    self.status = "Home chưa được nhận. Mày tự vuốt về màn hình chính trong 15 giây."
                }
            }
        }
        armTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(15)) } catch { return }
            guard let self, self.generation == id, self.armed, self.runtime == nil else { return }
            self.status = "Chưa chuyển ra ngoài ASTRA. Không gửi ảnh hay lệnh AI."
            await self.disconnect(keepEvidence:true,preserveStatus:true)
        }
    }

    func scene(_ phase: ScenePhase) {
        if phase == .background {
            background = true
            latestImage = nil; preview = nil
            if pairing || connecting || connected, !backgroundJob.running { beginLease() }
            if armed && runReady && runtime == nil { startAgent() }
            else if connected && !armed && runtime == nil {
                Task { await disconnect(keepEvidence:true) }
            }
        } else if phase == .active || phase == .inactive {
            let wasBackground = background
            background = false
            if wasBackground && runtime != nil {
                status = "Đã trở lại ASTRA. Dừng quan sát và điều khiển."
                runtime?.cancel("returnedToForeground")
            } else if wasBackground && armed {
                Task { await disconnect(keepEvidence:true) }
            }
            if phase == .active {
                endLease()
                if ready && !closing { discover() }
            }
        }
    }

    private func startAgent() {
        guard background, armed, runReady, let session, let agent, inputReady else {
            status = "Chưa có kênh cảm ứng khi bắt đầu phiên."
            Task { await disconnect(keepEvidence:true,preserveStatus:true) }; return
        }
        armTimeout?.cancel()
        isRunning = true
        var config = PhoneActionRunner.Configuration()
        config.maximumTaps = runBudget; config.maximumInputs = runBudget
        config.maximumDecisions = runBudget + 1
        config.initialDelay = 2.5; config.runTimeout = extendedBackground ? 180 : 24
        config.decisionTimeout = 28; config.maximumDecisionFrameAge = 29
        config.frameTimeout = 10; config.afterTapDelay = 1.1
        let id = generation
        let run = CellUseRuntime(runID:id, session:session, agent:agent,
                                 configuration:config, requireMatchingScreen:true)
        runtime = run
        run.onUpdate = { [weak self] snapshot in
            guard let self, self.generation == id else { return }
            self.report = snapshot
        }
        run.onEnded = { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                let result = await agent.result()
                guard self.generation == id else { return }
                self.requests = result.requests
                let completed = self.report?.status == .completed && result.claimedFinished && !result.stopped
                self.response = result.message
                if completed {
                    self.status = "AI báo đã xong. Kiểm tra kết quả trên ứng dụng đích."
                } else if self.report?.status == .completed && result.stopped {
                    self.status = result.message
                } else {
                    self.status = "Phiên đã dừng: \(self.report?.stopReason ?? "thiếu kết quả"). Không tự gửi lại lệnh."
                }
                self.backgroundJob.finish(success:completed)
                await self.disconnect(keepEvidence:true,preserveStatus:true)
            }
        }
        run.start()
    }

    func disconnect(keepEvidence: Bool = false, preserveStatus: Bool = false) async {
        guard !closing else { return }
        closing = true
        generation = UUID()
        armTimeout?.cancel(); pairingTask?.cancel(); connectTask?.cancel(); launchTask?.cancel()
        eventsTask?.cancel(); framesTask?.cancel()
        runtime?.cancel("stopped", notify: false)
        runtime = nil; agent = nil; armed = false; isRunning = false; runReady = false
        backgroundJob.finish(success:false); latestImage = nil; preview = nil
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
        response = ""; requests = 0; report = nil; preview = nil; extendedBackground = false
    }

    private func beginLease() {
        guard lease == .invalid else { return }
        lease = UIApplication.shared.beginBackgroundTask(withName: "ASTRA active session") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status = "iOS đã hết thời gian chạy nền. Phiên đã dừng."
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
    @AppStorage("astra.provider.v2") private var provider = AstraProvider.gemini
    @AppStorage("astra.model.v2") private var modelID = "gemini-3.8-flash"
    @State private var keyDraft = ""
    @State private var keyReady = false
    @State private var keyMessage = ""
    @State private var goal = ""
    @State private var readOnly = false
    @State private var goHome = true
    @State private var budget = 12
    @State private var consent = false
    @State private var showSettings = false
    @State private var showPreview = false
    private let accent = Color(red:0.47,green:0.76,blue:1)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    HStack(alignment:.center) {
                        VStack(alignment:.leading,spacing:4) {
                            Text("ASTRA").font(.system(size:38,weight:.bold,design:.rounded))
                                .tracking(2)
                            Text("Điều khiển iPhone").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { showSettings = true } label: {
                            Image(systemName:"slider.horizontal.3").font(.title2)
                                .padding(12).background(.thinMaterial,in:Circle())
                        }.accessibilityLabel("Cài đặt AI").disabled(model.armed)
                    }
                    connectionPanel
                    controlPanel
                    if model.report != nil || !model.response.isEmpty || model.requests > 0 {
                        resultPanel
                    }
                    Button(role:.destructive) {
                        consent = false; Task { await model.disconnect() }
                    } label: {
                        Label("Dừng và ngắt kết nối",systemImage:"stop.circle.fill")
                            .frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).disabled(model.closing || model.preparing)
                    Text("0.2 · Không sử dụng tài khoản Skydive. Ảnh gửi trực tiếp đến API đã chọn khi chạy phiên. Không lưu ảnh trên đĩa.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(22)
            }
            .background(Color(red:0.045,green:0.065,blue:0.105))
            .preferredColorScheme(.dark)
            .tint(accent)
            .onChange(of:phase) { _, value in model.scene(value) }
            .onAppear { keyReady = AstraSecrets.read(provider) != nil }
            .onChange(of:provider) { _, value in
                modelID = value.defaultModel; keyDraft = ""; keyMessage = ""; consent = false
                keyReady = AstraSecrets.read(value) != nil
            }
            .sheet(isPresented:$showSettings,onDismiss:{ keyDraft = ""; consent = false }) { settings }
            .sheet(isPresented:$showPreview,onDismiss:{ model.clearPreview() }) {
                VStack(spacing:14) {
                    HStack {
                        Text("Ảnh trực tiếp từ kênh thiết bị").font(.headline)
                        Spacer()
                        Button("Đóng") { showPreview = false }
                    }
                    if let image = model.preview {
                        Image(uiImage:image).resizable().scaledToFit().privacySensitive()
                    } else { Text("Không có ảnh mới.") }
                    Text("Chỉ hiển thị trong RAM, không gửi tới AI.").font(.caption)
                }.padding().preferredColorScheme(.dark)
            }
        }
    }

    private var connectionPanel: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Thiết bị").font(.headline)
                Spacer()
                Text(model.connected ? "Đã kết nối" : "Chưa kết nối")
                    .font(.caption.weight(.semibold)).foregroundStyle(model.connected ? Color.green : Color.gray)
            }
            HStack {
                Label(model.inputReady ? "Cảm ứng sẵn sàng" : "Chờ cảm ứng",
                      systemImage:model.inputReady ? "checkmark.circle" : "circle.dotted")
                Spacer()
                Text("\(model.frameCount) ảnh").monospacedDigit()
            }.font(.subheadline)
            Text(model.status).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            if !model.connected {
                Button(model.ready ? "Tìm lại thiết bị" : "Bắt đầu kết nối") {
                    Task { await model.prepare() }
                }.buttonStyle(.borderedProminent).disabled(model.busy)
                if model.ready {
                    if let code = model.code {
                        Text(code).font(.system(size:34,weight:.bold,design:.monospaced)).privacySensitive()
                        Text("Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển. Nhập mã ghép đôi trên iPhone.")
                            .font(.caption)
                    }
                    ForEach(model.devices) { device in
                        Button { model.connect(device) } label: {
                            HStack {
                                Text(device.name); Spacer()
                                Text(device.reachability == .reachable ? "Kết nối" : "Đang tìm")
                            }
                        }.buttonStyle(.bordered).disabled(model.busy || device.reachability != .reachable)
                    }
                    Button("Ghép đôi iPhone") { model.pair() }.buttonStyle(.bordered).disabled(model.busy)
                }
            } else if !model.armed {
                Button("Xem ảnh kênh màn hình") {
                    model.capturePreview()
                    if model.preview != nil { showPreview = true }
                }.buttonStyle(.bordered)
            }
            if model.busy { ProgressView() }
        }.panel()
    }

    private var controlPanel: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Yêu cầu ASTRA").font(.headline)
                Spacer()
                Button(provider.title) { showSettings = true }.font(.subheadline)
                    .disabled(model.armed)
            }
            if !keyReady {
                Button("Thiết lập khóa API riêng") { showSettings = true }.buttonStyle(.bordered)
            }
            TextField("Ví dụ: mở Máy tính rồi bấm 7",text:$goal,axis:.vertical)
                .lineLimit(3...5).padding(12)
                .background(.black.opacity(0.25),in:RoundedRectangle(cornerRadius:12))
                .disabled(model.armed)
            Toggle("Chỉ quan sát, không thao tác",isOn:$readOnly).disabled(model.armed)
            Toggle("Bắt đầu từ màn hình chính",isOn:$goHome).disabled(model.armed)
            Stepper("Ngân sách phiên: \(budget) ảnh",value:$budget,in:4...30,step:2)
                .font(.subheadline).disabled(model.armed)
            Text("Tăng số ảnh có thể tăng chi phí API. Không phải hạn mức theo giờ hoặc tuần.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle(isOn:$consent) {
                Text("Đồng ý gửi ảnh đang thấy đến \(provider.title) trong phiên này.")
                    .font(.subheadline)
            }.disabled(model.armed)
            Button {
                model.arm(goal:goal,provider:provider,modelID:modelID,readOnly:readOnly,
                          goHome:goHome,budget:budget)
                consent = false
            } label: {
                Label(model.armed ? "Phiên đang chuẩn bị" : "Bắt đầu",systemImage:"play.fill")
                    .font(.headline).frame(maxWidth:.infinity).padding(.vertical,6)
            }.buttonStyle(.borderedProminent)
                .disabled(!model.canArm || !keyReady || goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !consent)
            Text("Giữ máy mở khóa. Không nhập mật khẩu hoặc mở ngân hàng/tin nhắn riêng tư trong phiên. Quay về ASTRA để dừng.")
                .font(.caption).foregroundStyle(.secondary)
        }.panel()
    }

    private var resultPanel: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Kết quả phiên").font(.headline)
            Text("Yêu cầu API đã thử: \(model.requests)")
            if let report = model.report {
                Text("Lệnh được kênh thiết bị nhận: \(report.acceptedInputCount)")
                if let reason = report.stopReason { Text("Mã dừng: \(reason)").font(.caption).foregroundStyle(.secondary) }
            }
            if !model.response.isEmpty {
                Text(model.response).privacySensitive().textSelection(.enabled)
            }
            Text("AI tự báo hoàn tất không phải bằng chứng chắc chắn; kiểm tra ứng dụng đích.")
                .font(.caption).foregroundStyle(.secondary)
        }.panel()
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Nhà cung cấp trực tiếp") {
                    Picker("API",selection:$provider) {
                        ForEach(AstraProvider.allCases) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented)
                    TextField("Mã model hỗ trợ ảnh",text:$modelID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text(provider.host).font(.caption).foregroundStyle(.secondary)
                }
                Section("Khóa API") {
                    Text(keyReady ? "Đã lưu trong Keychain" : "Chưa có khóa")
                    SecureField("Nhập khóa riêng",text:$keyDraft)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    Button("Lưu khóa") {
                        if AstraSecrets.save(keyDraft,for:provider) {
                            keyReady = true; keyDraft = ""; keyMessage = "Đã lưu."
                        } else { keyMessage = "Không lưu được. Kiểm tra khóa." }
                    }.disabled(keyDraft.isEmpty)
                    Button("Xóa khóa",role:.destructive) {
                        AstraSecrets.remove(provider); keyDraft = ""; keyReady = false; keyMessage = "Đã xóa."
                    }
                    if !keyMessage.isEmpty { Text(keyMessage).font(.caption) }
                }
                Section("Quyền riêng tư") {
                    Text("Không dùng OpenAI/Google qua trung gian Skydive. Nhà cung cấp API vẫn nhận ảnh, yêu cầu và xử lý theo chính sách của họ. Bộ lọc màn hình nhạy cảm chỉ giảm rủi ro, không bảo đảm phát hiện hết. Không dùng trên màn hình riêng tư.")
                }
            }.navigationTitle("Cài đặt AI")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Xong") { showSettings = false } } }
        }.preferredColorScheme(.dark)
    }
}

private extension View {
    func panel() -> some View {
        self.frame(maxWidth:.infinity,alignment:.leading).padding(18)
            .background(Color.white.opacity(0.055),in:RoundedRectangle(cornerRadius:20))
            .overlay { RoundedRectangle(cornerRadius:20).strokeBorder(Color.white.opacity(0.08)) }
    }
}
