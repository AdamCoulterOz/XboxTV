import Foundation
import Security

struct DeviceCodePrompt: Equatable, Sendable {
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String?
    let expiresIn: Int
    let interval: Int
    let deviceCode: String
}

actor MicrosoftDeviceAuthService {
    private static let clientID = "1f907974-e22b-4810-a9de-d9647380c97e"
    private static let scope = "xboxlive.signin openid profile offline_access"
    private static let longPlayTokenScope = "service::http://Passport.NET/purpose::PURPOSE_XBOX_CLOUD_CONSOLE_TRANSFER_TOKEN"
    private static let preferredCloudRegion = "australiaeast"

    private let tokenStore = RefreshTokenStore()

    func hasStoredRefreshToken() async -> Bool {
        await tokenStore.load() != nil
    }

    func signOut() async {
        await tokenStore.delete()
    }

    func refreshXCloudCredentials() async throws -> XCloudCredentials {
        guard let refreshToken = await tokenStore.load() else {
            throw AuthFailure.missingRefreshToken
        }
        let accessToken = try await refreshMSAToken(refreshToken: refreshToken)
        let connectUserToken = try await refreshCloudConnectToken()
        let userToken = try await getXboxUserToken(msaAccessToken: accessToken)
        let xstsToken = try await getXSTSToken(userToken: userToken)
        return try await getXCloudToken(xstsToken: xstsToken, connectUserToken: connectUserToken)
    }

    func requestDeviceCode() async throws -> DeviceCodePrompt {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "scope", value: Self.scope)
        ]
        guard let body = components.percentEncodedQuery?.data(using: .utf8) else {
            throw AuthFailure.invalidRequest
        }

        var request = URLRequest(url: URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AuthFailure.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        let decoded = try JSONDecoder().decode(DeviceCodeResponse.self, from: data)
        return DeviceCodePrompt(
            userCode: decoded.userCode,
            verificationURI: "\(decoded.verificationURI)?otc=\(decoded.userCode)",
            verificationURIComplete: decoded.verificationURIComplete,
            expiresIn: decoded.expiresIn,
            interval: decoded.interval,
            deviceCode: decoded.deviceCode
        )
    }

    func pollForRefreshToken(prompt: DeviceCodePrompt) async throws {
        let deadline = Date().addingTimeInterval(TimeInterval(prompt.expiresIn))
        let interval = UInt64(max(1, prompt.interval)) * 1_000_000_000

        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: interval)

            do {
                let tokenResponse = try await exchangeDeviceCode(prompt.deviceCode)
                guard let refreshToken = tokenResponse.refreshToken, refreshToken.isEmpty == false else {
                    throw AuthFailure.missingRefreshToken
                }
                try await tokenStore.save(refreshToken)
                return
            } catch AuthFailure.authorizationPending {
                continue
            }
        }

        throw AuthFailure.expired
    }

    private func exchangeDeviceCode(_ deviceCode: String) async throws -> TokenResponse {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: "urn:ietf:params:oauth:grant-type:device_code"),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "device_code", value: deviceCode)
        ]
        guard let body = components.percentEncodedQuery?.data(using: .utf8) else {
            throw AuthFailure.invalidRequest
        }

        var request = URLRequest(url: URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        if let error = try? JSONDecoder().decode(TokenErrorResponse.self, from: data) {
            switch error.error {
            case "authorization_pending":
                throw AuthFailure.authorizationPending
            case "expired_token", "authorization_declined":
                throw AuthFailure.expired
            default:
                break
            }
        }

        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AuthFailure.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func refreshMSAToken(refreshToken: String) async throws -> String {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "scope", value: Self.scope)
        ]
        guard let body = components.percentEncodedQuery?.data(using: .utf8) else {
            throw AuthFailure.invalidRequest
        }

        var request = URLRequest(url: URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let response = try await tokenRequest(request)
        if let refreshToken = response.refreshToken {
            try await tokenStore.save(refreshToken)
        }
        return response.accessToken
    }

    private func refreshCloudConnectToken() async throws -> String {
        guard let refreshToken = await tokenStore.load() else {
            throw AuthFailure.missingRefreshToken
        }

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "scope", value: Self.longPlayTokenScope)
        ]
        guard let body = components.percentEncodedQuery?.data(using: .utf8) else {
            throw AuthFailure.invalidRequest
        }

        var request = URLRequest(url: URL(string: "https://login.live.com/oauth20_token.srf")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let response = try await tokenRequest(request)
        if let refreshToken = response.refreshToken {
            try await tokenStore.save(refreshToken)
        }
        return response.accessToken
    }

    private func getXboxUserToken(msaAccessToken: String) async throws -> String {
        let body = XboxAuthRequest(
            RelyingParty: "http://auth.xboxlive.com",
            TokenType: "JWT",
            Properties: XboxAuthProperties(
                AuthMethod: "RPS",
                SiteName: "user.auth.xboxlive.com",
                RpsTicket: "d=\(msaAccessToken)",
                UserTokens: nil,
                SandboxId: nil
            )
        )
        return try await postXboxJSON(
            url: "https://user.auth.xboxlive.com/user/authenticate",
            body: body
        ).Token
    }

    private func getXSTSToken(userToken: String) async throws -> String {
        let body = XboxAuthRequest(
            RelyingParty: "http://gssv.xboxlive.com/",
            TokenType: "JWT",
            Properties: XboxAuthProperties(
                AuthMethod: nil,
                SiteName: nil,
                RpsTicket: nil,
                UserTokens: [userToken],
                SandboxId: "RETAIL"
            )
        )
        return try await postXboxJSON(
            url: "https://xsts.auth.xboxlive.com/xsts/authorize",
            body: body
        ).Token
    }

    private func getXCloudToken(xstsToken: String, connectUserToken: String) async throws -> XCloudCredentials {
        var request = URLRequest(url: URL(string: "https://xgpuweb.gssv-play-prod.xboxlive.com/v2/login/user")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XboxComBrowser", forHTTPHeaderField: "x-gssv-client")
        request.httpBody = try JSONEncoder().encode(GssvLoginRequest(token: xstsToken, offeringId: "xgpuweb"))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AuthFailure.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let login = try JSONDecoder().decode(GssvLoginResponse.self, from: data)
        guard let region = login.region(named: Self.preferredCloudRegion) else {
            throw AuthFailure.regionUnavailable(
                region: Self.preferredCloudRegion,
                available: login.availableRegionNames
            )
        }
        return XCloudCredentials(
            gsToken: login.gsToken,
            connectUserToken: connectUserToken,
            host: region.baseURI.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            regionName: region.name
        )
    }

    private func tokenRequest(_ request: URLRequest) async throws -> TokenResponse {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AuthFailure.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func postXboxJSON<Body: Encodable>(url: String, body: Body) async throws -> XboxTokenResponse {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "x-xbl-contract-version")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AuthFailure.httpFailure(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(XboxTokenResponse.self, from: data)
    }
}

private struct DeviceCodeResponse: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String?
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
    }
}

