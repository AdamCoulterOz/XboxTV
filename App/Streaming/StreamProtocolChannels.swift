import Foundation

struct StreamingSDPProcessor: Sendable {
    func preferredVideoCodecCapabilities(_ capabilities: [VideoCodecCapability]) -> [VideoCodecCapability] {
        capabilities.enumerated()
            .sorted { lhs, rhs in
                let left = videoCodecRank(lhs.element)
                let right = videoCodecRank(rhs.element)
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    func h264ProfileLabel(fmtp: String?) -> String {
        guard let fmtp = fmtp?.lowercased() else { return "unknown" }
        if fmtp.contains("profile-level-id=64") { return "High" }
        if fmtp.contains("profile-level-id=4d") { return "Main" }
        if fmtp.contains("profile-level-id=42e") { return "Constrained Baseline" }
        if fmtp.contains("profile-level-id=420") { return "Baseline" }
        return "unknown"
    }

    func processLocalSDP(_ sdp: String, profile: AppleTVStreamProfile) -> String {
        var result = sdp
        if let videoBitrate = profile.maxVideoBitrateKbps {
            result = setBitrate(sdp: result, mediaType: "video", bitrateKbps: videoBitrate)
        }
        if let audioBitrate = profile.maxAudioBitrateKbps {
            result = setBitrate(sdp: result, mediaType: "audio", bitrateKbps: audioBitrate)
        }
        result = setVideoMaxFrameRate(sdp: result, maxFrameRate: profile.preferredFrameRate)
        if profile.stereoAudioEnabled {
            result = enableOpusStereo(sdp: result)
        }
        return result
    }

    func extractLocalIceUsernameFragment(from sdp: String) -> String? {
        for rawLine in sdp.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("a=ice-ufrag:") else { continue }
            let value = line.dropFirst("a=ice-ufrag:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : String(value)
        }
        return nil
    }

    private func videoCodecRank(_ capability: VideoCodecCapability) -> Int {
        let mimeType = capability.mimeType.lowercased()
        if mimeType == "video/h264" {
            return h264ProfilePriority(fmtp: capability.fmtp)
        }
        if mimeType == "video/vp9" { return 20 }
        if mimeType == "video/vp8" { return 21 }
        if mimeType == "video/av1" { return 22 }
        if mimeType == "video/rtx" { return 80 }
        if mimeType == "video/red" { return 81 }
        if mimeType == "video/ulpfec" { return 82 }
        if mimeType == "video/flexfec-03" { return 83 }
        return 90
    }

    private func h264ProfilePriority(fmtp: String?) -> Int {
        guard let fmtp = fmtp?.lowercased() else { return 99 }
        if fmtp.contains("profile-level-id=64") { return 0 }
        if fmtp.contains("profile-level-id=4d") { return 1 }
        if fmtp.contains("profile-level-id=42e") { return 2 }
        if fmtp.contains("profile-level-id=420") { return 3 }
        return 4
    }

    private func setBitrate(sdp: String, mediaType: String, bitrateKbps: Int) -> String {
        var lines = normalizedLines(sdp)
        guard let mediaIndex = lines.firstIndex(where: { $0.hasPrefix("m=\(mediaType) ") }) else {
            return sdp
        }

        let insertIndex = mediaIndex + 1
        let bitrateLine = "b=AS:\(bitrateKbps)"
        if insertIndex < lines.count, lines[insertIndex].hasPrefix("b=AS:") {
            lines[insertIndex] = bitrateLine
        } else {
            lines.insert(bitrateLine, at: insertIndex)
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private func setVideoMaxFrameRate(sdp: String, maxFrameRate: Int) -> String {
        var lines = normalizedLines(sdp)
        guard let videoIndex = lines.firstIndex(where: { $0.hasPrefix("m=video ") }) else {
            return sdp
        }

        var endIndex = lines.count
        if videoIndex + 1 < lines.count {
            for index in (videoIndex + 1)..<lines.count where lines[index].hasPrefix("m=") {
                endIndex = index
                break
            }
        }

        var replaced = false
        for index in videoIndex..<endIndex where lines[index].hasPrefix("a=max-fr:") {
            lines[index] = "a=max-fr:\(maxFrameRate)"
            replaced = true
        }
        if replaced == false {
            lines.insert("a=max-fr:\(maxFrameRate)", at: videoIndex + 1)
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private func enableOpusStereo(sdp: String) -> String {
        var lines = normalizedLines(sdp)
        var opusPayloads = Set<String>()
        for line in lines where line.hasPrefix("a=rtpmap:") && line.localizedCaseInsensitiveContains("opus/") {
            let payload = line
                .dropFirst("a=rtpmap:".count)
                .split(separator: " ", maxSplits: 1)
                .first
                .map(String.init)
            if let payload { opusPayloads.insert(payload) }
        }

        guard opusPayloads.isEmpty == false else {
            return sdp
        }

        for index in lines.indices {
            guard lines[index].hasPrefix("a=fmtp:") else { continue }
            let payload = lines[index]
                .dropFirst("a=fmtp:".count)
                .split(separator: " ", maxSplits: 1)
                .first
                .map(String.init)
            guard let payload, opusPayloads.contains(payload) else { continue }
            if lines[index].contains("stereo=") == false {
                lines[index] += ";stereo=1;sprop-stereo=1"
            }
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private func normalizedLines(_ sdp: String) -> [String] {
        sdp.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { $0.isEmpty == false }
    }
}

struct VideoCodecCapability: Sendable, Equatable {
    let mimeType: String
    let fmtp: String?
}

struct ICECandidateExpander: Sendable {
    func expand(_ candidates: [IceCandidatePayload]) -> [IceCandidatePayload] {
        candidates.flatMap { candidate -> [IceCandidatePayload] in
            let normalized = candidate.candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized != "a=end-of-candidates", normalized != "end-of-candidates" else {
                return []
            }

            let parts = normalized.components(separatedBy: " ")
            guard parts.count > 4 else { return [candidate] }
            let address = parts[4]
            guard address.hasPrefix("2001:"),
                  let (ipv4, port) = teredoEndpoint(from: address) else {
                return [candidate]
            }
            return [
                IceCandidatePayload(candidate: "a=candidate:10 1 UDP 1 \(ipv4) 9002 typ host", sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid),
                IceCandidatePayload(candidate: "a=candidate:11 1 UDP 1 \(ipv4) \(port) typ host", sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid),
                candidate
            ]
        }
    }

    private func teredoEndpoint(from ipv6: String) -> (ipv4: String, port: Int)? {
        var address = in6_addr()
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: in6_addr.self, capacity: 1) { pointer in
                inet_pton(AF_INET6, ipv6, pointer)
            }
        }
        guard result == 1 else { return nil }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        guard bytes.count == 16 else { return nil }
        let port = Int(((UInt16(bytes[10]) << 8) | UInt16(bytes[11])) ^ 0xFFFF)
        let ipv4 = "\(bytes[12] ^ 0xFF).\(bytes[13] ^ 0xFF).\(bytes[14] ^ 0xFF).\(bytes[15] ^ 0xFF)"
        return (ipv4, port)
    }
}

actor ControlChannel {
    private static let accessKey = "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E"

    private weak var client: WebRTCStreamClient?
    private let profile: AppleTVStreamProfile
    private let onDiagnosticEvent: @Sendable (String, [String: String]) -> Void
    private var keyframeTask: Task<Void, Never>?
    private var didOpen = false

    init(
        client: WebRTCStreamClient,
        profile: AppleTVStreamProfile,
        onDiagnosticEvent: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in }
    ) {
        self.client = client
        self.profile = profile
        self.onDiagnosticEvent = onDiagnosticEvent
    }

    func onOpen() async {
        guard didOpen == false else { return }
        didOpen = true
        onDiagnosticEvent("control.startup.begin", [:])
        await sendJSON(["message": "authorizationRequest", "accessKey": Self.accessKey])
        await sendGamepadChanged(index: 0, wasAdded: true)
        await sendGamepadChanged(index: 0, wasAdded: false)
        await sendVideoPreference()
        await sendUserRequestedResolutionUpdate()
        onDiagnosticEvent("control.startup.sent", [
            "width": "\(profile.dimensions.width)",
            "height": "\(profile.dimensions.height)",
            "fps": "\(profile.preferredFrameRate)",
            "resolutionAlias": profile.userRequestedResolutionAlias
        ])
        startKeyframeTimer()
    }

    func sendGamepadChanged(index: Int, wasAdded: Bool) async {
        await sendJSON([
            "message": "gamepadChanged",
            "gamepadIndex": index,
            "wasAdded": wasAdded
        ])
    }

    func destroy() {
        keyframeTask?.cancel()
        keyframeTask = nil
        didOpen = false
    }

    private func sendVideoPreference() async {
        onDiagnosticEvent("control.videoPreference.sent", [
            "width": "\(profile.dimensions.width)",
            "height": "\(profile.dimensions.height)",
            "fps": "\(profile.preferredFrameRate)"
        ])
        await sendJSON([
            "message": "VideoPreference",
            "type": "VideoPreference",
            "resolution": ["width": profile.dimensions.width, "height": profile.dimensions.height],
            "dimensions": ["width": profile.dimensions.width, "height": profile.dimensions.height],
            "maxFPS": profile.preferredFrameRate
        ])
    }

    private func sendUserRequestedResolutionUpdate() async {
        onDiagnosticEvent("control.resolutionAlias.sent", [
            "alias": profile.userRequestedResolutionAlias
        ])
        await sendJSON([
            "message": "userRequestedResolutionUpdate",
            "resolutionAlias": profile.userRequestedResolutionAlias
        ])
    }

    private func startKeyframeTimer() {
        keyframeTask?.cancel()
        let interval = profile.keyframeIntervalSeconds
        keyframeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await self?.sendJSON(["message": "videoKeyframeRequested", "ifrRequested": true])
            }
        }
    }

    private func sendJSON(_ object: [String: Any]) async {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            onDiagnosticEvent("control.send.invalidJSON", [:])
            return
        }
        do {
            try await client?.sendString(channel: .control, text: text)
        } catch {
            onDiagnosticEvent("control.send.failed", ["error": error.localizedDescription])
        }
    }
}

actor MessageChannel {
    private static let handshakeID = "be0bfc6d-1e83-4c8a-90ed-fa8601c5a179"
    private static let clientAppInstallID = "c97d7ee0-73b2-4239-bf1d-9d805a338429"

    private weak var client: WebRTCStreamClient?
    private var dimensions: StreamDimensions
    private var handshakeStarted = false
    private var handshakeCompleted = false
    private var lastSentDimensions: StreamDimensions?
    private let onHandshakeCompleted: @Sendable () -> Void
    private let onServerDisconnect: @Sendable () -> Void
    private let onDiagnosticEvent: @Sendable (String, [String: String]) -> Void

    init(
        client: WebRTCStreamClient,
        dimensions: StreamDimensions,
        onHandshakeCompleted: @escaping @Sendable () -> Void,
        onServerDisconnect: @escaping @Sendable () -> Void,
        onDiagnosticEvent: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in }
    ) {
        self.client = client
        self.dimensions = dimensions
        self.onHandshakeCompleted = onHandshakeCompleted
        self.onServerDisconnect = onServerDisconnect
        self.onDiagnosticEvent = onDiagnosticEvent
    }

    func onOpen() async {
        guard handshakeStarted == false else { return }
        handshakeStarted = true
        onDiagnosticEvent("message.handshake.sent", [:])
        await sendJSON([
            "type": "Handshake",
            "version": "messageV1",
            "id": Self.handshakeID,
            "cv": "0"
        ])
    }

    func onTextMessage(_ text: String) async {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else {
            onDiagnosticEvent("message.inbound.unparsed", [
                "bytes": "\(text.utf8.count)"
            ])
            return
        }
        onDiagnosticEvent("message.inbound.type", [
            "type": type,
            "target": object["target"] as? String ?? ""
        ])

        switch type {
        case "HandshakeAck":
            guard handshakeCompleted == false else { return }
            handshakeCompleted = true
            onDiagnosticEvent("message.handshake.completed", [:])
            await sendInitialClientConfig()
            onHandshakeCompleted()
        case "TransactionStart", "Message":
            guard let target = object["target"] as? String,
                  let id = object["id"] as? String else {
                return
            }
            await handleTransaction(id: id, target: target)
        default:
            break
        }
    }

    func sendDimensionsChanged(_ newDimensions: StreamDimensions) async {
        dimensions = newDimensions
        guard handshakeCompleted, lastSentDimensions != newDimensions else { return }
        let physicalSize = Self.approximatePhysicalMillimeters(for: newDimensions)
        await sendGeneratedMessage(
            target: "/streaming/characteristics/dimensionschanged",
            content: [
                "horizontal": physicalSize.horizontal,
                "vertical": physicalSize.vertical,
                "preferredWidth": newDimensions.width,
                "preferredHeight": newDimensions.height,
                "safeAreaLeft": 0,
                "safeAreaTop": 0,
                "safeAreaRight": 0,
                "safeAreaBottom": 0,
                "supportsCustomResolution": true
            ]
        )
        onDiagnosticEvent("message.dimensions.sent", [
            "preferredWidth": "\(newDimensions.width)",
            "preferredHeight": "\(newDimensions.height)",
            "horizontal": "\(physicalSize.horizontal)",
            "vertical": "\(physicalSize.vertical)"
        ])
        lastSentDimensions = newDimensions
    }

    func destroy() {
        handshakeStarted = false
        handshakeCompleted = false
        lastSentDimensions = nil
    }

    private func sendInitialClientConfig() async {
        await sendGeneratedMessage(
            target: "/streaming/systemUi/configuration",
            content: ["version": [0, 2, 0], "systemUis": []]
        )
        await sendGeneratedMessage(
            target: "/streaming/properties/clientappinstallidchanged",
            content: ["clientAppInstallId": Self.clientAppInstallID]
        )
        await sendGeneratedMessage(
            target: "/streaming/characteristics/orientationchanged",
            content: ["orientation": 0]
        )
        await sendGeneratedMessage(
            target: "/streaming/characteristics/touchinputenabledchanged",
            content: ["touchInputEnabled": false]
        )
        await sendGeneratedMessage(
            target: "/streaming/characteristics/clientdevicecapabilities",
            content: [:]
        )
        await sendDimensionsChanged(dimensions)
    }

    private func handleTransaction(id: String, target: String) async {
        switch target {
        case "/streaming/sessionLifetimeManagement/serverInitiatedDisconnect":
            await sendTransactionComplete(id: id, content: "")
            onServerDisconnect()
        case "/streaming/systemUi/messages/ShowMessageDialog":
            await sendTransactionComplete(id: id, content: ["Result": 0])
        default:
            break
        }
    }

    private func sendGeneratedMessage(target: String, content: [String: Any]) async {
        guard JSONSerialization.isValidJSONObject(content),
              let contentData = try? JSONSerialization.data(withJSONObject: content),
              let contentText = String(data: contentData, encoding: .utf8) else {
            return
        }
        await sendJSON([
            "type": "Message",
            "content": contentText,
            "id": UUID().uuidString.lowercased(),
            "target": target,
            "cv": ""
        ])
    }

    private func sendTransactionComplete(id: String, content: Any) async {
        let contentText: String
        if let contentString = content as? String {
            contentText = contentString
        } else if JSONSerialization.isValidJSONObject(content),
                  let data = try? JSONSerialization.data(withJSONObject: content),
                  let text = String(data: data, encoding: .utf8) {
            contentText = text
        } else {
            contentText = ""
        }
        await sendJSON(["type": "TransactionComplete", "content": contentText, "id": id, "cv": ""])
    }

    private func sendJSON(_ object: [String: Any]) async {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            onDiagnosticEvent("message.send.invalidJSON", [:])
            return
        }
        do {
            try await client?.sendString(channel: .message, text: text)
        } catch {
            onDiagnosticEvent("message.send.failed", ["error": error.localizedDescription])
        }
    }

