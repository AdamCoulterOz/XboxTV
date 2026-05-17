import Foundation
import Observation

@MainActor
@Observable
final class AuthSessionModel {
    enum State: Equatable {
        case checking
        case signedOut
        case signingIn(DeviceCodePrompt)
        case signedIn
    }

    private(set) var state: State = .checking
    private(set) var errorMessage: String?

    private let authService = MicrosoftDeviceAuthService()
    private var signInTask: Task<Void, Never>?

    func restore() async {
        guard state == .checking else { return }
        state = await authService.hasStoredRefreshToken() ? .signedIn : .signedOut
    }

    func beginSignIn() {
        errorMessage = nil
        signInTask?.cancel()
        signInTask = Task {
            do {
                let prompt = try await authService.requestDeviceCode()
                state = .signingIn(prompt)
                try await authService.pollForRefreshToken(prompt: prompt)
                state = .signedIn
            } catch is CancellationError {
                state = .signedOut
            } catch {
                errorMessage = error.localizedDescription
                state = .signedOut
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        errorMessage = nil
        state = .signedOut
    }

    func signOut() {
        signInTask?.cancel()
        signInTask = nil
        Task {
            await authService.signOut()
            state = .signedOut
        }
    }
}
