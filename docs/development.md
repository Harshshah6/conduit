# Development & Build Guide

## 1. Local Environment Summary
Verified on host:
- macOS `26.7.3` (`x86_64` Intel)
- Swift `6.3.2` / Xcode `26.5`
- OpenJDK `25.0.4.1` (Android Studio JBR)
- Android SDK `platforms/android-37.0`, `build-tools/36.0.0`, `platform-tools/adb`

## 2. Architecture Conventions
1. **Protocol First:** Any message change starts in `protocol/specification/protocol-v1.md` and `protocol/schemas/`, followed by matching Swift (`macos/Core/Protocol`) and Kotlin (`android/core/protocol`) codecs and parity tests.
2. **No Fake State:** Never hardcode dummy devices, fake battery levels, or mocked connection badges in non-test UI targets. Use explicit `Disconnected` / `Empty` states.
3. **macOS 12 Compatibility:** Avoid macOS 13+/14+ APIs without `#available` guards and working macOS 12 fallbacks. Always test Universal 2 builds (`ARCHS="x86_64 arm64"`).
4. **Android Flavor Discipline:** Keep Play-restricted permissions (`MANAGE_EXTERNAL_STORAGE`, `READ_SMS`/`SEND_SMS` without default role) isolated to the `direct` product flavor manifest so the `play` flavor remains 100% Play Store compliant.

## 3. Planned Build & Test Commands (Populated in Phase 1)
- **macOS Tests:** `swift test` / `xcodebuild test -scheme Conduit -destination 'platform=macOS,arch=x86_64'`
- **macOS Universal 2 Build:** `xcodebuild build -scheme Conduit -configuration Release ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO`
- **Android Tests:** `./gradlew testPlayDebugUnitTest`
- **Android APK Build:** `./gradlew assembleDirectDebug assemblePlayDebug`