    private static func approximatePhysicalMillimeters(for dimensions: StreamDimensions) -> (horizontal: Int, vertical: Int) {
        let cssPixelsPerCentimeter = 37.7952755906
        return (
            horizontal: Int((Double(dimensions.width) / cssPixelsPerCentimeter * 10.0).rounded(.down)),
            vertical: Int((Double(dimensions.height) / cssPixelsPerCentimeter * 10.0).rounded(.down))
        )
    }
}

struct GamepadButtons: OptionSet, Sendable, Equatable {
    let rawValue: UInt16

    init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    static let nexus = GamepadButtons(rawValue: 1 << 1)
    static let menu = GamepadButtons(rawValue: 1 << 2)
    static let view = GamepadButtons(rawValue: 1 << 3)
    static let a = GamepadButtons(rawValue: 1 << 4)
    static let b = GamepadButtons(rawValue: 1 << 5)
    static let x = GamepadButtons(rawValue: 1 << 6)
    static let y = GamepadButtons(rawValue: 1 << 7)
    static let dpadUp = GamepadButtons(rawValue: 1 << 8)
    static let dpadDown = GamepadButtons(rawValue: 1 << 9)
    static let dpadLeft = GamepadButtons(rawValue: 1 << 10)
    static let dpadRight = GamepadButtons(rawValue: 1 << 11)
    static let leftShoulder = GamepadButtons(rawValue: 1 << 12)
    static let rightShoulder = GamepadButtons(rawValue: 1 << 13)
    static let leftThumb = GamepadButtons(rawValue: 1 << 14)
    static let rightThumb = GamepadButtons(rawValue: 1 << 15)
}

