# Verification record

Local release checks:

```text
flutter analyze
flutter test
flutter build apk --debug
./gradlew app:dependencies
```

Inspect for `com.google.android.gms`, Firebase, proprietary location SDKs, and VPN-app integration. Expected WG artifact: `com.wireguard.android:tunnel:1.0.20230706`.

Real-Core/AOSP integration is separate from compilation. On an AOSP image without Google APIs, record sideload/launch, enrollment, signed provisioning, WG handshake/overlay traffic, Ed25519 auth/chat, one-shot location, acknowledged transition, fail-closed tunnel loss, and reconnect without enrollment.

Physical GPS accuracy and background/doze delivery remain outstanding. v0.1 uses foreground `LocationManager` observations and does not claim guaranteed background delivery.
