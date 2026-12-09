# Senritsu (旋律)

Pure-client Flutter music player unifying **YouTube Music** & **Spotify** metadata/playlists, backed by **`media_kit` (libmpv)**, synced **LRCLIB** lyrics, and GPU-accelerated GLSL fluid mesh animations.

## Architecture

- **Audio Engine:** `media_kit` + `media_kit_libs_audio` bridged with `audio_service` & `audio_session` (iOS Lock Screen, Control Center, AirPods, background audio).
- **Audio Stream Fallback Chain:** InnerTube (`ANDROID_VR`) → `youtube_explode_dart` → configurable Piped instances.
- **Spotify Integration:** Pure-client `sp_dc` cookie exchange + ISRC & duration track matching to YouTube Music.
- **Synced Lyrics:** `LRCLIB` (`.lrc` timestamp parser).
- **Visuals:** Custom GLSL shader (`shaders/fluid_mesh.frag`) running on Flutter Impeller.

## Build Unsigned `.ipa` for Sideloadly (No Mac Required)

1. Push this repo to GitHub (private or public).
2. Run **Actions → Build iOS Unsigned IPA (Sideloadly)** (or connect the repo to **Codemagic** — `codemagic.yaml` is already configured).
3. Download `Senritsu-unsigned.ipa` and install onto your iPhone via **Sideloadly** or **SideStore**.