struct GamepadInputFrame: Sendable, Equatable {
    let gamepadIndex: UInt8
    let buttons: GamepadButtons
    let leftThumb: SIMD2<Float>
    let rightThumb: SIMD2<Float>
    let triggers: SIMD2<Float>
}

struct VibrationReport: Sendable, Equatable {
    let gamepadIndex: UInt8
    let leftMotorPercent: Float
    let rightMotorPercent: Float
    let leftTriggerMotorPercent: Float
    let rightTriggerMotorPercent: Float
    let durationMs: UInt16
}

final class InputQueue: @unchecked Sendable {
    private struct State {
        var sequence: UInt32 = 0
        var pendingFrameMetadata: [VideoFrameMetadata] = []
        var pendingInjectedGamepadFrames: [GamepadInputFrame] = []
        var latestGamepadFrames: [GamepadInputFrame] = []
    }

    private let lock = NSLock()
    private var state = State()

    func enqueueGamepadFrame(_ frame: GamepadInputFrame) {
        lock.withLock {
            if let index = state.latestGamepadFrames.lastIndex(where: { $0.gamepadIndex == frame.gamepadIndex }) {
                state.latestGamepadFrames[index] = frame
            } else {
                state.latestGamepadFrames.append(frame)
            }
        }
    }

    func enqueueInjectedGamepadFrame(_ frame: GamepadInputFrame) {
        lock.withLock {
            state.pendingInjectedGamepadFrames.append(frame)
        }
    }

