import Foundation

actor XCloudStreamAPI {
    private let credentials: XCloudCredentials
    private let profile: AppleTVStreamProfile
    private let session: URLSession
    private let deviceInfo: String

    init(
        credentials: XCloudCredentials,
        profile: AppleTVStreamProfile = .current,
        session: URLSession = .shared
    ) {
        self.credentials = credentials
        self.profile = profile
        self.session = session
        self.deviceInfo = Self.makeDeviceInfo(profile: profile)
    }

    func startCloudStream(titleID: String) async throws -> StreamSessionStartResponse {
        let body = StartStreamBody(
            clientSessionId: UUID().uuidString.lowercased(),
            titleId: titleID,
            systemUpdateGroup: "",
            settings: StreamSettings(profile: profile),
            serverId: "",
            fallbackRegionNames: fallbackRegionNames
        )
        return try await post("/v5/sessions/cloud/play", body: body, responseType: StreamSessionStartResponse.self)
    }

    func waitUntilReadyOrProvisioned(
        sessionPath: String,
        titleID: String,
        timeout: TimeInterval = 300,
        onState: (@Sendable (String, StreamWaitTimeStatus?) -> Void)? = nil
    ) async throws -> String {
        try await waitForState(
            sessionPath: sessionPath,
            titleID: titleID,
            acceptedStates: ["ReadyToConnect", "Provisioned"],
            timeout: timeout,
            onState: onState
        )
    }

    func waitUntilProvisioned(
        sessionPath: String,
        titleID: String,
        timeout: TimeInterval = 300,
        onState: (@Sendable (String, StreamWaitTimeStatus?) -> Void)? = nil
    ) async throws {
        _ = try await waitForState(
            sessionPath: sessionPath,
            titleID: titleID,
            acceptedStates: ["Provisioned"],
            timeout: timeout,
            onState: onState
        )
    }

    func sendCloudConnectAuth(sessionPath: String) async throws {
        struct Body: Encodable { let userToken: String }
        try await postVoid("\(sessionPath)/connect", body: Body(userToken: credentials.connectUserToken))
    }

    func streamConfigurationStatus(sessionPath: String) async -> StreamConfigurationStatus {
        do {
            let (data, response) = try await rawGet("\(sessionPath)/configuration")
            guard let http = response as? HTTPURLResponse else {
                return StreamConfigurationStatus(
                    httpStatus: nil,
                    responseShape: Self.redactedJSONShape(from: data),
                    overrideShape: nil,
                    error: "missing-http-response"
                )
            }

            let overrideShape = Self.clientStreamingConfigOverrideShape(from: data)
            return StreamConfigurationStatus(
                httpStatus: http.statusCode,
                responseShape: Self.redactedJSONShape(from: data),
                overrideShape: overrideShape,
                error: (200...299).contains(http.statusCode) ? nil : "http-\(http.statusCode)"
            )
        } catch {
            return StreamConfigurationStatus(
                httpStatus: nil,
                responseShape: "unavailable",
                overrideShape: nil,
                error: error.localizedDescription
            )
        }
    }

    func sendSDPOffer(sessionPath: String, sdp: String) async throws -> StreamSDPAnswer {
        let body = SDPOfferBody(
            messageType: "offer",
            sdp: sdp,
            requestId: "1",
            configuration: SDPChannelConfig(
                chatStream: VersionRange(minVersion: 1, maxVersion: 1),
                chatConfiguration: ChatConfiguration(
                    bytesPerSample: 2,
                    format: AudioFormat(codec: "opus", container: "webm"),
                    numChannels: 1,
                    sampleFrequencyHz: 24000
                ),
                chat: VersionRange(minVersion: 1, maxVersion: 1),
                control: VersionRange(minVersion: 1, maxVersion: 3),
                input: VersionRange(minVersion: 1, maxVersion: 10),
                useUnreliableInput: false,
                message: VersionRange(minVersion: 1, maxVersion: 1),
                reliableinput: VersionRange(minVersion: 9, maxVersion: 10),
                unreliableinput: VersionRange(minVersion: 9, maxVersion: 10)
            )
        )

        let (data, response) = try await postRaw("\(sessionPath)/sdp", body: body)
        if let answer = try parseSDPResponse(data: data, response: response) {
            return answer
        }

        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(500))
            let (data, response) = try await rawGet("\(sessionPath)/sdp")
            if let answer = try parseSDPResponse(data: data, response: response) {
                return answer
            }
        }

        throw StreamError.timedOut("Timed out waiting for Xbox Cloud Gaming's SDP answer.")
    }

    func exchangeICE(sessionPath: String, localCandidates: [IceCandidatePayload]) async throws -> [IceCandidatePayload] {
        let normalized = localCandidates.compactMap { candidate -> IceCandidatePayload? in
            guard let normalizedCandidate = Self.normalizedOutboundCandidate(candidate.candidate) else { return nil }
            return IceCandidatePayload(
                candidate: normalizedCandidate,
                sdpMLineIndex: candidate.sdpMLineIndex,
                sdpMid: candidate.sdpMid,
                usernameFragment: candidate.usernameFragment
            )
        }
        let sorted = Self.sortedCandidates(Self.dedupedCandidates(normalized), preferIPv6: profile.preferIPv6)
        let preferred = sorted.filter { Self.isPreferredOutboundCandidate($0.candidate, preferIPv6: profile.preferIPv6) }
        let candidatesToSend = preferred.isEmpty ? sorted : preferred
        let wireCandidates = try candidatesToSend.map { candidate in
            let wire = IceCandidateWire(
                candidate: candidate.candidate,
                sdpMLineIndex: candidate.sdpMLineIndex,
                sdpMid: candidate.sdpMid,
                usernameFragment: candidate.usernameFragment
            )
            let data = try JSONEncoder().encode(wire)
            guard let text = String(data: data, encoding: .utf8) else {
                throw StreamError.malformedResponse("Could not encode ICE candidate.")
            }
            return text
        }

        try await postVoid("\(sessionPath)/ice", body: ICEOfferBody(candidates: wireCandidates))

        for _ in 0..<30 {
            try await Task.sleep(for: .seconds(1))
            let (data, response) = try await rawGet("\(sessionPath)/ice")
            guard let http = response as? HTTPURLResponse else { continue }
            if http.statusCode == 204 || data.isEmpty { continue }
            if let candidates = try parseICEResponse(data: data) {
                return candidates
            }
        }

        return []
    }

    func sendKeepalive(sessionPath: String) async throws {
        try await postVoid("\(sessionPath)/keepalive", body: EmptyBody())
    }

    func stopSession(sessionPath: String) async throws {
        var request = makeRequest(url: try url(for: sessionPath))
        request.httpMethod = "DELETE"
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) || http.statusCode == 404 else {
            throw StreamError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    private func waitForState(
        sessionPath: String,
        titleID: String,
        acceptedStates: Set<String>,
        timeout: TimeInterval,
        onState: (@Sendable (String, StreamWaitTimeStatus?) -> Void)?
    ) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let state = try await get("\(sessionPath)/state", responseType: StreamStateResponse.self)
            if acceptedStates.contains(state.state) {
                onState?(state.state, nil)
                return state.state
            }

            if let error = state.errorDetails {
                throw StreamError.malformedResponse("\(error.code): \(error.message)")
            }

            var waitStatus: StreamWaitTimeStatus?
            if state.state == "WaitingForResources" {
                do {
                    waitStatus = try await getWaitTime(sessionPath: sessionPath, titleID: titleID)
                } catch {
                    waitStatus = StreamWaitTimeStatus(
                        httpStatus: nil,
                        estimatedSeconds: nil,
                        responseShape: nil,
                        error: error.localizedDescription
                    )
                }
            }
            onState?(state.state, waitStatus)
            try await Task.sleep(for: .seconds(1))
        }

        throw StreamError.timedOut("Timed out waiting for the Xbox Cloud Gaming session to become ready.")
    }

    private func getWaitTime(sessionPath: String, titleID: String) async throws -> StreamWaitTimeStatus {
        let (data, response) = try await rawGet("\(sessionPath)/waittime/\(titleID)")
        guard let http = response as? HTTPURLResponse else {
            return StreamWaitTimeStatus(
                httpStatus: nil,
                estimatedSeconds: nil,
                responseShape: Self.redactedJSONShape(from: data),
                error: "missing-http-response"
            )
        }

        let shape = Self.redactedJSONShape(from: data)
        switch http.statusCode {
        case 204, 404:
            return StreamWaitTimeStatus(
                httpStatus: http.statusCode,
                estimatedSeconds: nil,
                responseShape: shape,
                error: nil
            )
        case 200...299:
            do {
                let decoded = try JSONDecoder().decode(WaitTimeResponse.self, from: data)
                return StreamWaitTimeStatus(
                    httpStatus: http.statusCode,
                    estimatedSeconds: decoded.estimatedTotalWaitTimeInSeconds,
                    responseShape: shape,
                    error: decoded.estimatedTotalWaitTimeInSeconds == nil ? "estimate-field-missing" : nil
                )
            } catch {
                return StreamWaitTimeStatus(
                    httpStatus: http.statusCode,
                    estimatedSeconds: nil,
                    responseShape: shape,
                    error: "decode-failed"
                )
            }
        default:
            return StreamWaitTimeStatus(
                httpStatus: http.statusCode,
                estimatedSeconds: nil,
                responseShape: shape,
                error: "http-\(http.statusCode)"
            )
        }
    }

    private func get<Response: Decodable>(_ path: String, responseType: Response.Type) async throws -> Response {
        let (data, response) = try await rawGet(path)
        return try decode(data: data, response: response, as: responseType)
    }

    private func post<Body: Encodable, Response: Decodable>(
        _ path: String,
        body: Body,
        responseType: Response.Type
    ) async throws -> Response {
        let (data, response) = try await postRaw(path, body: body)
        return try decode(data: data, response: response, as: responseType)
    }

    private func postRaw<Body: Encodable>(_ path: String, body: Body) async throws -> (Data, URLResponse) {
        var request = makeRequest(url: try url(for: path))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return (data, response)
    }

    private func postVoid<Body: Encodable>(_ path: String, body: Body) async throws {
        _ = try await postRaw(path, body: body)
    }

    private func rawGet(_ path: String) async throws -> (Data, URLResponse) {
        var request = makeRequest(url: try url(for: path))
        request.httpMethod = "GET"
        return try await session.data(for: request)
    }

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        request.setValue(deviceInfo, forHTTPHeaderField: "X-MS-Device-Info")
        request.setValue("Bearer \(credentials.gsToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decode<Response: Decodable>(data: Data, response: URLResponse, as type: Response.Type) throws -> Response {
        try validate(response: response, data: data)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw StreamError.malformedResponse(error.localizedDescription)
        }
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw StreamError.http(status: status, body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    private func url(for path: String) throws -> URL {
        let resolvedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: credentials.host + resolvedPath) else {
            throw StreamError.malformedResponse("Invalid xCloud URL for \(resolvedPath).")
        }
        return url
    }

    private var fallbackRegionNames: [String] {
        if let regionName = credentials.regionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           regionName.isEmpty == false {
            return [regionName]
        }
        guard let host = URL(string: credentials.host)?.host else { return [] }
        guard let region = host.split(separator: ".").first, region != "xgpuweb" else { return [] }
        return [String(region)]
    }

    private func parseSDPResponse(data: Data, response: URLResponse) throws -> StreamSDPAnswer? {
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 204 || data.isEmpty { return nil }
        let raw = try Self.jsonObject(from: data)
        if let error = Self.signalingError(in: raw) {
            throw StreamError.malformedResponse("SDP server error \(error.code): \(error.message)")
        }
        if let answer = Self.extractSDPAnswer(from: raw, responseShape: Self.redactedJSONShape(of: raw)) {
            return answer
        }
        throw StreamError.malformedResponse("Malformed SDP envelope.")
    }

    private func parseICEResponse(data: Data) throws -> [IceCandidatePayload]? {
        guard data.isEmpty == false else { return nil }
        let raw = try Self.jsonObject(from: data)
        if let error = Self.signalingError(in: raw) {
            throw StreamError.malformedResponse("ICE server error \(error.code): \(error.message)")
        }
        return Self.extractICECandidates(from: raw)
    }

    private static func redactedJSONShape(from data: Data) -> String {
        guard data.isEmpty == false else { return "empty" }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return "non-json bytes=\(data.count)"
        }
        return redactedJSONShape(of: object)
    }

    private static func redactedJSONShape(of object: Any, depth: Int = 0) -> String {
        guard depth < 2 else { return "..." }
        if object is NSNull { return "null" }

        if let dictionary = object as? [String: Any] {
            let keys = dictionary.keys.sorted()
            let displayed = keys.prefix(12).joined(separator: ",")
            let suffix = keys.count > 12 ? ",..." : ""
            return "object{\(displayed)\(suffix)}"
        }

        if let array = object as? [Any] {
            guard let first = array.first else { return "array[0]" }
            return "array[\(array.count)]<\(redactedJSONShape(of: first, depth: depth + 1))>"
        }

        if object is String { return "string" }
        if object is NSNumber { return "number-or-bool" }
        return String(describing: type(of: object))
    }

    private static func clientStreamingConfigOverrideShape(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let overridesText = dict["clientStreamingConfigOverrides"] as? String,
              let overridesData = overridesText.data(using: .utf8),
              let overrides = try? JSONSerialization.jsonObject(with: overridesData) else {
            return nil
        }
        return redactedJSONShape(of: overrides)
    }

    private static func makeDeviceInfo(profile: AppleTVStreamProfile) -> String {
        """
        {"appInfo":{"env":{"clientAppId":"www.xbox.com","clientAppType":"browser","clientAppVersion":"26.1.97","clientSdkVersion":"10.3.7","httpEnvironment":"prod","sdkInstallId":""}},"dev":{"hw":{"make":"Microsoft","model":"unknown","sdktype":"web"},"os":{"name":"\(profile.clientOSName)","ver":"22631.2715","platform":"desktop"},"displayInfo":{"dimensions":{"widthInPixels":\(profile.deviceInfoDisplayDimensions.width),"heightInPixels":\(profile.deviceInfoDisplayDimensions.height)},"pixelDensity":{"dpiX":1,"dpiY":1}},"browser":{"browserName":"chrome","browserVersion":"140.0.3485.54"}}}
        """
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func jsonObject(from data: Data) throws -> Any {
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw StreamError.malformedResponse(error.localizedDescription)
        }
    }

    private static func extractSDPAnswer(from raw: Any, responseShape: String) -> StreamSDPAnswer? {
        if let dict = raw as? [String: Any] {
            if let sdp = dict["sdp"] as? String, sdp.isEmpty == false {
                return StreamSDPAnswer(
                    sdp: sdp,
                    status: stringValue(dict["status"]),
                    sdpType: stringValue(dict["sdpType"]),
                    chatVersion: intValue(dict["chat"]),
                    controlVersion: intValue(dict["control"]),
                    inputVersion: intValue(dict["input"]),
                    messageVersion: intValue(dict["message"]),
                    reliableInputVersion: intValue(dict["reliableinput"]),
                    unreliableInputVersion: intValue(dict["unreliableinput"]),
                    responseShape: responseShape
                )
            }
            if let exchange = dict["exchangeResponse"] {
                return extractSDPAnswer(from: exchange, responseShape: responseShape)
            }
        }
        if let text = raw as? String, let nested = decodeJSONString(text) {
            return extractSDPAnswer(from: nested, responseShape: responseShape)
        }
        return nil
    }

    private static func extractICECandidates(from raw: Any) -> [IceCandidatePayload]? {
        if let array = raw as? [Any] {
            var decoded: [IceCandidatePayload] = []
            decoded.reserveCapacity(array.count)
            for element in array {
                guard let dict = element as? [String: Any], let candidate = decodeCandidate(dict) else {
                    return nil
                }
                decoded.append(candidate)
            }
            return decoded
        }
        if let dict = raw as? [String: Any] {
            if let exchange = dict["exchangeResponse"] { return extractICECandidates(from: exchange) }
            if let candidates = dict["iceCandidates"] { return extractICECandidates(from: candidates) }
            if let candidates = dict["candidates"] { return extractICECandidates(from: candidates) }
            if let candidate = decodeCandidate(dict) { return [candidate] }
        }
        if let text = raw as? String, let nested = decodeJSONString(text) {
            return extractICECandidates(from: nested)
        }
        return nil
    }

    private static func decodeCandidate(_ dict: [String: Any]) -> IceCandidatePayload? {
        guard let candidate = dict["candidate"] as? String,
              let lineIndex = intValue(dict["sdpMLineIndex"]) else {
            return nil
        }
        return IceCandidatePayload(
            candidate: candidate,
            sdpMLineIndex: lineIndex,
            sdpMid: (dict["sdpMid"] as? String) ?? "0",
            usernameFragment: dict["usernameFragment"] as? String
        )
    }

    private static func signalingError(in raw: Any) -> (code: String, message: String)? {
        guard let dict = raw as? [String: Any],
              let error = dict["errorDetails"] as? [String: Any],
              let code = error["code"] as? String,
              let message = error["message"] as? String else {
            return nil
        }
        return (code, message)
    }

    private static func decodeJSONString(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let int as Int: int
        case let number as NSNumber: number.intValue
        case let string as String: Int(string)
        default: nil
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    private static func normalizedOutboundCandidate(_ candidate: String) -> String? {
        var normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("a=") {
            normalized.removeFirst(2)
        }
        guard normalized.isEmpty == false, normalized != "end-of-candidates" else { return nil }
        return normalized.hasPrefix("candidate:") ? normalized : nil
    }

    private static func dedupedCandidates(_ candidates: [IceCandidatePayload]) -> [IceCandidatePayload] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            seen.insert("\(candidate.sdpMid)|\(candidate.sdpMLineIndex)|\(candidate.candidate)").inserted
        }
    }

    private static func sortedCandidates(_ candidates: [IceCandidatePayload], preferIPv6: Bool) -> [IceCandidatePayload] {
        candidates.enumerated().sorted { lhs, rhs in
            let left = iceSortScore(lhs.element.candidate, preferIPv6: preferIPv6)
            let right = iceSortScore(rhs.element.candidate, preferIPv6: preferIPv6)
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
    }

    private static func isPreferredOutboundCandidate(_ candidate: String, preferIPv6: Bool) -> Bool {
        let parts = candidate.split(separator: " ")
        guard parts.count >= 8, parts[2].lowercased() == "udp" else { return false }
        let address = String(parts[4])
        return preferIPv6 ? address.contains(":") : isLiteralIPv4(address)
    }

    private static func iceSortScore(_ candidate: String, preferIPv6: Bool) -> Int {
        let parts = candidate.split(separator: " ")
        guard parts.count >= 8 else { return 100 }
        let transport = parts[2].lowercased()
        let address = String(parts[4])
        guard transport == "udp" else { return 3 }
        if preferIPv6 {
            if address.contains(":") { return 0 }
            if isLiteralIPv4(address) { return 1 }
        } else {
            if isLiteralIPv4(address) { return 0 }
            if address.contains(":") { return 1 }
        }
        return 2
    }

    private static func isLiteralIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let value = Int(part), (0...255).contains(value) else { return false }
            return String(value) == part || part == "0"
        }
    }
}

