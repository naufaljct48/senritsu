<p align="center">
  <img src="docs/icon.png" width="96" alt="Senritsu app icon">
</p>

<h1 align="center">Senritsu 旋律</h1>

<p align="center">
  A music player for YouTube Music and Spotify libraries, with synced lyrics,<br>
  offline playback and audio-only streaming. Built with Flutter.
</p>

<p align="center">
  <a href="https://naufaljct48.github.io/senritsu/">Website</a>
</p>

<p align="center">
  <img src="docs/screenshots/preview.png" width="100%" alt="Senritsu screenshots: now playing, synced lyrics with romanization, immersive cover mode, search, and an artist page">
</p>

## What it does

**One library for two services**

- Search YouTube Music and Spotify together, or paste a Spotify track or playlist link.
- Sign in to either service inside the app to sync playlists and liked songs. YouTube Music works without an account; Spotify search and sync need a Spotify sign-in.
- Spotify tracks play from YouTube audio: each one is matched by ISRC, then by title, artist and duration, and you can pick a different match by hand.

**Playback**

- Audio-only streaming. The video file is never downloaded unless you turn on Video Fallback in Settings.
- Data Saver (Off / Cellular / Always) switches to a lower bitrate, about 0.4 MB per minute.
- Background playback with lock screen and Control Center controls.
- Queue with drag to reorder, shuffle, repeat, sleep timer, and an auto-queue radio when the queue runs out.

**Offline**

- Download tracks, albums or whole playlists. Downloads are kept apart from the stream cache and are never cleared automatically.
- A Downloaded Songs list in Library.
- Played tracks stay in a size-capped stream cache (250 MB to 2 GB), so replays cost no data.
- Lyrics are saved per track and show without a connection.

**Lyrics**

- Time-synced lyrics from [LRCLIB](https://lrclib.net), with tap to seek.
- Romanization for Japanese, Korean and Chinese titles and lyrics, done on the device.

**Look**

- Light (Komorebi) and dark (Yoru) themes, colour palettes, and a background that takes its colours from the album cover.
- Preset backgrounds, or your own photo with blur and dim controls.

## Install

Builds are published on the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) page. The app tells you when a newer release exists.

### iPhone (sideload, no Mac needed)