    func enqueueFrameMetadata(_ metadata: VideoFrameMetadata) {
        lock.withLock {
            state.pendingFrameMetadata.append(metadata)
            if state.pendingFrameMetadata.count > 180 {
                state.pendingFrameMetadata.removeFirst(state.pendingFrameMetadata.count - 180)
            }
        }
    }

    func makeInitialMetadata(protocolVersion: Int) -> Data? {
        guard protocolVersion >= 3 else { return nil }
        return lock.withLock {
            let sequence = nextSequenceLocked()
            return InputPacket.clientMetadata(protocolVersion: protocolVersion, sequence: sequence)
        }
    }

    func flushPackets(protocolVersion: Int) -> [Data] {
        let snapshot = lock.withLock {
            let metadata = drainRenderableFrameMetadataLocked(nowMs: Self.monotonicMilliseconds())
            let metadataSequence = metadata.isEmpty ? nil : nextSequenceLocked()

            let gamepadFrames = state.pendingInjectedGamepadFrames + state.latestGamepadFrames
            let gamepadSequence = gamepadFrames.isEmpty ? nil : nextSequenceLocked()
            state.pendingInjectedGamepadFrames.removeAll(keepingCapacity: true)

            let snapshot = (
                metadataSequence: metadataSequence,
                metadata: metadata,
                gamepadSequence: gamepadSequence,
                gamepadFrames: gamepadFrames
            )
            return snapshot
        }

        var packets: [Data] = []
        packets.reserveCapacity(2)
        if let sequence = snapshot.metadataSequence, snapshot.metadata.isEmpty == false {
            packets.append(InputPacket.frameMetadataPacket(protocolVersion: protocolVersion, sequence: sequence, frames: snapshot.metadata))
        }
        if let sequence = snapshot.gamepadSequence, snapshot.gamepadFrames.isEmpty == false {
            packets.append(InputPacket.gamepadPacket(protocolVersion: protocolVersion, sequence: sequence, frames: snapshot.gamepadFrames))
        }
        return packets
    }

