import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct DeviceLoginView: View {
    let session: AuthSessionModel

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.regularMaterial)
                .ignoresSafeArea()

            switch session.state {
            case .signingIn(let prompt):
                DeviceCodePanel(prompt: prompt) {
                    session.cancelSignIn()
                }
            default:
                SignInStartPanel(
                    errorMessage: session.errorMessage,
                    beginSignIn: session.beginSignIn
                )
            }
        }
    }
}

private struct SignInStartPanel: View {
    let errorMessage: String?
    let beginSignIn: () -> Void

    var body: some View {
        VStack(spacing: 36) {
            Image(systemName: "xbox.logo")
                .font(.system(size: 88, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 164, height: 164)
                .background(Color(red: 0.06, green: 0.48, blue: 0.06), in: RoundedRectangle(cornerRadius: 34, style: .continuous))

            VStack(spacing: 12) {
                Text("Sign in to Xbox")
                    .font(.largeTitle.weight(.bold))
                Text("Use your Microsoft account to continue.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.body)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
            }

            Button("Sign In") {
                beginSignIn()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DeviceCodePanel: View {
    let prompt: DeviceCodePrompt
    let cancel: () -> Void

    private var qrURLString: String {
        prompt.verificationURIComplete ?? prompt.verificationURI
    }

    var body: some View {
        HStack(spacing: 76) {
            VStack(spacing: 22) {
                Text("Scan to Sign In")
                    .font(.title.bold())

                QRCodeImage(text: qrURLString)
                    .frame(width: 430, height: 430)
                    .padding(24)
                    .background(.white, in: RoundedRectangle(cornerRadius: 30, style: .continuous))

                Text("Use your phone camera to open the Microsoft sign-in page.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }

            VStack(alignment: .leading, spacing: 28) {
                Text("Sign in to Xbox")
                    .font(.system(size: 58, weight: .bold))

                VStack(alignment: .leading, spacing: 10) {
                    Text("If the QR code does not open, visit")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(prompt.verificationURI)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("Enter this code")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(prompt.userCode)
                        .font(.system(size: 72, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 28)
                        .padding(.vertical, 18)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }

                HStack(spacing: 18) {
                    ProgressView()
                        .scaleEffect(1.35)
                    Text("Waiting for authorization")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                Button("Cancel") {
                    cancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .frame(width: 760, alignment: .leading)
        }
        .padding(.horizontal, 96)
    }
}

private struct QRCodeImage: View {
    private static let context = CIContext()

    let text: String

    var body: some View {
        if let image = makeQRCode(from: text) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.black)
                .padding(80)
        }
    }

    private func makeQRCode(from text: String) -> CGImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 14, y: 14))
        return Self.context.createCGImage(scaled, from: scaled.extent)
    }
}