1. Download `Senritsu-vX.Y.Z-unsigned.ipa` from the [latest release](https://github.com/naufaljct48/senritsu/releases/latest).
2. Install it with [Sideloadly](https://sideloadly.io) or [SideStore](https://sidestore.io).

Every push to `main` also builds an IPA as an [Actions artifact](../../actions/workflows/build_ios.yml) (signed-in GitHub account needed, kept for 30 days) if you want something newer than the last release.

### Android

Download `Senritsu-vX.Y.Z.apk` from the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) and install it. Later releases install over it as updates.

If you run an APK you built yourself, uninstall it once before installing a release APK: the signing keys differ, so Android refuses the update.

To build it yourself:

```sh
flutter build apk --release
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`. Without `android/key.properties` it is signed with your local debug key.

### Windows

A Windows target is in the repo. It is experimental and not tested regularly.

## Build from source

Requires the Flutter stable channel (Dart 3.14 or newer).

```sh
flutter pub get
flutter analyze
flutter test
flutter run
```

One more check is worth running before a release. It asks YouTube for six tracks and confirms that full-length audio-only streams still come back:

```sh
dart run tool/probe_streams.dart --visionos-only
```

### iOS builds from the terminal

With the [`gh` CLI](https://cli.github.com), in PowerShell:

```powershell
# start a build without a new commit
gh workflow run build_ios.yml -f runner=macos-15-intel

# watch the latest run, then download its .ipa into build\ipa\
$runId = gh run list --limit 1 --json databaseId --jq '.[0].databaseId'
gh run watch $runId --exit-status
gh run download $runId -D build\ipa\_tmp
$ipa = Get-ChildItem build\ipa\_tmp -Recurse -Filter *.ipa | Select-Object -First 1
Copy-Item -Force $ipa.FullName build\ipa\Senritsu-latest-unsigned.ipa
Remove-Item -Recurse -Force build\ipa\_tmp
```

If a run fails: `gh run view $runId --log-failed`.

## Releasing

Releases are cut by [release-please](https://github.com/googleapis/release-please). Don't bump versions or push tags by hand.

1. Land changes on `main` with [Conventional Commit](https://www.conventionalcommits.org) messages. `fix:` bumps the patch version, `feat:` bumps the minor version, and a breaking change (`feat!:`) also bumps the minor version while the app is below 1.0. `docs:`, `chore:`, `ci:` and the like don't trigger a release.
2. On every push to `main`, the [Release workflow](.github/workflows/release.yml) opens or updates one release PR. It bumps `version:` in `pubspec.yaml` (including the `+N` build number, which becomes the Android versionCode), `appVersion` in `lib/core/constants/app_constants.dart`, and `CHANGELOG.md`.
3. Merge the release PR to ship. release-please tags `vX.Y.Z` and publishes the GitHub Release, then the same workflow run builds the signed APK and the unsigned IPA from that tag and attaches them.

The release exists before its files do: builds take about 15 minutes, and until they finish the release has no APK or IPA attached.

One-time repository setting: Settings → Actions → General → Workflow permissions → enable "Allow GitHub Actions to create and approve pull requests". Without it release-please cannot open the release PR. PRs opened by GitHub Actions don't start other workflows, so PR checks don't run on the release PR by themselves; if branch protection requires them, close and reopen the PR to start them.

The APK needs four repository secrets: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. Without them the release ships the IPA only.

- The keystore must stay the same forever. A release signed with a different key cannot update existing Android installs.
- Anyone running a locally built (debug-signed) APK has to uninstall it once before installing the first release-signed APK.

Create a keystore, then base64 it for the secret (Windows PowerShell):

```powershell
keytool -genkey -v -keystore release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias senritsu
[Convert]::ToBase64String([IO.File]::ReadAllBytes("release.jks"))
```

Keep `release.jks` and its passwords somewhere safe outside the repo.

## How it works

Senritsu has no server of its own. Everything runs on the device.

- **Audio engine:** [`media_kit`](https://pub.dev/packages/media_kit) (libmpv), with [`audio_service`](https://pub.dev/packages/audio_service) and `audio_session` for background audio and system controls.
- **Finding a stream:** the app asks YouTube for an audio-only stream via the InnerTube `VISIONOS` client, preferring IPv6 over IPv4, renewing connections when an address is turned away, and rotating anonymous visitor ids when a stream is cut off (keeping the last working id) within a 15-second limit. When Video Fallback is enabled in Settings, iOS and macOS also ask YouTube Music's `WEB_REMIX` client for a progressive `itag` 18 file (solving its player script on-device with JavaScriptCore), while platforms without the web player fall back to `youtube_explode_dart` ANDROID, followed by any Piped instances the user adds in Settings. A stream is used only if it can be read to the end.
- **Local proxy:** audio is downloaded once into a cache file and served to the player from `127.0.0.1`. That file is what makes seeking instant and replays free.
- **Spotify:** metadata, playlists and search come from the Spotify web player session. No audio is taken from Spotify.
- **Visuals:** a GLSL fragment shader (`shaders/fluid_mesh.frag`) on Flutter's Impeller renderer.

YouTube changes its clients from time to time. When playback stops working, the client definitions in `lib/data/services/stream_selection.dart` are the first place to look. The on-device web player solver files live in `assets/js/ejs/` and are updated by replacing them with the newest `yt-dlp/ejs` release.

## Contributing

Bug fixes and improvements are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request, and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately as described in [SECURITY.md](SECURITY.md).

## Disclaimer

Senritsu is an unofficial, personal project. It is not affiliated with, endorsed by, or supported by Google, YouTube or Spotify. YouTube, YouTube Music and Spotify are trademarks of their respective owners. It hosts no content: audio, artwork and metadata come straight from those services to your device. Using it may be against their terms of service, and that is your responsibility, as is following the law where you live. The app is provided as is, without warranty of any kind, under the MIT License.

## License

The code is released under the [MIT License](LICENSE).

The Japanese readings file `assets/dict/ja_readings.tsv.gz` is not covered by it: that data is derived from JMdict and KANJIDIC2 and stays under the EDRDG licence linked below.

## Credits

- [LRCLIB](https://lrclib.net) for synced lyrics.
- [media_kit](https://github.com/media-kit/media-kit), [audio_service](https://github.com/ryanheise/audio_service) and [youtube_explode_dart](https://github.com/Hexer10/youtube_explode_dart).
- [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [Musify](https://github.com/gokadzev/Musify), whose work on YouTube client handling informed the stream resolver.
- [yt-dlp/ejs](https://github.com/yt-dlp/ejs) (Unlicense; bundles [meriyah](https://github.com/meriyah/meriyah) under ISC and [astring](https://github.com/davidbonnet/astring) under MIT) for solving YouTube player script challenges on-device.
- Japanese readings in `assets/dict/ja_readings.tsv.gz` are derived from [JMdict](https://www.edrdg.org/jmdict/j_jmdict.html) and [KANJIDIC2](https://www.edrdg.org/wiki/index.php/KANJIDIC_Project), property of the [Electronic Dictionary Research and Development Group](https://www.edrdg.org) and used under its [licence](https://www.edrdg.org/edrdg/licence.html).