    private func drainRenderableFrameMetadataLocked(nowMs: Double) -> [VideoFrameMetadata] {
        guard state.pendingFrameMetadata.isEmpty == false else { return [] }
        let endIndex = state.pendingFrameMetadata.firstIndex { metadata in
            nowMs <= metadata.frameRenderedTimeMs
        } ?? state.pendingFrameMetadata.endIndex
        guard endIndex > state.pendingFrameMetadata.startIndex else { return [] }

        let drained = Array(state.pendingFrameMetadata[state.pendingFrameMetadata.startIndex..<endIndex].suffix(30))
        state.pendingFrameMetadata.removeSubrange(state.pendingFrameMetadata.startIndex..<endIndex)
        return drained
    }

    private static func monotonicMilliseconds() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    private func nextSequenceLocked() -> UInt32 {
        let sequence = state.sequence
        state.sequence &+= 1
        return sequence
    }
}

final class InputChannel: @unchecked Sendable {
    private let queue: InputQueue
    private weak var client: WebRTCStreamClient?
    private let protocolVersion: Int
    private var flushTask: Task<Void, Never>?
    private let onVibration: @Sendable (VibrationReport) -> Void
    private let onDiagnosticEvent: @Sendable (String, [String: String]) -> Void
    private let diagnosticsLock = NSLock()
    private var metadataFramesSent = 0
    private var lastServerMetadata: StreamDimensions?

