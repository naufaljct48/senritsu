# Getting started

Builds are published on the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) page.

## Install on iPhone

No Mac needed.

1. Download `Senritsu-vX.Y.Z-unsigned.ipa` from the [latest release](https://github.com/naufaljct48/senritsu/releases/latest).
2. Install it with [Sideloadly](https://sideloadly.io) or [SideStore](https://sidestore.io).

How long a sideloaded install stays valid, and how to refresh it, depends on the tool and the Apple ID you sign with. Check your sideloading tool's docs.

Every push to `main` also builds an IPA as an [Actions artifact](https://github.com/naufaljct48/senritsu/actions/workflows/build_ios.yml), if you want something newer than the last release. Downloading it needs a signed-in GitHub account, and it is kept for 30 days.

## Install on Android

Download `Senritsu-vX.Y.Z.apk` from the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) and install it. Later releases install over it as updates.

A new release exists before its files do. The builds take about 15 minutes, so if the APK is missing, check again a little later.

If you run an APK you built yourself, uninstall it once before installing a release APK. The signing keys differ, so Android refuses the update.

## Windows

A Windows target is in the repository. It is experimental and not tested regularly, and releases don't include a Windows build.

## First steps

### Search

Search YouTube Music and Spotify together, or paste a Spotify track or playlist link.

### Sign in

Sign in to either service inside the app, in **Settings → Accounts**, to sync playlists and liked songs.

- **YouTube Music** works without an account.
- **Spotify** search and sync need a Spotify sign-in.

Spotify tracks play from YouTube audio. Each one is matched by ISRC, then by title, artist and duration. If a match is wrong, you can [pick a different one](./troubleshooting#a-spotify-track-plays-the-wrong-song).

### Offline downloads

Download tracks, albums or whole playlists. They show up in the **Downloaded Songs** list in Library.

Downloads are kept apart from the stream cache and are never cleared automatically. Tracks you play also stay in a size-capped stream cache, so replays cost no data. See [Storage](./troubleshooting#storage) for both.

### Lyrics

Lyrics are time-synced and come from [LRCLIB](https://lrclib.net). Tap a line to seek to it. Lyrics are saved per track and show without a connection.

Romanization for Japanese, Korean and Chinese titles and lyrics is done on the device. Turn it on or off in **Settings → Playback → Romanize Titles & Lyrics**.

## Updates

The app checks GitHub Releases once per launch. When a newer release has a build for your platform, it shows **Update available** with three choices:

- **Update** opens the APK download on Android, and the release page on other platforms.
- **Later** asks again next launch.
- **Skip this version** stops the launch check from showing that version again.

To check at any time, go to **Settings → More → Check for updates**. The version you have is shown under it.
