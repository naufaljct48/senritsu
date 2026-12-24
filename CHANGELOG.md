# Changelog

## [0.1.5](https://github.com/naufaljct48/senritsu/compare/v0.1.4...v0.1.5) (2026-12-24)


### Bug Fixes

* ask the YouTube Music web player when an address stays refused ([aecb566](https://github.com/naufaljct48/senritsu/commit/aecb56652d61a12ccc96032ada0f8d964ff65264))
* keep playing when YouTube refuses a visitor id or the network address ([5cef2b1](https://github.com/naufaljct48/senritsu/commit/5cef2b1e14d0b0f9985fd6c56bd67c2b82332db9))

## [0.1.4](https://github.com/naufaljct48/senritsu/compare/v0.1.3...v0.1.4) (2026-12-21)


### Bug Fixes

* keep serving a growing download when it finishes mid-response ([38a104a](https://github.com/naufaljct48/senritsu/commit/38a104a37341cd8927b0d708965f19be813c6b12))
* verify full audio streams and keep playback state in sync ([cb79d3a](https://github.com/naufaljct48/senritsu/commit/cb79d3a61b978f9988b7fde913b21655bee0eabb))

## [0.1.3](https://github.com/naufaljct48/senritsu/compare/v0.1.2...v0.1.3) (2026-12-14)


### Bug Fixes

* prevent startup freezes on unrecognized kanji and recover offline sessions ([f3d16ed](https://github.com/naufaljct48/senritsu/commit/f3d16edf7b955589a6d3fdd5703efa883dd102e6))

## [0.1.2](https://github.com/naufaljct48/senritsu/compare/v0.1.1...v0.1.2) (2026-12-11)


### Bug Fixes

* build the Android release with Java 21 so the APK is published ([17e3190](https://github.com/naufaljct48/senritsu/commit/17e31909e304dc6846bb9fd4065893c0b61e6341))
* match lyrics by title, artist and duration instead of the first search hit ([7441a9b](https://github.com/naufaljct48/senritsu/commit/7441a9b1bcb77df4c90cecc8c8ba139265c33a9f))
* prefer synced lyrics and fall back to YouTube Music's own lyrics ([ec9929e](https://github.com/naufaljct48/senritsu/commit/ec9929e48060f2d1e030e8563f89dfe5275d5571))

## [0.1.1](https://github.com/naufaljct48/senritsu/compare/v0.1.0...v0.1.1) (2026-12-11)


### Bug Fixes

* upgrade to Flutter 3.50.3 and update dependencies ([4bd4155](https://github.com/naufaljct48/senritsu/commit/4bd41551ef8b19c61bf2aaf686ce3ac91902da59))

## 0.1.0 (2026-12-11)


### Features

* resume playback session, diagnostic log, lock-screen duration sync ([e6492fc](https://github.com/naufaljct48/senritsu/commit/e6492fc87867a04d78157d49f6a953cac30eb3ce))
* Senritsu v0.1.0 initial release ([1515f0b](https://github.com/naufaljct48/senritsu/commit/1515f0b44e6367dd955031f4c9af234f6b513fc5))
* start YT Music radio queue for single-track picks and dedupe variants ([a19e78f](https://github.com/naufaljct48/senritsu/commit/a19e78f0670b5cf56438903fa2200651446b673d))
* tell the user when a newer release is available ([b2d0c5b](https://github.com/naufaljct48/senritsu/commit/b2d0c5ba8065375bf436195a778c754871badc9c))
* **ui:** redesign mobile screens with flush iOS tab bar and inset-grouped settings ([a9e4d77](https://github.com/naufaljct48/senritsu/commit/a9e4d778d6d7a61bbe0b656ae424de0f716388bd))
* **v0.1.1:** 100% offline JP/KR/CN romanization for titles & synced lyrics ([2228358](https://github.com/naufaljct48/senritsu/commit/2228358719f96835e2bcd25f3214653507642cd9))
* **v0.1.2:** in-app Google (YT Music) & Spotify WebView login + personal feed/playlist sync ([e080197](https://github.com/naufaljct48/senritsu/commit/e0801976624111c7645ac1eceea5f77c3f6b9970))
* **v0.1.3:** swipe-up drag-to-reorder queue + compact Settings typography ([046528d](https://github.com/naufaljct48/senritsu/commit/046528dba0a789fcd273013aae74779a2f1c5775))
* **v0.1.7:** Spotify Pathfinder v2 search, 8x perf/battery overhaul, Matcha theme, thesvg icons & drag-reorder playlists ([ed12008](https://github.com/naufaljct48/senritsu/commit/ed12008c4ad9331fa62902697bd4d1aa0525fe30))
* **v0.1.8:** audio-only streaming, Data Saver, lock-screen battery fixes, offline Spotify playback, English UI ([7da3407](https://github.com/naufaljct48/senritsu/commit/7da3407317d968660b09f6d1a2f4332aa06ce572))
* **v0.1.9:** Downloaded Songs list and offline lyrics ([7c4a83d](https://github.com/naufaljct48/senritsu/commit/7c4a83dc816b60fc9c53f313153703bf7c428096))


### Bug Fixes

* keep the auto-queue radio seeded from the track it started from ([4f181d8](https://github.com/naufaljct48/senritsu/commit/4f181d89af362ef5cf2883282089df742b549d18))
* polish radio refill guards, trim old history, and await library hydration on Home ([b57f044](https://github.com/naufaljct48/senritsu/commit/b57f044fc4500cd2ca035c6b4a81c9c766d9ba76))
* **v0.1.4:** eliminate 1-minute cutoff, Error decoding audio, and 12s play delay ([e70125a](https://github.com/naufaljct48/senritsu/commit/e70125a2abc10bdb0b51dbe2aab67fd9ccda1c01))
* **v0.1.5:** Spotify WebView Bearer token capture + clean Switch Account/Logout cookie clear ([c9eddf8](https://github.com/naufaljct48/senritsu/commit/c9eddf8f18e229feacebf752bfabca808ed47fe2))
* **v0.1.6:** headless Spotify sp_dc token minter, persistent MiniPlayer on sub-screens, seamless edge-to-edge status bar ([34c4cba](https://github.com/naufaljct48/senritsu/commit/34c4cbab8673684c0bf96e562f41757714022337))
* **v0.1.8:** resolve audio-only streams through the VISIONOS client ([664ce52](https://github.com/naufaljct48/senritsu/commit/664ce5231244bc8e933f0e8451d821988773e3ca))