    init(
        client: WebRTCStreamClient,
        queue: InputQueue,
        protocolVersion: Int,
        onVibration: @escaping @Sendable (VibrationReport) -> Void,
        onDiagnosticEvent: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in }
    ) {
        self.client = client
        self.queue = queue
        self.protocolVersion = protocolVersion
        self.onVibration = onVibration
        self.onDiagnosticEvent = onDiagnosticEvent
    }

    func onOpen() async {
        onDiagnosticEvent("input.startup.begin", ["protocolVersion": "\(protocolVersion)"])
        if let metadata = queue.makeInitialMetadata(protocolVersion: protocolVersion) {
            try? await client?.send(channel: .input, data: metadata)
            onDiagnosticEvent("input.clientMetadata.sent", ["protocolVersion": "\(protocolVersion)"])
        } else {
            onDiagnosticEvent("input.clientMetadata.skipped", ["protocolVersion": "\(protocolVersion)"])
        }
        startFlushLoop()
    }

    func onMessage(data: Data) {
        guard data.isEmpty == false else { return }
        if let metadata = InputPacket.parseServerMetadata(from: data, protocolVersion: protocolVersion) {
            reportServerMetadataIfNeeded(metadata)
        }
        if let report = InputPacket.parseVibration(from: data, protocolVersion: protocolVersion) {
            onVibration(report)
        }
    }

    func enqueueFrameMetadata(_ metadata: VideoFrameMetadata) {
        queue.enqueueFrameMetadata(metadata)
    }

    func destroy() {
        flushTask?.cancel()
        flushTask = nil
    }

    private func startFlushLoop() {
        flushTask?.cancel()
        flushTask = Task.detached(priority: .userInitiated) { [weak self] in
            while Task.isCancelled == false {
                try? await Task.sleep(for: .milliseconds(8))
                guard let self, Task.isCancelled == false else { break }
                let packets = self.queue.flushPackets(protocolVersion: self.protocolVersion)
                guard packets.isEmpty == false else { continue }
                for packet in packets {
                    try? await self.client?.send(channel: .input, data: packet)
                    self.reportMetadataPacketIfNeeded(packet)
                }
            }
        }
    }

    private func reportMetadataPacketIfNeeded(_ packet: Data) {
        guard InputPacket.isFrameMetadataPacket(packet, protocolVersion: protocolVersion) else { return }
        let frameCount = InputPacket.frameMetadataCount(in: packet, protocolVersion: protocolVersion)
        guard frameCount > 0 else { return }
        let total = diagnosticsLock.withLock {
            metadataFramesSent += frameCount
            return metadataFramesSent
        }
        guard total == frameCount || total == 60 || total % 300 == 0 else { return }
        onDiagnosticEvent("input.frameMetadata.sent", [
            "frames": "\(total)",
            "packetFrameCount": "\(frameCount)"
        ])
    }

    private func reportServerMetadataIfNeeded(_ dimensions: StreamDimensions) {
        let shouldReport = diagnosticsLock.withLock {
            guard lastServerMetadata != dimensions else { return false }
            lastServerMetadata = dimensions
            return true
        }
        guard shouldReport else { return }
        onDiagnosticEvent("input.serverMetadata", [
            "width": "\(dimensions.width)",
            "height": "\(dimensions.height)",
            "protocolVersion": "\(protocolVersion)"
        ])
    }
}

enum InputPacket {
    private static let metadataReportType: UInt16 = 1
    private static let gamepadReportType: UInt16 = 1 << 1
    private static let clientMetadataReportType: UInt16 = 1 << 3
    private static let serverMetadataReportType: UInt16 = 1 << 6
    private static let vibrationReportType: UInt16 = 1 << 7
    private static let fourMotorRumbleType: UInt8 = 0

    static func clientMetadata(protocolVersion: Int, sequence: UInt32, maxTouchPoints: UInt8 = 1) -> Data {
        let headerSize = headerSize(for: protocolVersion)
        var buffer = makeHeaderBuffer(reportType: clientMetadataReportType, sequence: sequence, payloadSize: 1, protocolVersion: protocolVersion)
        buffer[headerSize] = maxTouchPoints
        return buffer
    }

