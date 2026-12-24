# Troubleshooting

## Playback won't start

Senritsu asks YouTube for an audio-only stream (rotating anonymous visitor ids if refused) and only uses a stream that can be read to the end. YouTube changes its clients from time to time, and that can break playback until the app catches up.

- Update to the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) first. Fixes for this usually ship there.
- **Settings → Playback → Video Fallback** lets the app use the video file when audio-only fails. On iOS and macOS it uses the on-device web player (which helps when YouTube refuses the network's address); on other platforms it uses the ANDROID fallback instead. Measured on nine songs, the video file uses about 0.5 to 1.4 MB per minute, and music videos with moving pictures use more.
- **Settings → More → Advanced** lets you add Piped fallback instances (empty by default).

If it still won't play, [report a bug](#report-a-bug) with the diagnostic log.

## A Spotify track plays the wrong song

Spotify tracks play from YouTube audio, matched by ISRC, then by title, artist and duration. When the match is wrong:

1. Open the full player.
2. Tap **Match**.
3. In **Change Audio Source**, pick the YouTube version that fits best. Your choice is saved.

## Lyrics are missing

Lyrics come from [LRCLIB](https://lrclib.net). If the player says **No lyrics available for this track**, LRCLIB has no lyrics for it.

## Data usage

Streaming is audio-only. The video file is never downloaded unless you turn on **Video Fallback**.

**Settings → Playback → Data Saver** switches to a lower bitrate, about 0.4 MB per minute:

- **Off**: normal bitrate.
- **Cellular**: lower bitrate on mobile data only.
- **Always**: lower bitrate everywhere.

Played tracks stay in the stream cache, so replays cost no data. Downloaded tracks play without a connection.

## Storage

Two things take space, and both are in **Settings → Storage**:

- **Stream Cache** holds tracks you have played. Pick a cap of 250 MB, 500 MB, 1 GB or 2 GB. **Clear** empties it and keeps your offline downloads.
- **Offline Downloads** are never cleared automatically. **Clear** deletes all of them, after asking.

## Report a bug

1. In the app, go to **Settings → More → Diagnostic Log** and tap **Copy**.
2. [Open a bug report](https://github.com/naufaljct48/senritsu/issues/new/choose) on GitHub and paste the log.
3. Include the app version (shown under **Check for updates**), your platform, device and OS version, and which source you used (YouTube Music, Spotify).

The log stays on the device until you copy it. The app strips cookies, tokens and URL query strings from it, but skim it before you post it.

## Security issues

Don't open a public issue for a security problem. Follow [SECURITY.md](https://github.com/naufaljct48/senritsu/blob/main/SECURITY.md) and report it privately through the [new advisory form](https://github.com/naufaljct48/senritsu/security/advisories/new).
