# NeonDoll Mobile v0.1

Android-first Flutter Body for NeonDoll. It embeds upstream WireGuard and Android platform location APIs; it requires no GMS, Firebase, Play Services, Google account, Play Store, or external VPN app.

## Build

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Minimum Android API is 24. Sideload `build/app/outputs/flutter-apk/app-debug.apk` with `adb install -r ...` on an AOSP image.

The Ed25519 Body seed and WireGuard private key are separate encrypted-storage records. Enrollment uses its HTTPS bootstrap only for enrollment. WireGuard requires explicit signed UDP provisioning. Doll Link targets only Core's overlay address after tunnel-up; it has no public/LAN fallback. Existing enrollment reconnects and is never silently replaced.

See `docs/protocol-gap.md` and `docs/verification.md`.