    static func frameMetadataPacket(protocolVersion: Int, sequence: UInt32, frames: [VideoFrameMetadata]) -> Data {
        let frames = Array(frames.prefix(30))
        let sendTimeMs = monotonicMilliseconds()
        let headerSize = headerSize(for: protocolVersion)
        var metadataBytes = Data(count: 1 + frames.count * 28)
        metadataBytes[0] = UInt8(frames.count)

        var offset = 1
        for frame in frames {
            metadataBytes.writeLE(frame.serverDataKey, at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(frame.firstFramePacketArrivalTimeMs), at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(frame.frameSubmittedTimeMs), at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(frame.frameDecodedTimeMs), at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(frame.frameRenderedTimeMs), at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(sendTimeMs), at: offset)
            offset += 4
            metadataBytes.writeLE(scaledMilliseconds(sendTimeMs), at: offset)
            offset += 4
        }

        var buffer = makeHeaderBuffer(reportType: metadataReportType, sequence: sequence, payloadSize: metadataBytes.count, protocolVersion: protocolVersion)
        buffer.replaceSubrange(headerSize..<buffer.count, with: metadataBytes)
        return buffer
    }

    static func gamepadPacket(protocolVersion: Int, sequence: UInt32, frames: [GamepadInputFrame]) -> Data {
        let headerSize = headerSize(for: protocolVersion)
        let bytesPerFrame = protocolVersion >= 2 ? 23 : 15
        var gamepadBytes = Data(count: 1 + frames.count * bytesPerFrame)
        gamepadBytes[0] = UInt8(min(frames.count, 255))

        var offset = 1
        for frame in frames {
            gamepadBytes[offset] = frame.gamepadIndex
            offset += 1
            gamepadBytes.writeLE(frame.buttons.rawValue, at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeAxis(frame.leftThumb.x), at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeAxis(-frame.leftThumb.y), at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeAxis(frame.rightThumb.x), at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeAxis(-frame.rightThumb.y), at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeTrigger(frame.triggers.x), at: offset)
            offset += 2
            gamepadBytes.writeLE(normalizeTrigger(frame.triggers.y), at: offset)
            offset += 2
            if protocolVersion >= 2 {
                gamepadBytes.writeLE(UInt32(1), at: offset)
                offset += 4
                gamepadBytes.writeBE(UInt32(1), at: offset)
                offset += 4
            }
        }

        var buffer = makeHeaderBuffer(reportType: gamepadReportType, sequence: sequence, payloadSize: gamepadBytes.count, protocolVersion: protocolVersion)
        buffer.replaceSubrange(headerSize..<buffer.count, with: gamepadBytes)
        return buffer
    }

    static func isFrameMetadataPacket(_ data: Data, protocolVersion: Int) -> Bool {
        let headerSize = headerSize(for: protocolVersion)
        guard data.count > headerSize else { return false }
        let reportType = outboundReportType(in: data, protocolVersion: protocolVersion)
        return reportType == metadataReportType
    }

    static func frameMetadataCount(in data: Data, protocolVersion: Int) -> Int {
        let headerSize = headerSize(for: protocolVersion)
        guard isFrameMetadataPacket(data, protocolVersion: protocolVersion), data.count > headerSize else { return 0 }
        return Int(data[headerSize])
    }

    static func parseServerMetadata(from data: Data, protocolVersion: Int) -> StreamDimensions? {
        let headerSize = inboundHeaderSize(for: protocolVersion)
        guard data.count >= headerSize + 8 else { return nil }
        let reportType = inboundReportType(in: data, protocolVersion: protocolVersion)
        guard reportType & serverMetadataReportType != 0 else { return nil }
        let height: UInt32 = data.readLE(at: headerSize)
        let width: UInt32 = data.readLE(at: headerSize + 4)
        return StreamDimensions(width: Int(width), height: Int(height))
    }

