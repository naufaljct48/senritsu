# Senritsu (旋律) — Blueprint & Product Spec

> Pure-client Flutter music player for **iOS (iPhone 12 via Sideloadly / SideStore)**, **Windows**, and **Android**.  
> Unifies **YouTube Music** & **Spotify** metadata/playlists into one calm, Studio Ghibli × Lo-fi inspired player with fluid animations and reliable iOS background playback.

---

## 1. Core Architecture (Pure Client — ala Spotube)

- **Audio Engine:** `media_kit` + `media_kit_libs_audio` (`libmpv` audio-only — supports `.opus`/`.webm`, `.m4a`, gapless playback, EQ, lightweight `.ipa`).
- **iOS Background Playback (Priority #1):**
  - `audio_service` (`BaseAudioHandler`) + `audio_session` (`AVAudioSessionCategory.playback`).
  - `ios/Runner/Info.plist`: `UIBackgroundModes` → `audio`, plus `NSPhotoLibraryUsageDescription` (for custom background picker).
  - **Pre-resolve Next Track:** Automatically resolves the next queued track's audio stream URL from half of the song, repeated while it cannot be found, so track transitions stay gapless when the iPhone screen is locked (prevents iOS background suspension).
  - Lock Screen / Control Center Now Playing artwork, seek bar, AirPods tap controls, auto-pause on headphone disconnect or phone call.
- **Audio Stream Fallback Chain (Anti-Broken Pure Client):**
  1. InnerTube `/player` (`VISIONOS` client context over IPv6-first / IPv4 routes, renewing connections on turned-away addresses, rotating anonymous visitor ids on cut-off streams, saving the working id, bounded by a 15-second lookup limit)
  2. InnerTube `WEB_REMIX` progressive `itag` 18 via on-device JavaScriptCore (`assets/js/ejs/` solver, iOS/macOS, opt-in only when Video Fallback is turned on in Settings; runs alongside `VISIONOS`)
  3. `youtube_explode_dart` ANDROID fallback (opt-in only when Video Fallback is turned on, and only on platforms without the web player)
  4. User-configured Piped instances (empty by default; editable in Settings without rebuilding `.ipa`)
- **Metadata & Search (YT Music + Spotify Unified):**
  - **YT Music:** InnerTube API (`music.youtube.com/youtubei/v1/search`, `/browse`, `/next`) + `youtube_explode_dart`.
  - **Spotify:** Web Player `sp_dc` cookie exchange (for personal playlists, liked songs, catalog search, ISRC) + public Spotify track/playlist URL paste support.
  - **Track Matcher:** Matches Spotify tracks to YouTube Music studio audio via `ISRC` → scored `title + artist + duration` (filtering out MV/live/remix mismatches).
- **Synced Lyrics:**
  - Primary: **LRCLIB** (`lrclib.net/api/get`, `.lrc` timestamps, free, no API key).
  - Fallback: YT Music / Spotify lyrics.

---

## 2. Visual & Design System ("Japanese Vinyl Café × Ghibli × Lo-fi")

### Theme Modes
1. **Light Mode — *Komorebi* (木漏れ日 / Ghibli Afternoon):**
   - Base: Warm Washi Paper `#F6F1E7`
   - Surface: Soft Cream `#EFE9DC` / Frosted Warm Glass
   - Accents: Totoro Sage `#6D8B74`, Sunset Terracotta `#D07A61`, Ghibli Sky `#7DA2B8`
   - Ink Text: Warm Charcoal `#2A2825`
2. **Dark Mode — *Yoru Lo-fi* (夜 / Midnight Study Room):**
   - Base: Deep Twilight Indigo `#141620`
   - Surface: Warm Slate `#1D202E` / Frosted Dusk Glass
   - Accents: Lantern Amber `#E5A97C`, Soft Matcha `#85AD94`, Twilight Lavender `#939ED6`
   - Ink Text: Warm Cream `#EFE9DD`
3. **Custom Background Modes (in Settings):**
   - **Dynamic Album Fluid Mesh** (`shaders/fluid_mesh.frag` — watercolor-softened palette extracted from album cover art, 60fps on Impeller)
   - **Built-in Ghibli / Lo-fi Mood Presets** (*Matcha Rain*, *Sunset Tram*, *Midnight Study*)
   - **Custom Photo from iPhone Gallery** (`image_picker`) with adjustable **Blur** & **Dim** sliders so text and lyrics always remain legible.

### Typography (`google_fonts`) & Icons (`reicons`)
- **Display / Headers / Japanese Accents (`旋律`):** `Zen Maru Gothic`
- **UI Body / Track Titles:** `Plus Jakarta Sans`
- **Timestamps / Duration / Bitrate Badges:** `JetBrains Mono` (tabular numerals)
- **Icons:** `reicons` (`reicon.dev` — Outline + Filled weights)

### Motion & Micro-interactions
- Floating frosted-glass bottom navigation pill + draggable mini-player.
- Smooth `Hero` cover-art transition from Mini-Player → Full-Screen Player.
- Cover art gentle breathing & soft ambient shadow glow tied to Play/Pause state.
- Apple Music-style synced lyrics: spring-physics auto-scroll, scaled & glowing active line, softly blurred inactive lines, tap-to-seek, free user scroll without fighting the user.
- Subtle iOS haptic feedback (`HapticFeedback.lightImpact` / `selectionClick`).

---

## 3. Feature Roadmap

### MVP v1 (First Sideloadable Release — Implemented!)
- [x] Theme engine: **Komorebi (Light)**, **Yoru Lo-fi (Dark)**, **System**, + **Custom Background** (Fluid Mesh / Presets / Gallery Photo + Blur & Dim sliders)
- [x] Typography setup (`Shippori Mincho` + `Plus Jakarta Sans` + `JetBrains Mono`)
- [x] **Unified Search** (YT Music songs + Spotify search/URL paste with source filter chips)
- [x] **Full Playback & Queue Engine** (`media_kit` + `audio_service` + `audio_session` + **Pre-resolve Next Track** for seamless iOS background playback)
- [x] **Draggable Mini-Player & Full-Screen Player** (fluid shader from album colors, seek bar, shuffle, repeat, queue sheet, sleep timer, manual match switcher)
- [x] **Synced Karaoke Lyrics View** (LRCLIB, spring auto-scroll, tap-to-seek, blur inactive lines)
- [x] **Favorites (Liked Songs)**, **Custom Local Playlists** (mix YT Music & Spotify freely), & **Recently Played** (Home)
- [x] **Settings Screen** (Theme & Background studio, Spotify `sp_dc` token input, editable Piped fallback instances, YT Music Auto-Queue toggle)

### v1.1 (Follow-up Upgrades)
- [ ] Spotify WebView login helper to auto-grab `sp_dc` & 1-click import full Spotify playlists
- [ ] Offline Download / Local audio cache to iPhone storage
- [ ] YT Music Smart Auto-Queue / Radio ("Up Next")
- [ ] Manual YouTube Audio Match Switcher for Spotify tracks
- [ ] `libmpv` Equalizer presets & volume normalization

---

## 4. iOS `.ipa` Build (No Mac Needed)

- GitHub Actions: `.github/workflows/build_ios.yml` (`macos-latest` → `Senritsu-unsigned.ipa`)
- Install to iPhone 12 via **Sideloadly** or **SideStore**.