private struct XboxAuthRequest: Encodable {
    let RelyingParty: String
    let TokenType: String
    let Properties: XboxAuthProperties
}

private struct XboxAuthProperties: Encodable {
    let AuthMethod: String?
    let SiteName: String?
    let RpsTicket: String?
    let UserTokens: [String]?
    let SandboxId: String?
}

private struct XboxTokenResponse: Decodable {
    let Token: String
}

private struct GssvLoginRequest: Encodable {
    let token: String
    let offeringId: String
}

private struct GssvLoginResponse: Decodable {
    let gsToken: String
    let offeringSettings: OfferingSettings?

    struct ResolvedRegion {
        let name: String
        let baseURI: String
    }

    var defaultRegionBaseURI: String? {
        let region = offeringSettings?.regions?.first(where: { $0.isDefault == true })
            ?? offeringSettings?.regions?.first
        return region?.baseUri
    }

    var availableRegionNames: [String] {
        offeringSettings?.regions?.compactMap(\.resolvedName) ?? []
    }

    func region(named requestedName: String) -> ResolvedRegion? {
        let normalizedRequestedName = requestedName.lowercased()
        guard let region = offeringSettings?.regions?.first(where: {
            $0.resolvedName?.lowercased() == normalizedRequestedName
        }) else {
            return nil
        }
        guard let name = region.resolvedName, let baseURI = region.baseUri?.nonEmptyTrimmed else {
            return nil
        }
        return ResolvedRegion(name: name, baseURI: baseURI)
    }

    struct OfferingSettings: Decodable {
        let regions: [Region]?
    }

    struct Region: Decodable {
        let name: String?
        let baseUri: String?
        let isDefault: Bool?

        var resolvedName: String? {
            if let name = name?.nonEmptyTrimmed {
                return name
            }
            guard let baseUri = baseUri?.nonEmptyTrimmed else { return nil }
            let url = URL(string: baseUri) ?? URL(string: "https://\(baseUri)")
            guard let firstHostLabel = url?.host?.split(separator: ".").first else { return nil }
            return String(firstHostLabel)
        }
    }
}

private struct TokenErrorResponse: Decodable {
    let error: String
}

private enum AuthFailure: LocalizedError {
    case invalidRequest
    case authorizationPending
    case expired
    case missingRefreshToken
    case httpFailure(statusCode: Int)
    case regionUnavailable(region: String, available: [String])

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            "Could not prepare the Microsoft sign-in request."
        case .authorizationPending:
            "Waiting for authorization."
        case .expired:
            "The sign-in code expired. Please try again."
        case .missingRefreshToken:
            "Microsoft did not return a refresh token."
        case .httpFailure(let statusCode):
            "Microsoft sign-in failed with HTTP \(statusCode)."
        case .regionUnavailable(let region, let available):
            "Microsoft did not return the \(region) cloud region. Available regions: \(available.joined(separator: ", "))."
        }
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private actor RefreshTokenStore {
    private let service = "au.adamcoulter.xbox.auth"
    private let account = "microsoft.refresh-token"

    func load() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) throws {
        let data = Data(token.utf8)
        var query = baseQuery()

        let update: [String: Any] = [
            kSecValueData as String: data
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess {
            return
        }

        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(query as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw AuthFailure.httpFailure(statusCode: Int(addStatus))
        }
    }

    func delete() {
        _ = SecItemDelete(baseQuery() as CFDictionary)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