    static func parseVibration(from data: Data, protocolVersion: Int) -> VibrationReport? {
        let headerSize = inboundHeaderSize(for: protocolVersion)
        let reportType = inboundReportType(in: data, protocolVersion: protocolVersion)
        guard reportType & vibrationReportType != 0 else { return nil }
        guard data.count >= headerSize + 11 else { return nil }
        var offset = headerSize
        guard data[offset] == fourMotorRumbleType else { return nil }
        offset += 1
        let gamepadIndex = data[offset]
        offset += 1
        let leftMotorPercent = Float(data[offset]) / 100.0
        offset += 1
        let rightMotorPercent = Float(data[offset]) / 100.0
        offset += 1
        let leftTriggerMotorPercent = Float(data[offset]) / 100.0
        offset += 1
        let rightTriggerMotorPercent = Float(data[offset]) / 100.0
        offset += 1
        let durationMs: UInt16 = data.readLE(at: offset)
        offset += 2
        _ = data.readLE(at: offset) as UInt16
        offset += 2
        _ = data[offset]
        return VibrationReport(
            gamepadIndex: gamepadIndex,
            leftMotorPercent: leftMotorPercent,
            rightMotorPercent: rightMotorPercent,
            leftTriggerMotorPercent: leftTriggerMotorPercent,
            rightTriggerMotorPercent: rightTriggerMotorPercent,
            durationMs: durationMs
        )
    }

    private static func makeHeaderBuffer(reportType: UInt16, sequence: UInt32, payloadSize: Int, protocolVersion: Int) -> Data {
        let headerSize = headerSize(for: protocolVersion)
        var buffer = Data(count: headerSize + payloadSize)
        var offset = 0
        if protocolVersion >= 8 {
            buffer.writeLE(reportType, at: offset)
            offset += 2
        } else {
            buffer[offset] = UInt8(reportType & 0xFF)
            offset += 1
        }
        buffer.writeLE(sequence, at: offset)
        offset += 4
        if protocolVersion >= 7 {
            buffer.writeLE(Double(Int64(monotonicMilliseconds())), at: offset)
        }
        return buffer
    }

    private static func headerSize(for protocolVersion: Int) -> Int {
        if protocolVersion <= 6 { return 5 }
        if protocolVersion == 7 { return 13 }
        return 14
    }

    private static func inboundHeaderSize(for protocolVersion: Int) -> Int {
        protocolVersion >= 8 ? 2 : 1
    }

    private static func outboundReportType(in data: Data, protocolVersion: Int) -> UInt16 {
        if protocolVersion >= 8 {
            return data.readLE(at: 0)
        }
        return UInt16(data[0])
    }

    private static func inboundReportType(in data: Data, protocolVersion: Int) -> UInt16 {
        guard data.isEmpty == false else { return 0 }
        if protocolVersion >= 8, data.count >= 2 {
            return data.readLE(at: 0)
        }
        return UInt16(data[0])
    }

    private static func monotonicMilliseconds() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    private static func scaledMilliseconds(_ value: Double) -> UInt32 {
        guard value.isFinite else { return 0 }
        let scaled = (value * 10.0).rounded()
        guard scaled > 0 else { return 0 }
        return UInt32(min(scaled, Double(UInt32.max)))
    }

    private static func normalizeAxis(_ value: Float) -> Int16 {
        Int16(max(-1, min(1, value)) * 32767.0)
    }

    private static func normalizeTrigger(_ value: Float) -> UInt16 {
        UInt16(max(0, min(1, value)) * 65535.0)
    }
}

extension Data {
    mutating func writeLE(_ value: UInt16, at offset: Int) {
        self[offset] = UInt8(value & 0xFF)
        self[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    mutating func writeLE(_ value: Int16, at offset: Int) {
        writeLE(UInt16(bitPattern: value), at: offset)
    }

    mutating func writeLE(_ value: UInt32, at offset: Int) {
        self[offset] = UInt8(value & 0xFF)
        self[offset + 1] = UInt8((value >> 8) & 0xFF)
        self[offset + 2] = UInt8((value >> 16) & 0xFF)
        self[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    mutating func writeBE(_ value: UInt32, at offset: Int) {
        self[offset] = UInt8((value >> 24) & 0xFF)
        self[offset + 1] = UInt8((value >> 16) & 0xFF)
        self[offset + 2] = UInt8((value >> 8) & 0xFF)
        self[offset + 3] = UInt8(value & 0xFF)
    }

    mutating func writeLE(_ value: Double, at offset: Int) {
        var value = value
        let bytes = Swift.withUnsafeBytes(of: &value) { Array($0) }
        for (index, byte) in bytes.enumerated() {
            self[offset + index] = byte
        }
    }

    func readLE<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        let range = offset..<(offset + MemoryLayout<T>.size)
        _ = Swift.withUnsafeMutableBytes(of: &value) { destination in
            copyBytes(to: destination, from: range)
        }
        return T(littleEndian: value)
    }
}

extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
