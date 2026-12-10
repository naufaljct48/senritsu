# Senritsu (旋律)

Pure-client Flutter music player unifying **YouTube Music** & **Spotify** metadata/playlists, backed by **`media_kit` (libmpv)**, synced **LRCLIB** lyrics, and GPU-accelerated GLSL fluid mesh animations.

## Architecture

- **Audio Engine:** `media_kit` + `media_kit_libs_audio` bridged with `audio_service` & `audio_session` (iOS Lock Screen, Control Center, AirPods, background audio).
- **Audio Stream Fallback Chain (audio-only):** InnerTube `VISIONOS` → `youtube_explode_dart` (`android`) → InnerTube iOS + PoToken → configurable Piped instances. The muxed video file is used only when **Video Fallback** is turned on in Settings.
- **Spotify Integration:** Pure-client `sp_dc` cookie exchange + ISRC & duration track matching to YouTube Music.
- **Synced Lyrics:** `LRCLIB` (`.lrc` timestamp parser).
- **Visuals:** Custom GLSL shader (`shaders/fluid_mesh.frag`) running on Flutter Impeller.

## Build Unsigned `.ipa` for Sideloadly (No Mac Required)

1. Push this repo to GitHub (private or public).
2. Run **Actions → Build iOS Unsigned IPA (Sideloadly)** (or connect the repo to **Codemagic** — `codemagic.yaml` is already configured).
3. Download `Senritsu-unsigned.ipa` and install onto your iPhone via **Sideloadly** or **SideStore**.

### From the terminal (`gh` CLI, PowerShell)

Every push to `main` starts the build, so a manual trigger is only needed when there is no new commit:

```powershell
gh workflow run build_ios.yml -f runner=macos-15-intel
```

Watch the latest run, then download its `.ipa` to `build\ipa\`:

```powershell
$runId = gh run list --limit 1 --json databaseId --jq '.[0].databaseId'
gh run watch $runId --exit-status
gh run download $runId -D build\ipa\_tmp
$ipa = Get-ChildItem build\ipa\_tmp -Recurse -Filter *.ipa | Select-Object -First 1
Copy-Item -Force $ipa.FullName build\ipa\Senritsu-latest-unsigned.ipa
Remove-Item -Recurse -Force build\ipa\_tmp
```

If the run fails: `gh run view $runId --log-failed`.

### Checks before pushing

```powershell
flutter analyze; flutter test
dart run tool/probe_streams.dart --visionos-only   # YouTube still serves full audio-only streams
```
