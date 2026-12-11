# Deliverable 7 — Intel (`x86_64`) vs. Apple Silicon (`arm64`) Compatibility Matrix

**Primary Target:** Intel Macs (`x86_64`) running macOS 12 Monterey or later  
**Secondary Target:** Apple Silicon Macs (`arm64`) running macOS 12 Monterey or later  
**Distribution Format:** Universal 2 Binary (`x86_64` + `arm64` Mach-O fat slices)

---

## 1. Architecture & Subsystem Comparison

| Subsystem | Intel (`x86_64`) Behavior & Optimization | Apple Silicon (`arm64`) Behavior | Fallback / Guardrails |
|---|---|---|---|
| **Binary Slices & Dependencies** | Native `x86_64` slice; zero Rosetta required. All Swift packages, Sparkle, and ADB helper binaries must contain `x86_64` slice. | Native `arm64` slice. | CI runs `lipo -archs` and `file` verification on every build artifact (`.app`, `.appex`, bundled tools). |
| **macOS Deployment Target** | Minimum **macOS 12.0 Monterey** (supports 2015–2020 Intel MacBooks, iMacs, Mac minis). | Minimum **macOS 12.0 Monterey** (M1+). | Never use macOS 13+ (`NavigationSplitView`, `MenuBarExtra`) or macOS 14+ (`SwiftData`) APIs without `@available` wrappers and macOS 12 implementations (`NSSplitViewController`, `NSStatusItem`, `CoreData`). |
| **Video Decoding (`VideoToolbox`)** | Uses Intel Quick Sync Video (Skylake/Kaby Lake/Coffee Lake/Ice Lake) or Apple T2 hardware H.264 decode. Older Macs without HEVC hardware decode use **H.264 baseline/main/high** as default codec. | Apple Media Engine hardware decode (H.264 & HEVC). | **Default codec = H.264** for universal hardware acceleration on all Intel Macs. If `VTDecompressionSessionCreate` reports hardware decode unavailable (`kVTVideoDecoderUnsupportedDataFormatErr` or software fallback), gracefully drops target FPS from 60 → 30 and downscales to 720p to protect Intel CPU thermals. |
| **Rendering Pipeline** | `AVSampleBufferDisplayLayer` backed by Metal/CoreAnimation; avoids continuous 60 Hz SwiftUI view redraws during static UI. | Same `AVSampleBufferDisplayLayer` zero-copy path. | Automatic `NSProcessInfo.processInfo.thermalState` observer throttles mirroring FPS/resolution if Intel Mac enters `.serious` or `.critical` thermal state. |
| **Virtual Webcam (`CoreMediaIO`)** | Requires **macOS 12.3+**. Note: Some older Intel Macs running 12.0–12.2 lack `CMIOExtension`. | Requires **macOS 12.3+**. | Runtime check `#available(macOS 12.3, *)`: if unavailable or extension disabled, UI offers live in-app preview and clear upgrade/approval guidance rather than crashing. |
| **Cryptography (`CryptoKit`)** | Uses Intel AES-NI / SHA extensions; Ed25519/X25519 & AES-GCM saturate Gigabit+ LAN effortlessly. | ARMv8 Crypto Extensions. | Identical `CryptoKit` API across both architectures. |
| **USB (`IOKit` & ADB)** | Supports Intel USB 3.0 xHCI controllers (`IOUSBHostDevice`); carefully handles Intel T2/MacBook USB-C sleep-wake re-enumeration. | Supports Apple Silicon USB4/Thunderbolt controllers. | Debounced USB attach/detach listener (300 ms) avoids rapid reconnect storms on Intel Mac wake-from-sleep. |
| **Memory & Battery Budget** | Strict idle CPU target `< 1.5%` (measured via `Activity Monitor` / `powermetrics` on Intel); zero polling timers when disconnected; on-demand thumbnail LRU capped at 256 MB disk / 64 MB RAM. | Lower idle power draw via Efficiency cores. | Background Bonjour browser pauses active resolve when Mac sleeps (`NSWorkspace.willSleepNotification`) and resumes cleanly on `didWakeNotification`. |
| **Finder Drag & Drop & Quick Look** | `NSFilePromiseProvider` streams chunked download directly to Finder destination without loading large files into RAM. | Identical AppKit implementation. | Streaming `FileHandle` writes prevent memory spikes on 4 GB+ video transfers on 8 GB Intel MacBooks. |

---

## 2. Intel Verification Hardware Checklist
Every release milestone must pass profiling on a physical `x86_64` Intel Mac (such as our current `x86_64` development machine) verifying:
1. Cold startup time `< 1.5s`.
2. Idle RAM `< 120 MB` and idle CPU `< 1.5%`.
3. 30-minute 1080p30 H.264 screen mirroring session without thermal runaway or frame queue memory leak.
4. Multi-GB file transfer over both Wi-Fi and USB with `SHA-256` verification and sleep/wake recovery.
