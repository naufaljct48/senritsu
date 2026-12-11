# Contributing to Senritsu

Thanks for helping. Senritsu is maintained by one person in their spare time, so small, focused changes get reviewed fastest.

## Before you start

Open an issue first for anything bigger than a small fix, so we can agree on the approach before you write the code.

Welcome:

- Bug fixes.
- Playback and lyrics reliability (stream resolution, matching, caching, LRCLIB lookups).
- UI polish.
- Platform fixes for Android and iOS.

Will be declined:

- Anything that needs a server, backend or accounts run by the project. Senritsu has no server and stays that way.
- Ads, tracking or analytics.
- Bundled API keys, tokens or other credentials.
- Features to download or share audio beyond what the app already does. Today downloads are kept inside the app for personal offline playback; exporting, sharing or redistributing audio files is out of scope.

## Setup

You need Flutter 3.41.5 (stable), the version CI uses. Newer Flutter releases deprecate APIs this code still uses and need a newer Gradle.

```sh
flutter pub get
flutter run
```

Building an APK, the iOS build and the stream probe are described in the [README](README.md#build-from-source).

## Checks

CI runs these on every pull request. Run them locally first:

```sh
flutter analyze
flutter test
```

## Code conventions

- Follow the existing layout: shared state and controllers in `lib/state/`, services that talk to YouTube, Spotify, LRCLIB or the local proxy in `lib/data/services/`, models in `lib/data/models/`, persistence in `lib/data/storage/`, and screens in `lib/features/<name>/`.
- Pure logic (parsing, matching, queue rules, cache decisions) gets a unit test in `test/`.
- No new dependencies in `pubspec.yaml` unless it was agreed in the issue.
- Lints come from `analysis_options.yaml` (`flutter_lints`). Do not disable rules to make a change pass.
- Keep diffs small and focused. No drive-by reformatting or refactors of code you are not changing.
- Never log cookies, tokens or full stream URLs. Use the helpers in `lib/core/app_log.dart`: `sanitizeLogError` for errors and `describeStreamUrl` for stream URLs.

## Commits and pull requests

- The pull request title must be a [Conventional Commit](https://www.conventionalcommits.org/): `feat: ...`, `fix: ...`, `docs: ...`, with an optional scope such as `feat(ui): ...`. A bot checks this.
- Pull requests are squash-merged, and the release notes and version bump are generated from the titles: `feat` makes a new feature release, `fix` a patch release. Pick the type that describes the change for users.
- Do not change `version:` in `pubspec.yaml` or `appVersion` in `lib/core/constants/app_constants.dart`. A release bot does that.
- One logical change per pull request.
- Say how you tested it: device, OS version, and which source (YouTube Music, Spotify) you tried.
- For UI changes, include before and after screenshots.

## Reporting bugs

Use the bug report form when you open an issue. Attach the diagnostic log: in the app, go to Settings, then More, then Diagnostic Log, and tap Copy. The log stays on the device and the app strips cookies, tokens and URL query strings from it, but skim it before you post it.

For security problems, do not open an issue. See [SECURITY.md](SECURITY.md).

## Code of conduct

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

Contributions are accepted under the project's [MIT License](LICENSE).
