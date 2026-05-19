import AVFoundation
import Foundation
import SwiftUI
import UIKit
@preconcurrency import WebRTC

final class WebRTCStreamClient: NSObject, @unchecked Sendable {
    // WebRTC invokes delegates on internal background queues. Mutable connection state is guarded
    // by `stateLock`; UIKit video attachment is hopped back to the main queue.
    let videoView: DirectSampleBufferVideoView

    var onConnectionStateChange: ((PeerConnectionState) -> Void)?
    var onLocalCandidate: ((IceCandidatePayload) -> Void)?
    var onDiagnosticEvent: ((String, [String: String]) -> Void)?
    var onDataChannelOpen: ((DataChannelKind) -> Void)?
    var onDataChannelData: ((DataChannelKind, Data) -> Void)?
    var onDataChannelText: ((DataChannelKind, String) -> Void)?
    var onVideoReady: (() -> Void)?
    var onFrameMetadata: ((VideoFrameMetadata) -> Void)?

    private let stateLock = NSLock()
    private let sdpProcessor = StreamingSDPProcessor()
    private let factory: RTCPeerConnectionFactory
    private let videoRenderer = DirectSampleBufferVideoRenderer()
    private var peerConnection: RTCPeerConnection?
    private var dataChannels: [DataChannelKind: RTCDataChannel] = [:]
    private var localCandidates: [IceCandidatePayload] = []
    private var pendingRemoteCandidates: [IceCandidatePayload] = []
    private var remoteVideoTrack: RTCVideoTrack?

    @MainActor
    override init() {
        RTCInitializeSSL()
        Self.configureAudioForTVOS()

        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        factory = RTCPeerConnectionFactory(
            encoderFactory: encoderFactory,
            decoderFactory: decoderFactory
        )

        videoView = DirectSampleBufferVideoView(frame: .zero)
        videoView.backgroundColor = .black

        super.init()
        videoRenderer.bind(to: videoView)
        videoRenderer.onDiagnosticEvent = { [weak self] event, fields in
            self?.onDiagnosticEvent?(event, fields)
        }
        videoRenderer.onFirstFrameDisplayed = { [weak self] in
            self?.onVideoReady?()
        }
        videoRenderer.onFrameMetadata = { [weak self] metadata in
            self?.onFrameMetadata?(metadata)
        }
        createPeerConnection()
    }

    func prepareOffer(profile: AppleTVStreamProfile) {
        guard let peerConnection else { return }

        let audioInit = RTCRtpTransceiverInit()
        audioInit.direction = .recvOnly
        peerConnection.addTransceiver(of: .audio, init: audioInit)

        let videoInit = RTCRtpTransceiverInit()
        videoInit.direction = .recvOnly
        if let videoTransceiver = peerConnection.addTransceiver(of: .video, init: videoInit) {
            applyVideoCodecPreferences(to: videoTransceiver)
        }

        for kind in DataChannelKind.allCases {
            let configuration = RTCDataChannelConfiguration()
            configuration.isOrdered = true
            configuration.`protocol` = kind.protocolName
            guard let channel = peerConnection.dataChannel(forLabel: kind.rawValue, configuration: configuration) else {
                continue
            }
            channel.delegate = self
            dataChannels[kind] = channel
        }
    }

