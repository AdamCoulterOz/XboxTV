import Observation
import SwiftUI

struct CloudStreamView: View {
    let onDismiss: () -> Void
    @State private var model: CloudStreamModel

    init(request: StreamLaunchRequest, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        _model = State(initialValue: CloudStreamModel(request: request))
    }

    var body: some View {
        ZStack {
            StreamVideoSurface(client: model.webRTC)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .background(.black)

            if model.phase != .connected {
                StreamLoadingView(
                    request: model.request,
                    artworkURL: model.backgroundArtworkURL,
                    phase: model.phase,
                    canDismiss: model.phase.isFailure,
                    onDismiss: onDismiss
                )
                .transition(.opacity)
            }
        }
        .background(.black)
        .task {
            await model.start()
        }
        .onChange(of: model.shouldDismiss) { _, shouldDismiss in
            if shouldDismiss {
                onDismiss()
            }
        }
        .onDisappear {
            Task {
                await model.stop()
            }
        }
    }
}

private struct StreamLoadingView: View {
    let request: StreamLaunchRequest
    let artworkURL: URL?
    let phase: StreamStartupPhase
    let canDismiss: Bool
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            loadingBackground

            loadingPanel
        }
    }

    @ViewBuilder
    private var loadingPanel: some View {
        if #available(tvOS 26.0, *) {
            panelContent
                .padding(.horizontal, 64)
                .padding(.vertical, 48)
                .frame(maxWidth: 980)
                .glassEffect(.regular, in: .rect(cornerRadius: 44))
                .padding(.horizontal, 90)
        } else {
            panelContent
                .padding(.horizontal, 64)
                .padding(.vertical, 48)
                .frame(maxWidth: 980)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 44, style: .continuous)
                        .stroke(.white.opacity(0.16), lineWidth: 1)
                }
                .padding(.horizontal, 90)
        }
    }

    private var panelContent: some View {
        VStack(spacing: 28) {
            ProgressView()
                .controlSize(.large)
                .opacity(phase.isFailure ? 0 : 1)

            VStack(spacing: 12) {
                Text(phase.title)
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))

                Text(request.title)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

                Text(phase.detail)
                    .font(.system(size: 25, weight: .regular))
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 820)
            }

            if canDismiss {
                dismissButton
                    .padding(.top, 8)
            }

            Text("Hold L3 + R3 to end the stream cleanly")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.40))
                .opacity(phase.isFailure ? 0 : 1)
        }
    }

    @ViewBuilder
    private var dismissButton: some View {
        if #available(tvOS 26.0, *) {
            Button {
                onDismiss()
            } label: {
                Label("Back to Xbox", systemImage: "chevron.left")
                    .font(.system(size: 28, weight: .semibold))
            }
            .buttonStyle(.glassProminent)
        } else {
            Button {
                onDismiss()
            } label: {
                Label("Back to Xbox", systemImage: "chevron.left")
                    .font(.system(size: 28, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var loadingBackground: some View {
        if let artworkURL {
            AsyncImage(url: artworkURL) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .saturation(0.88)
                    .brightness(-0.10)
                    .overlay(.ultraThinMaterial.opacity(0.18))
                    .overlay(Color.black.opacity(0.48))
            } placeholder: {
                AppBackground()
                    .overlay(Color.black.opacity(0.24))
            }
            .ignoresSafeArea()
        } else {
            AppBackground()
                .overlay(Color.black.opacity(0.24))
        }
    }
}

@MainActor
@Observable
final class CloudStreamModel {
    let request: StreamLaunchRequest
    let webRTC = WebRTCStreamClient()

    private(set) var phase: StreamStartupPhase = .idle
    private(set) var shouldDismiss = false
    private(set) var backgroundArtworkURL: URL?

    @ObservationIgnored private let auth = MicrosoftDeviceAuthService()
    @ObservationIgnored private let catalog = XboxCatalogService()
    @ObservationIgnored private let profile = AppleTVStreamProfile.current
    @ObservationIgnored private let sdpProcessor = StreamingSDPProcessor()
    @ObservationIgnored private let iceExpander = ICECandidateExpander()
    @ObservationIgnored private let diagnostics = StreamDiagnostics()
    @ObservationIgnored private let inputQueue = InputQueue()
    @ObservationIgnored private var api: XCloudStreamAPI?
    @ObservationIgnored private var sessionPath: String?
    @ObservationIgnored private var keepaliveTask: Task<Void, Never>?
    @ObservationIgnored private var controllerBridge: ControllerInputBridge?
    @ObservationIgnored private var controlChannel: ControlChannel?
    @ObservationIgnored private var messageChannel: MessageChannel?
    @ObservationIgnored private var inputChannel: InputChannel?
    @ObservationIgnored private var inputProtocolVersion = 1
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var messageHandshakeCompleted = false
    @ObservationIgnored private var controlDataChannelOpen = false
    @ObservationIgnored private var inputDataChannelOpen = false
    @ObservationIgnored private var controlStarted = false
    @ObservationIgnored private var inputStarted = false
    @ObservationIgnored private var desiredControllerConnected = false
    @ObservationIgnored private var sentControllerConnected: Bool?
    @ObservationIgnored private var protocolStartupFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var allowProtocolStartupBeforeMessageHandshake = false

    init(request: StreamLaunchRequest) {
        self.request = request
        backgroundArtworkURL = request.backgroundArtworkURL
        webRTC.onConnectionStateChange = { [weak self] state in
            Task { @MainActor in
                self?.trace("peer.connection.state", ["state": state.rawValue])
                self?.handleConnectionState(state)
            }
        }
        webRTC.onDiagnosticEvent = { [weak self] event, fields in
            Task { @MainActor in
                self?.trace(event, fields)
            }
        }
        webRTC.onDataChannelOpen = { [weak self] channel in
            Task { @MainActor in
                self?.trace("datachannel.open", ["channel": channel.rawValue])
                await self?.handleDataChannelOpen(channel)
            }
        }
        webRTC.onDataChannelData = { [weak self] channel, data in
            Task { @MainActor in
                await self?.handleData(channel: channel, data: data)
            }
        }
        webRTC.onDataChannelText = { [weak self] channel, text in
            Task { @MainActor in
                await self?.handleText(channel: channel, text: text)
            }
        }
        webRTC.onVideoReady = { [weak self] in
            Task { @MainActor in
                self?.trace("video.firstFrame.ready")
                if self?.phase != .connected {
                    self?.phase = .connected
                }
            }
        }
    }

    func start() async {
        guard didStart == false else { return }
        didStart = true
        await diagnostics.reset()
        guard let titleID = request.cloudTitleID?.nonEmptyTrimmed else {
            trace("stream.start.missingTitleID", ["title": request.title])
            phase = .failed(StreamError.missingTitleID.localizedDescription)
            return
        }
        trace("stream.start", [
            "title": request.title,
            "titleID": titleID,
            "target": "\(profile.dimensions.width)x\(profile.dimensions.height)",
            "deviceInfoDisplay": "\(profile.deviceInfoDisplayDimensions.width)x\(profile.deviceInfoDisplayDimensions.height)",
            "fps": "\(profile.preferredFrameRate)",
            "clientOS": profile.clientOSName,
            "backgroundArtwork": backgroundArtworkURL == nil ? "missing" : "card"
        ])

        controllerBridge = ControllerInputBridge(
            queue: inputQueue,
            onExitRequested: { [weak self] in
                Task { @MainActor in
                    await self?.endStreamFromController()
                }
            },
            onControllerConnectionChanged: { [weak self] connected in
                Task { @MainActor in
                    await self?.setControllerConnected(connected)
                }
            }
        )
        controllerBridge?.start()
        trace("controller.bridge.started")

        do {
            phase = .signingIn
            trace("phase.signingIn")
            let credentials = try await auth.refreshXCloudCredentials()
            trace("auth.credentials.refreshed", [
                "host": credentials.host,
                "region": credentials.regionName ?? "unknown"
            ])
            await resolveBackgroundArtworkIfNeeded(credentials: credentials)
            let api = XCloudStreamAPI(credentials: credentials, profile: profile)
            self.api = api

            phase = .startingSession
            trace("phase.startingSession")
            let response = try await api.startCloudStream(titleID: titleID)
            let path = Self.normalizedSessionPath(response.sessionPath)
            sessionPath = path
            trace("session.started", [
                "state": response.state ?? "nil",
                "sessionIDPresent": response.sessionId == nil ? "false" : "true"
            ])

            let initialState = try await api.waitUntilReadyOrProvisioned(
                sessionPath: path,
                titleID: titleID,
                onState: { [weak self] state, waitStatus in
                    Task { @MainActor in
                        self?.updatePhase(forServerState: state, waitStatus: waitStatus)
                    }
                }
            )
            trace("session.initialState", ["state": initialState])

            if initialState == "ReadyToConnect" {
                phase = .provisioning
                trace("phase.provisioning")
                try await api.sendCloudConnectAuth(sessionPath: path)
                trace("session.connect.sent")
                try await api.waitUntilProvisioned(
                    sessionPath: path,
                    titleID: titleID,
                    onState: { [weak self] state, waitStatus in
                        Task { @MainActor in
                            self?.updatePhase(forServerState: state, waitStatus: waitStatus)
                        }
                    }
                )
                trace("session.provisioned")
            }

            let configurationStatus = await api.streamConfigurationStatus(sessionPath: path)
            var configurationFields = [
                "responseShape": configurationStatus.responseShape
            ]
            if let httpStatus = configurationStatus.httpStatus {
                configurationFields["httpStatus"] = "\(httpStatus)"
            }
            if let overrideShape = configurationStatus.overrideShape {
                configurationFields["overrideShape"] = overrideShape
            }
            if let error = configurationStatus.error {
                configurationFields["error"] = error
            }
            trace("session.configuration", configurationFields)

            phase = .connecting
            trace("phase.connecting")
            webRTC.prepareOffer(profile: profile)
            trace("webrtc.offer.prepare")
            let offer = try await webRTC.createOffer()
            trace("webrtc.offer.created", ["sdpLines": "\(Self.sdpLineCount(offer.sdp))"])
            let processedOfferSDP = sdpProcessor.processLocalSDP(offer.sdp, profile: profile)
            trace("webrtc.offer.processed", ["sdpLines": "\(Self.sdpLineCount(processedOfferSDP))"])
            try await webRTC.setLocalDescription(SessionDescription(type: .offer, sdp: processedOfferSDP))
            trace("webrtc.localDescription.set")

            let sdpAnswer = try await api.sendSDPOffer(sessionPath: path, sdp: processedOfferSDP)
            inputProtocolVersion = sdpAnswer.inputVersion ?? 1
            trace("signaling.sdp.answer", [
                "sdpLines": "\(Self.sdpLineCount(sdpAnswer.sdp))",
                "status": sdpAnswer.status ?? "nil",
                "sdpType": sdpAnswer.sdpType ?? "nil",
                "inputVersion": "\(inputProtocolVersion)",
                "controlVersion": sdpAnswer.controlVersion.map(String.init) ?? "nil",
                "messageVersion": sdpAnswer.messageVersion.map(String.init) ?? "nil",
                "reliableInputVersion": sdpAnswer.reliableInputVersion.map(String.init) ?? "nil",
                "unreliableInputVersion": sdpAnswer.unreliableInputVersion.map(String.init) ?? "nil",
                "responseShape": sdpAnswer.responseShape
            ])
            try await webRTC.setRemoteDescription(SessionDescription(type: .answer, sdp: sdpAnswer.sdp))
            trace("webrtc.remoteDescription.set")

            let localIceUsernameFragment = sdpProcessor.extractLocalIceUsernameFragment(from: processedOfferSDP)
            let localCandidates = await webRTC.stableLocalCandidates().map { candidate in
                IceCandidatePayload(
                    candidate: candidate.candidate,
                    sdpMLineIndex: candidate.sdpMLineIndex,
                    sdpMid: candidate.sdpMid,
                    usernameFragment: candidate.usernameFragment ?? localIceUsernameFragment
                )
            }
            trace("ice.local.stable", ["count": "\(localCandidates.count)"])
            let remoteCandidates = try await api.exchangeICE(sessionPath: path, localCandidates: localCandidates)
            trace("ice.remote.received", ["count": "\(remoteCandidates.count)"])
            let expandedCandidates = iceExpander.expand(remoteCandidates)
            trace("ice.remote.expanded", ["count": "\(expandedCandidates.count)"])
            var addedRemoteCandidateCount = 0
            var rejectedRemoteCandidateCount = 0
            for (index, candidate) in expandedCandidates.enumerated() {
                do {
                    try await webRTC.addRemoteIceCandidate(candidate)
                    addedRemoteCandidateCount += 1
                } catch {
                    rejectedRemoteCandidateCount += 1
                    trace("ice.remote.addFailed", [
                        "index": "\(index + 1)",
                        "count": "\(expandedCandidates.count)",
                        "error": error.localizedDescription
                    ])
                }
            }
            trace("ice.remote.added", [
                "added": "\(addedRemoteCandidateCount)",
                "rejected": "\(rejectedRemoteCandidateCount)"
            ])
            if remoteCandidates.isEmpty == false, expandedCandidates.isEmpty == false, addedRemoteCandidateCount == 0 {
                throw StreamError.webRTC("Xbox returned remote ICE candidates, but WebRTC rejected all of them.")
            }

            startKeepalive(api: api, sessionPath: path)
            trace("keepalive.started")
            try await waitForPeerConnectionConnected()
            trace("peer.connection.connected")
        } catch {
            if isStopping == false {
                trace("stream.failed", ["error": error.localizedDescription])
                phase = .failed(error.localizedDescription)
                await teardown(notifyServer: true)
            }
        }
    }

    func stop() async {
        await stop(requestDismiss: false)
    }

    func endStreamFromController() async {
        await stop(requestDismiss: true)
    }

    private func stopAfterServerInitiatedDisconnect() async {
        trace("stream.stop.serverInitiatedDisconnect")
        await stop(requestDismiss: true, notifyServer: false)
    }

    private func resolveBackgroundArtworkIfNeeded(credentials: XCloudCredentials) async {
        guard backgroundArtworkURL == nil else { return }
        guard let resolved = await catalog.backgroundArtworkURL(for: request.card, credentials: credentials) else {
            trace("loading.background.missingWideArtwork")
            return
        }
        backgroundArtworkURL = resolved
        trace("loading.background.resolved", [
            "host": resolved.host ?? "unknown",
            "path": resolved.lastPathComponent
        ])
    }

    private func stop(requestDismiss: Bool, notifyServer: Bool = true) async {
        guard isStopping == false else {
            if requestDismiss {
                shouldDismiss = true
            }
            return
        }
        isStopping = true
        phase = .stopping
        trace("phase.stopping")
        await teardown(notifyServer: notifyServer)
        if requestDismiss {
            shouldDismiss = true
        } else {
            phase = .idle
        }
    }

    private func teardown(notifyServer: Bool) async {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        controllerBridge?.stop()
        controllerBridge = nil
        await controlChannel?.destroy()
        inputChannel?.destroy()
        await messageChannel?.destroy()
        protocolStartupFallbackTask?.cancel()
        protocolStartupFallbackTask = nil
        controlChannel = nil
        inputChannel = nil
        messageChannel = nil
        webRTC.onFrameMetadata = nil
        await webRTC.close()
        if notifyServer, let api, let sessionPath {
            trace("session.stop.sending")
            try? await api.stopSession(sessionPath: sessionPath)
            trace("session.stop.sent")
        }
        api = nil
        sessionPath = nil
        messageHandshakeCompleted = false
        controlDataChannelOpen = false
        inputDataChannelOpen = false
        controlStarted = false
        inputStarted = false
        inputProtocolVersion = 1
        sentControllerConnected = nil
        allowProtocolStartupBeforeMessageHandshake = false
    }

    private func updatePhase(forServerState state: String, waitStatus: StreamWaitTimeStatus?) {
        var fields = ["state": state]
        if let waitStatus {
            if let httpStatus = waitStatus.httpStatus {
                fields["waitHTTPStatus"] = "\(httpStatus)"
            }
            if let estimatedSeconds = waitStatus.estimatedSeconds {
                fields["waitSeconds"] = "\(estimatedSeconds)"
            }
            if let responseShape = waitStatus.responseShape {
                fields["waitResponseShape"] = responseShape
            }
            if let error = waitStatus.error {
                fields["waitError"] = error
            }
        }
        trace("session.state", fields)
        switch state {
        case "WaitingForResources":
            phase = .waitingForResources(estimatedSeconds: waitStatus?.estimatedSeconds)
        case "Provisioning":
            phase = .provisioning
        case "ReadyToConnect", "Provisioned":
            break
        default:
            phase = .provisioning
        }
    }

    private func handleConnectionState(_ state: PeerConnectionState) {
        switch state {
        case .connected:
            if phase != .connected {
                phase = .connecting
            }
        case .failed, .disconnected:
            guard isStopping == false else { return }
            phase = .failed("The WebRTC connection was lost.")
        case .closed:
            break
        case .new, .connecting:
            if phase != .connected {
                phase = .connecting
            }
        }
    }

    private func handleDataChannelOpen(_ channel: DataChannelKind) async {
        switch channel {
        case .message:
            let messageChannel = MessageChannel(
                client: webRTC,
                dimensions: profile.dimensions,
                onHandshakeCompleted: { [weak self] in
                    Task { @MainActor in
                        await self?.handleMessageHandshakeCompleted()
                    }
                },
                onServerDisconnect: { [weak self] in
                    Task { @MainActor in
                        await self?.stopAfterServerInitiatedDisconnect()
                    }
                },
                onDiagnosticEvent: { [weak self] event, fields in
                    Task { @MainActor in
                        self?.trace(event, fields)
                    }
                }
            )
            self.messageChannel = messageChannel
            await messageChannel.onOpen()
        case .control:
            controlDataChannelOpen = true
            scheduleProtocolStartupFallbackIfNeeded()
            await startDeferredChannelsIfReady()
        case .input:
            inputDataChannelOpen = true
            scheduleProtocolStartupFallbackIfNeeded()
            await startDeferredChannelsIfReady()
        case .chat:
            break
        }
    }

    private func handleData(channel: DataChannelKind, data: Data) async {
        if channel == .input {
            inputChannel?.onMessage(data: data)
        }
    }

    private func handleText(channel: DataChannelKind, text: String) async {
        if channel == .message {
            await messageChannel?.onTextMessage(text)
        }
    }

    private func handleMessageHandshakeCompleted() async {
        guard messageHandshakeCompleted == false else { return }
        messageHandshakeCompleted = true
        protocolStartupFallbackTask?.cancel()
        protocolStartupFallbackTask = nil
        await startDeferredChannelsIfReady()
    }

    private func startDeferredChannelsIfReady() async {
        guard messageHandshakeCompleted || allowProtocolStartupBeforeMessageHandshake else { return }
        if controlDataChannelOpen, controlStarted == false {
            let channel = controlChannel ?? ControlChannel(
                client: webRTC,
                profile: profile,
                onDiagnosticEvent: { [weak self] event, fields in
                    Task { @MainActor in
                        self?.trace(event, fields)
                    }
                }
            )
            controlChannel = channel
            controlStarted = true
            await channel.onOpen()
            await flushControllerConnectionState()
        }

        if inputDataChannelOpen, inputStarted == false {
            let channel = inputChannel ?? InputChannel(
                client: webRTC,
                queue: inputQueue,
                protocolVersion: inputProtocolVersion,
                onVibration: { [weak self] report in
                    Task { @MainActor in
                        self?.controllerBridge?.playVibration(report)
                    }
                },
                onDiagnosticEvent: { [weak self] event, fields in
                    Task { @MainActor in
                        self?.trace(event, fields)
                    }
                }
            )
            inputChannel = channel
            webRTC.onFrameMetadata = { [weak channel] metadata in
                channel?.enqueueFrameMetadata(metadata)
            }
            inputStarted = true
            await channel.onOpen()
        }
    }

    private func scheduleProtocolStartupFallbackIfNeeded() {
        guard messageHandshakeCompleted == false,
              allowProtocolStartupBeforeMessageHandshake == false,
              protocolStartupFallbackTask == nil else {
            return
        }
        protocolStartupFallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            await MainActor.run {
                guard let self,
                      self.messageHandshakeCompleted == false,
                      self.allowProtocolStartupBeforeMessageHandshake == false else {
                    return
                }
                self.allowProtocolStartupBeforeMessageHandshake = true
                self.trace("message.handshake.timeout.fallbackProtocolStart")
                Task { @MainActor in
                    await self.startDeferredChannelsIfReady()
                }
            }
        }
    }

    private func setControllerConnected(_ connected: Bool) async {
        desiredControllerConnected = connected
        await flushControllerConnectionState()
    }

    private func flushControllerConnectionState() async {
        guard controlStarted, sentControllerConnected != desiredControllerConnected else { return }
        await controlChannel?.sendGamepadChanged(index: 0, wasAdded: desiredControllerConnected)
        sentControllerConnected = desiredControllerConnected
    }

    private func startKeepalive(api: XCloudStreamAPI, sessionPath: String) {
        keepaliveTask?.cancel()
        keepaliveTask = Task {
            while Task.isCancelled == false {
                try? await Task.sleep(for: .seconds(30))
                guard Task.isCancelled == false else { break }
                try? await api.sendKeepalive(sessionPath: sessionPath)
            }
        }
    }

    private func waitForPeerConnectionConnected(timeoutSeconds: TimeInterval = 30) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var lastLoggedState: PeerConnectionState?
        var lastLogDate = Date.distantPast
        while Date() < deadline {
            let state = webRTC.currentConnectionState()
            if state == .connected { return }
            if state == .failed || state == .closed || state == .disconnected {
                throw StreamError.webRTC("Peer connection ended before video connected.")
            }
            if lastLoggedState != state || Date().timeIntervalSince(lastLogDate) >= 2 {
                trace("peer.connection.waiting", ["state": state.rawValue])
                lastLoggedState = state
                lastLogDate = Date()
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw StreamError.timedOut("Timed out waiting for the WebRTC connection.")
    }

    private static func normalizedSessionPath(_ value: String) -> String {
        value.hasPrefix("/") ? value : "/\(value)"
    }

    private func trace(_ event: String, _ fields: [String: String] = [:]) {
        let line = fields.isEmpty
            ? "[XboxTV][Stream] \(event)"
            : "[XboxTV][Stream] \(event) \(fields)"
        print(line)
        Task {
            await diagnostics.record(event, fields: fields)
        }
    }

    private static func sdpLineCount(_ sdp: String) -> Int {
        sdp.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .count
    }
}

actor StreamDiagnostics {
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let timestampFormatter = ISO8601DateFormatter()

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        fileURL = caches.appendingPathComponent("stream-diagnostics.jsonl")
    }

    func reset() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    func record(_ event: String, fields: [String: String]) {
        let entry = StreamDiagnosticEntry(
            timestamp: timestampFormatter.string(from: Date()),
            event: event,
            fields: fields
        )
        guard let data = try? encoder.encode(entry) else { return }
        var line = data
        line.append(0x0A)

        if FileManager.default.fileExists(atPath: fileURL.path) == false {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}

private struct StreamDiagnosticEntry: Encodable {
    let timestamp: String
    let event: String
    let fields: [String: String]
}

private extension StreamStartupPhase {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