private struct StartStreamBody: Encodable {
    let clientSessionId: String
    let titleId: String
    let systemUpdateGroup: String
    let settings: StreamSettings
    let serverId: String
    let fallbackRegionNames: [String]
}

private struct StreamSettings: Encodable {
    let nanoVersion = "V3;WebrtcTransport.dll"
    let enableOptionalDataCollection = false
    let enableTextToSpeech = false
    let highContrast = 0
    let magnifier = 0
    let locale: String
    let useIceConnection = false
    let timezoneOffsetMinutes: Int
    let sdkType = "web"
    let osName: String

    init(profile: AppleTVStreamProfile) {
        locale = profile.locale
        osName = profile.clientOSName
        timezoneOffsetMinutes = TimeZone.current.secondsFromGMT() / 60
    }
}

private struct SDPOfferBody: Encodable {
    let messageType: String
    let sdp: String
    let requestId: String
    let configuration: SDPChannelConfig
}

private struct SDPChannelConfig: Encodable {
    let chatStream: VersionRange
    let chatConfiguration: ChatConfiguration
    let chat: VersionRange
    let control: VersionRange
    let input: VersionRange
    let useUnreliableInput: Bool
    let message: VersionRange
    let reliableinput: VersionRange
    let unreliableinput: VersionRange
}

private struct ChatConfiguration: Encodable {
    let bytesPerSample: Int
    let format: AudioFormat
    let numChannels: Int
    let sampleFrequencyHz: Int
}

private struct AudioFormat: Encodable {
    let codec: String
    let container: String
}

private struct VersionRange: Encodable {
    let minVersion: Int
    let maxVersion: Int
}

private struct ICEOfferBody: Encodable {
    let candidates: [String]
}

private struct IceCandidateWire: Encodable {
    let candidate: String
    let sdpMLineIndex: Int
    let sdpMid: String
    let usernameFragment: String?
}

private struct EmptyBody: Encodable {}