    func createOffer() async throws -> SessionDescription {
        guard let peerConnection else {
            throw StreamError.webRTC("Peer connection is not available.")
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        return try await withCheckedThrowingContinuation { continuation in
            peerConnection.offer(for: constraints) { description, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let description else {
                    continuation.resume(throwing: StreamError.webRTC("WebRTC did not produce an SDP offer."))
                    return
                }
                continuation.resume(returning: SessionDescription(type: .offer, sdp: description.sdp))
            }
        }
    }

    func setLocalDescription(_ description: SessionDescription) async throws {
        guard let peerConnection else {
            throw StreamError.webRTC("Peer connection is not available.")
        }
        let rtcDescription = RTCSessionDescription(type: .offer, sdp: description.sdp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setLocalDescription(rtcDescription) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func setRemoteDescription(_ description: SessionDescription) async throws {
        guard let peerConnection else {
            throw StreamError.webRTC("Peer connection is not available.")
        }
        let rtcDescription = RTCSessionDescription(type: .answer, sdp: description.sdp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setRemoteDescription(rtcDescription) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }

        let pending = stateLock.withLock { () -> [IceCandidatePayload] in
            let pending = pendingRemoteCandidates
            pendingRemoteCandidates.removeAll(keepingCapacity: true)
            return pending
        }
        for candidate in pending {
            try await addRemoteIceCandidate(candidate)
        }
        publishExistingRemoteTracks()
    }

    func addRemoteIceCandidate(_ candidate: IceCandidatePayload) async throws {
        guard let peerConnection else { return }
        guard peerConnection.remoteDescription != nil else {
            stateLock.withLock {
                pendingRemoteCandidates.append(candidate)
            }
            return
        }

        let candidateSDP = candidate.candidate.hasPrefix("a=")
            ? String(candidate.candidate.dropFirst(2))
            : candidate.candidate
        let trimmedCandidateSDP = candidateSDP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCandidateSDP.isEmpty == false, trimmedCandidateSDP != "end-of-candidates" else {
            onDiagnosticEvent?("webrtc.ice.remoteCandidate.skipped", ["reason": "end-of-candidates"])
            return
        }
        let trimmedMid = candidate.sdpMid.trimmingCharacters(in: .whitespacesAndNewlines)
        let sdpMid = trimmedMid.isEmpty ? nil : trimmedMid
        let rtcCandidate = RTCIceCandidate(
            sdp: trimmedCandidateSDP,
            sdpMLineIndex: Int32(candidate.sdpMLineIndex),
            sdpMid: sdpMid
        )
        do {
            try await add(rtcCandidate, to: peerConnection)
        } catch {
            guard sdpMid != nil else { throw error }
            onDiagnosticEvent?("webrtc.ice.remoteCandidate.retryWithoutMid", [
                "sdpMLineIndex": "\(candidate.sdpMLineIndex)"
            ])
            let fallbackCandidate = RTCIceCandidate(
                sdp: trimmedCandidateSDP,
                sdpMLineIndex: Int32(candidate.sdpMLineIndex),
                sdpMid: nil
            )
            try await add(fallbackCandidate, to: peerConnection)
        }
    }

    private func add(_ candidate: RTCIceCandidate, to peerConnection: RTCPeerConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.add(candidate) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func stableLocalCandidates(maxWaitSeconds: TimeInterval = 5) async -> [IceCandidatePayload] {
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        var stablePolls = 0
        var previousCount = -1
        var latest: [IceCandidatePayload] = []

        while Date() < deadline {
            latest = stateLock.withLock { localCandidates }
            if latest.contains(where: { $0.candidate.localizedCaseInsensitiveContains("end-of-candidates") }) {
                return latest
            }
            if latest.count == previousCount {
                stablePolls += 1
                if stablePolls >= 2 {
                    return latest
                }
            } else {
                stablePolls = 0
                previousCount = latest.count
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return latest
    }

    func currentConnectionState() -> PeerConnectionState {
        stateLock.withLock {
            mapConnectionState(peerConnection?.connectionState)
        }
    }

    func send(channel kind: DataChannelKind, data: Data) async throws {
        let channel = stateLock.withLock { dataChannels[kind] }
        guard let channel else {
            throw StreamError.webRTC("Data channel \(kind.rawValue) is unavailable.")
        }
        guard channel.sendData(RTCDataBuffer(data: data, isBinary: true)) else {
            throw StreamError.webRTC("Data channel \(kind.rawValue) rejected a \(data.count)-byte packet.")
        }
    }

    func sendString(channel kind: DataChannelKind, text: String) async throws {
        guard let data = text.data(using: .utf8) else { return }
        let channel = stateLock.withLock { dataChannels[kind] }
        guard let channel else {
            throw StreamError.webRTC("Data channel \(kind.rawValue) is unavailable.")
        }
        guard channel.sendData(RTCDataBuffer(data: data, isBinary: false)) else {
            throw StreamError.webRTC("Data channel \(kind.rawValue) rejected a \(data.count)-byte text packet.")
        }
    }

    func close() async {
        let snapshot = stateLock.withLock {
            let snapshot = (
                peerConnection: self.peerConnection,
                channels: Array(dataChannels.values),
                videoTrack: remoteVideoTrack
            )
            self.peerConnection = nil
            dataChannels.removeAll()
            localCandidates.removeAll()
            pendingRemoteCandidates.removeAll()
            remoteVideoTrack = nil
            return snapshot
        }

        for channel in snapshot.channels {
            channel.delegate = nil
            channel.close()
        }
        snapshot.peerConnection?.delegate = nil
        snapshot.peerConnection?.close()

        await MainActor.run {
            snapshot.videoTrack?.remove(videoRenderer)
            videoRenderer.reset()
        }
    }

    private func createPeerConnection() {
        let configuration = RTCConfiguration()
        configuration.iceServers = []
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require

        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["DtlsSrtpKeyAgreement": "true"]
        )
        let connection = factory.peerConnection(with: configuration, constraints: constraints, delegate: self)
        stateLock.withLock {
            peerConnection = connection
        }
    }

    private func applyVideoCodecPreferences(to transceiver: RTCRtpTransceiver) {
        let capabilities = factory.rtpReceiverCapabilities(forKind: kRTCMediaStreamTrackKindVideo)
        let codecCapabilities = capabilities.codecs
        let rankedCapabilities = codecCapabilities.map {
            VideoCodecCapability(mimeType: $0.mimeType, fmtp: fmtpLine(from: $0.parameters))
        }
        let preferredModels = sdpProcessor.preferredVideoCodecCapabilities(rankedCapabilities)
        let preferredCodecs = preferredModels.compactMap { preferred in
            codecCapabilities.first { codec in
                codec.mimeType.caseInsensitiveCompare(preferred.mimeType) == .orderedSame
                    && fmtpLine(from: codec.parameters) == preferred.fmtp
            }
        }
        guard preferredCodecs.isEmpty == false else { return }
        do {
            try transceiver.setCodecPreferences(preferredCodecs, error: ())
        } catch {
            print("[WebRTC] Failed to set video codec preferences: \(error.localizedDescription)")
            onDiagnosticEvent?("webrtc.codecPreferences.failed", ["error": error.localizedDescription])
        }

        if let selected = preferredModels.first(where: { $0.mimeType.caseInsensitiveCompare("video/H264") == .orderedSame }) {
            print("[WebRTC] Preferred H.264 profile: \(sdpProcessor.h264ProfileLabel(fmtp: selected.fmtp)) \(selected.fmtp ?? "")")
            onDiagnosticEvent?("webrtc.codecPreferences.h264", [
                "profile": sdpProcessor.h264ProfileLabel(fmtp: selected.fmtp),
                "fmtp": selected.fmtp ?? ""
            ])
        }
    }

    private func fmtpLine(from parameters: [String: String]) -> String? {
        guard parameters.isEmpty == false else { return nil }
        return parameters
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ";")
    }

    private func publishExistingRemoteTracks() {
        let receivers = stateLock.withLock { peerConnection?.receivers ?? [] }
        for receiver in receivers {
            if let track = receiver.track {
                handleRemoteTrack(track)
            }
        }
    }

    private func handleRemoteTrack(_ track: RTCMediaStreamTrack) {
        onDiagnosticEvent?("webrtc.remoteTrack.inspect", [
            "kind": track.kind,
            "type": String(describing: Swift.type(of: track)),
            "isVideoTrack": (track is RTCVideoTrack) ? "true" : "false",
            "enabled": track.isEnabled ? "true" : "false"
        ])
        guard track.kind == kRTCMediaStreamTrackKindVideo,
              let videoTrack = track as? RTCVideoTrack else {
            onDiagnosticEvent?("webrtc.remoteTrack.skipped", [
                "kind": track.kind,
                "type": String(describing: Swift.type(of: track))
            ])
            return
        }
        DispatchQueue.main.async { [weak self, videoTrack] in
            guard let self else { return }
            var didAttach = false
            self.stateLock.withLock {
                if let currentTrack = self.remoteVideoTrack, currentTrack.trackId == videoTrack.trackId {
                    return
                }
                self.remoteVideoTrack?.remove(self.videoRenderer)
                self.remoteVideoTrack = videoTrack
                didAttach = true
            }
            guard didAttach else {
                self.onDiagnosticEvent?("webrtc.videoTrack.alreadyAttached", [
                    "isEnabled": videoTrack.isEnabled ? "true" : "false"
                ])
                return
            }
            self.videoRenderer.reset()
            videoTrack.add(self.videoRenderer)
            self.onDiagnosticEvent?("webrtc.videoTrack.attached", [
                "renderer": "directSampleBuffer",
                "trackID": videoTrack.trackId,
                "isEnabled": videoTrack.isEnabled ? "true" : "false"
            ])
        }
    }

    private static func configureAudioForTVOS() {
        let config = RTCAudioSessionConfiguration.webRTC()
        config.category = AVAudioSession.Category.playback.rawValue
        config.mode = AVAudioSession.Mode.moviePlayback.rawValue
        config.categoryOptions = []
        config.sampleRate = 48_000
        config.ioBufferDuration = 0.02
        config.inputNumberOfChannels = 0
        config.outputNumberOfChannels = 2
        RTCAudioSessionConfiguration.setWebRTC(config)

        let rtcAudioSession = RTCAudioSession.sharedInstance()
        rtcAudioSession.useManualAudio = false
        rtcAudioSession.isAudioEnabled = true

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    private func mapConnectionState(_ state: RTCPeerConnectionState?) -> PeerConnectionState {
        switch state {
        case .connected:
            .connected
        case .connecting:
            .connecting
        case .disconnected:
            .disconnected
        case .failed:
            .failed
        case .closed:
            .closed
        case .new:
            .new
        default:
            .new
        }
    }
}

extension WebRTCStreamClient: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        onDiagnosticEvent?("webrtc.signaling.state", ["state": String(describing: stateChanged)])
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        onDiagnosticEvent?("webrtc.iceConnection.state", ["state": String(describing: newState)])
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        onDiagnosticEvent?("webrtc.iceGathering.state", ["state": String(describing: newState)])
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let payload = IceCandidatePayload(
            candidate: "a=\(candidate.sdp)",
            sdpMLineIndex: Int(candidate.sdpMLineIndex),
            sdpMid: candidate.sdpMid ?? "0"
        )
        stateLock.withLock {
            localCandidates.append(payload)
        }
        onDiagnosticEvent?("webrtc.ice.localCandidate", [
            "sdpMid": payload.sdpMid,
            "sdpMLineIndex": "\(payload.sdpMLineIndex)"
        ])
        onLocalCandidate?(payload)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        let mapped = mapConnectionState(newState)
        onConnectionStateChange?(mapped)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        onDiagnosticEvent?("webrtc.receiving.transceiver", [
            "mid": transceiver.mid,
            "mediaType": "\(transceiver.mediaType.rawValue)"
        ])
        if let track = transceiver.receiver.track {
            handleRemoteTrack(track)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        onDiagnosticEvent?("webrtc.receiver.added", [
            "trackKind": rtpReceiver.track?.kind ?? "nil",
            "streamCount": "\(mediaStreams.count)"
        ])
        if let track = rtpReceiver.track {
            handleRemoteTrack(track)
        }
    }
}

extension WebRTCStreamClient: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        onDiagnosticEvent?("webrtc.datachannel.state", [
            "label": dataChannel.label,
            "protocol": dataChannel.`protocol`,
            "readyState": "\(dataChannel.readyState.rawValue)"
        ])
        guard dataChannel.readyState == .open,
              let kind = DataChannelKind(rawValue: dataChannel.label) else {
            return
        }
        onDataChannelOpen?(kind)
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let kind = DataChannelKind(rawValue: dataChannel.label) else { return }
        let data = buffer.data as Data
        if buffer.isBinary {
            onDataChannelData?(kind, data)
        } else if let text = String(data: data, encoding: .utf8) {
            onDataChannelText?(kind, text)
        }
    }
}

struct StreamVideoSurface: UIViewRepresentable {
    let client: WebRTCStreamClient

    func makeUIView(context: Context) -> DirectSampleBufferVideoView {
        client.videoView
    }

    func updateUIView(_ uiView: DirectSampleBufferVideoView, context: Context) {}
}
