# XboxTV

A clean tvOS 26 SwiftUI shell for personal Apple TV experimentation.

## Local Signing

The project references `Config/Signing.xcconfig`, which optionally includes `Config/LocalSigning.xcconfig`.
`LocalSigning.xcconfig` is gitignored and should contain the local Apple Developer team id:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

## Icon Source

The app icon is generated from `Resources/IconSource/XboxLogo.svg`, downloaded from Wikimedia Commons' `File:Xbox Logo.svg` page. Wikimedia marks the image as public domain/simple geometry; Xbox remains a Microsoft trademark.
