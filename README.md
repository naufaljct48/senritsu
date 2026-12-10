<p align="center">
  <img src="docs/icon.png" width="96" alt="Senritsu app icon">
</p>

<h1 align="center">Senritsu 旋律</h1>

<p align="center">
  A music player for YouTube Music and Spotify libraries, with synced lyrics,<br>
  offline playback and audio-only streaming. Built with Flutter.
</p>

<p align="center">
  <img src="docs/screenshots/player.png" width="19%" alt="Now playing screen">
  <img src="docs/screenshots/lyrics.png" width="19%" alt="Synced lyrics with romanization">
  <img src="docs/screenshots/immersive.png" width="19%" alt="Immersive cover mode">
  <img src="docs/screenshots/search.png" width="19%" alt="Search across YT Music and Spotify">
  <img src="docs/screenshots/artist.png" width="19%" alt="Artist page">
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

### iPhone (sideload, no Mac needed)

1. Open [Actions → Build iOS Unsigned IPA](../../actions/workflows/build_ios.yml) and pick the latest successful run.
2. Download the `Senritsu-iOS-Unsigned-IPA` artifact and unzip it.
3. Install `Senritsu-unsigned.ipa` with [Sideloadly](https://sideloadly.io) or [SideStore](https://sidestore.io).

Every push to `main` produces a new build. Artifacts need a signed-in GitHub account and are kept for 30 days; fork the repo to build your own.

### Android

```sh
flutter build apk --release
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`.

### Windows

A Windows target is in the repo. It is experimental and not tested regularly.

## Build from source

Requires the Flutter stable channel (Dart 3.11 or newer).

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

## How it works

Senritsu has no server of its own. Everything runs on the device.

- **Audio engine:** [`media_kit`](https://pub.dev/packages/media_kit) (libmpv), with [`audio_service`](https://pub.dev/packages/audio_service) and `audio_session` for background audio and system controls.
- **Finding a stream:** the app asks YouTube for an audio-only stream and tries, in order, the InnerTube `VISIONOS` client, `youtube_explode_dart`, InnerTube iOS with a PO Token, and the Piped instances listed in Settings. A stream is used only if it can be read to the end.
- **Local proxy:** audio is downloaded once into a cache file and served to the player from `127.0.0.1`. That file is what makes seeking instant and replays free.
- **Spotify:** metadata, playlists and search come from the Spotify web player session. No audio is taken from Spotify.
- **Visuals:** a GLSL fragment shader (`shaders/fluid_mesh.frag`) on Flutter's Impeller renderer.

YouTube changes its clients from time to time. When playback stops working, the client definitions in `lib/data/services/stream_selection.dart` are the first place to look.

## Notice

Senritsu is an unofficial, personal project. It is not affiliated with, endorsed by, or supported by Google, YouTube or Spotify. It hosts no content: audio, artwork and metadata come straight from those services to your device. Using it may be against their terms of service, and that is your responsibility.

## License

The code is released under the [MIT License](LICENSE).

The Japanese readings file `assets/dict/ja_readings.tsv.gz` is not covered by it: that data is derived from JMdict and KANJIDIC2 and stays under the EDRDG licence linked below.

## Credits

- [LRCLIB](https://lrclib.net) for synced lyrics.
- [media_kit](https://github.com/media-kit/media-kit), [audio_service](https://github.com/ryanheise/audio_service) and [youtube_explode_dart](https://github.com/Hexer10/youtube_explode_dart).
- [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [Musify](https://github.com/gokadzev/Musify), whose work on YouTube client handling informed the stream resolver.
- Japanese readings in `assets/dict/ja_readings.tsv.gz` are derived from [JMdict](https://www.edrdg.org/jmdict/j_jmdict.html) and [KANJIDIC2](https://www.edrdg.org/wiki/index.php/KANJIDIC_Project), property of the [Electronic Dictionary Research and Development Group](https://www.edrdg.org) and used under its [licence](https://www.edrdg.org/edrdg/licence.html).
