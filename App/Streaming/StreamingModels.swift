import Foundation

struct StreamLaunchRequest: Identifiable, Equatable {
    let id = UUID()
    let card: GameCard

    var title: String { card.title }
    var backgroundArtworkURL: URL? { card.backgroundURL }
    var cloudTitleID: String? { card.preferredCloudTitleID }
}

enum StreamStartupPhase: Equatable {
    case idle
    case signingIn
    case startingSession
    case waitingForResources(estimatedSeconds: Int?)
    case provisioning
    case connecting
    case connected
    case stopping
    case failed(String)

    var title: String {
        switch self {
        case .idle:
            "Preparing stream"
        case .signingIn:
            "Checking your Xbox account"
        case .startingSession:
            "Starting cloud session"
        case .waitingForResources:
            "Waiting for a server"
        case .provisioning:
            "Preparing your Xbox"
        case .connecting:
            "Connecting video"
        case .connected:
            "Connected"
        case .stopping:
            "Ending stream"
        case .failed:
            "Stream could not start"
        }
    }

    var detail: String {
        switch self {
        case .idle:
            return "Getting everything ready."
        case .signingIn:
            return "Refreshing the current Apple TV user's cloud gaming token."
        case .startingSession:
            return "Asking Xbox Cloud Gaming to reserve a session."
        case .waitingForResources(let estimatedSeconds):
            if let estimatedSeconds, estimatedSeconds > 0 {
                return "Estimated wait \(Self.formattedWait(seconds: estimatedSeconds))."
            }
            return "Your game is queued until a server slot opens."
        case .provisioning:
            return "Your game is being prepared on Microsoft's side."
        case .connecting:
            return "Negotiating H.264 video, audio, and controller input."
        case .connected:
            return "Hold L3 + R3 to end the stream cleanly."
        case .stopping:
            return "Closing WebRTC and telling Xbox Cloud Gaming to stop the session."
        case .failed(let message):
            return message
        }
    }

    private static func formattedWait(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) seconds" }
        let minutes = Int(ceil(Double(seconds) / 60.0))
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

enum PeerConnectionState: String, Sendable, Equatable {
    case new
    case connecting
    case connected
    case disconnected
    case failed
    case closed
}

enum DataChannelKind: String, Sendable, CaseIterable {
    case message
    case control
    case input
    case chat

    var protocolName: String {
        switch self {
        case .message: "messageV1"
        case .control: "controlV1"
        case .input: "1.0"
        case .chat: "chatV1"
        }
    }
}

struct SessionDescription: Sendable, Equatable {
    enum Kind: Sendable {
        case offer
        case answer
    }

    let type: Kind
    let sdp: String
}

struct IceCandidatePayload: Codable, Sendable, Equatable {
    let candidate: String
    let sdpMLineIndex: Int
    let sdpMid: String
    let usernameFragment: String?

    init(candidate: String, sdpMLineIndex: Int, sdpMid: String, usernameFragment: String? = nil) {
        self.candidate = candidate
        self.sdpMLineIndex = sdpMLineIndex
        self.sdpMid = sdpMid
        self.usernameFragment = usernameFragment
    }
}

struct StreamDimensions: Sendable, Equatable {
    let width: Int
    let height: Int
}

struct VideoFrameMetadata: Sendable, Equatable {
    let serverDataKey: UInt32
    let firstFramePacketArrivalTimeMs: Double
    let frameSubmittedTimeMs: Double
    let frameDecodedTimeMs: Double
    let frameRenderedTimeMs: Double
}

struct StreamSDPAnswer: Sendable, Equatable {
    let sdp: String
    let status: String?
    let sdpType: String?
    let chatVersion: Int?
    let controlVersion: Int?
    let inputVersion: Int?
    let messageVersion: Int?
    let reliableInputVersion: Int?
    let unreliableInputVersion: Int?
    let responseShape: String
}

struct StreamConfigurationStatus: Sendable, Equatable {
    let httpStatus: Int?
    let responseShape: String
    let overrideShape: String?
    let error: String?
}

struct AppleTVStreamProfile: Sendable, Equatable {
    let dimensions = StreamDimensions(width: 2560, height: 1440)
    let deviceInfoDisplayDimensions = StreamDimensions(width: 3024, height: 1964)
    let userRequestedResolutionAlias = "1440"
    let preferredFrameRate = 60
    let locale = "en-GB"
    let clientOSName = "macOS"
    let clientOSVersion = "10.15.7"
    let clientHardwareMake = "Apple"
    let clientBrowserVersion = "148.0.0.0"
    let preferIPv6 = true
    let keyframeIntervalSeconds = 2
    let stereoAudioEnabled = true
    let maxVideoBitrateKbps: Int? = nil
    let maxAudioBitrateKbps: Int? = nil

    static let current = AppleTVStreamProfile()
}

struct StreamSessionStartResponse: Decodable, Sendable, Equatable {
    let sessionPath: String
    let sessionId: String?
    let state: String?
}

struct StreamStateResponse: Decodable, Sendable, Equatable {
    struct ErrorDetails: Decodable, Sendable, Equatable {
        let code: String
        let message: String
    }

    let state: String
    let errorDetails: ErrorDetails?
}

struct WaitTimeResponse: Decodable, Sendable, Equatable {
    let estimatedTotalWaitTimeInSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case estimatedTotalWaitTimeInSeconds
        case estimatedWaitTimeInSeconds
        case estimatedWaitTime
        case waitTimeInSeconds
        case totalWaitTimeInSeconds
        case waitTimeSeconds
        case waitSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        estimatedTotalWaitTimeInSeconds = try Self.decodeFirstInt(
            from: container,
            keys: [
                .estimatedTotalWaitTimeInSeconds,
                .estimatedWaitTimeInSeconds,
                .estimatedWaitTime,
                .waitTimeInSeconds,
                .totalWaitTimeInSeconds,
                .waitTimeSeconds,
                .waitSeconds
            ]
        )
    }

    private static func decodeFirstInt(
        from container: KeyedDecodingContainer<CodingKeys>,
        keys: [CodingKeys]
    ) throws -> Int? {
        for key in keys {
            if let value = try container.decodeIfPresent(Int.self, forKey: key) {
                return value
            }
            if let string = try container.decodeIfPresent(String.self, forKey: key),
               let value = Int(string) {
                return value
            }
        }
        return nil
    }
}

struct StreamWaitTimeStatus: Sendable, Equatable {
    let httpStatus: Int?
    let estimatedSeconds: Int?
    let responseShape: String?
    let error: String?
}

enum StreamError: LocalizedError {
    case missingTitleID
    case http(status: Int, body: String)
    case malformedResponse(String)
    case timedOut(String)
    case webRTC(String)

    var errorDescription: String? {
        switch self {
        case .missingTitleID:
            "This title does not expose a cloud streaming id yet."
        case .http(let status, let body):
            body.isEmpty ? "Xbox Cloud Gaming returned HTTP \(status)." : "Xbox Cloud Gaming returned HTTP \(status): \(body)"
        case .malformedResponse(let message):
            message
        case .timedOut(let message):
            message
        case .webRTC(let message):
            message
        }
    }
}
