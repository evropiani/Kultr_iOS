# Kultr for iOS

<img src="docs/logo.png" alt="Kultr icon" width="112" align="right">

A native iPhone client for [Navidrome](https://www.navidrome.org/) and other
Subsonic-compatible servers, and a player for the music stored on the iPhone
itself. It's the iOS counterpart of the
[Kultr web client](https://github.com/evropiani/Kultr) and of
[Kultr for Android](https://github.com/evropiani/Kultr_Android). It keeps
their behaviour and settings (a settings file exported from one opens in the
others) and runs as a proper iOS music app: background playback, lock-screen
and Control Center controls, AirPlay, and downloads for offline listening.

## Features

- **Your server, or your iPhone.** Sign in to a Navidrome server, or choose
  folders of music on the iPhone, in iCloud Drive or on a drive you plug in,
  with no server and no account. Kultr reads the files' tags and covers (MP3,
  FLAC, AAC/ALAC, WAV, AIFF), builds albums, artists and genres from them and
  picks up new files on its own; favourites, ratings, play counts, playlists
  and InjeKt all work. Switch between them in Settings.

- **A quiet look.** Cream pages and warm black text in light mode, warm
  charcoal in dark, and one orange for whatever you can tap, laid out like
  Apple Music. No gradients: the album cover is the colour. Four app icons
  to choose from in Settings → Appearance.
- **Liquid glass.** The tab bar is the system's own liquid glass bar, with
  the lens that follows your finger, a round search button that grows into
  the search field, and the mini player riding on it. Light
  and dark follow the iPhone's own setting, and **Night mode** turns dark into
  pure black for OLED screens. Every tab keeps its own pages with iOS's
  navigation bar, and Settings is a list of native pages.
- **A welcome on first start** asks where your music is and shows you around.
- **Signing in, one step at a time.** Kultr looks for your server before you
  type a password. Or it shows a code: enter it in a Kultr that is signed in,
  say yes there, and the new one is signed in too.
- **Updates from inside the app.** Kultr tells you about new versions, shows
  what's new, and hands the update to SideStore or AltStore.
- **Library mirror.** The whole library is synced into a local database, so
  browsing and search are instant and work offline. Later syncs fetch only
  what changed. They run when Kultr starts, and in the background whenever
  iOS allows it.
- **Two-deck playback.** Every track plays on one of two players, so Kultr can
  crossfade (with a choice of curves), play gapless albums seamlessly, or cut.
- **InjeKt transitions.** Tracks are analysed on the phone (tempo, beat grid,
  key, energy and intro/outro structure), and transitions are planned from
  that. You get tempo-matched blends that land on the downbeat, a bass swap and
  a filter sweep.
- **Karousel.** Tap shuffle twice: when the queue runs out, music like what
  was playing keeps coming — your server's similar songs, songs by similar
  artists and by the ones you're hearing (with Last.fm set up on Navidrome),
  and your own favourites, which also keep it going offline and for the music
  on your iPhone. With InjeKt on, the songs that mix best come first. Its songs
  show under their own heading in Up next and leave the queue when you turn it
  off.
- **Stations.** Endless mixes from your own library: Warm Up, Night Drive,
  Peak Hour, Deep Focus, Wind Down, Unplayed gems, Favourites and one per
  decade, or your own, by tempo, energy, key, genre, years, tags, rating and
  when the music was added. Turn a glass dial to choose; while one plays,
  turning it mixes into the next.
- **Konnekt.** Send the music to another device that has Kultr open, a
  computer, a phone or a browser, and use the iPhone as its remote control, or
  the other way round. Your own devices are linked once. Anybody else's
  connects with a code or a QR code, on any network and without your login,
  until one of you disconnects. Off until you turn it on, and what the devices
  say to each other is encrypted
  ([how it works](https://github.com/evropiani/Kultr/blob/main/docs/KONNEKT.md)).
- **Energy planner.** Draw how the next hour should feel, calm to peak, and
  Kultr builds a set that follows the line, with tempos and keys that mix.
- **Command bar.** Search also does things: "play Night Drive", "shuffle" and
  an artist, "sleep in 30 minutes", "next", "plan an hour". With Apple
  Intelligence on, it reads requests in your own words, on the iPhone itself.
- **Crates, notes and tags.** Folders of albums, artists and tracks, filled by
  hand or by rules ("4 stars and up, added this year"), each kept as a
  playlist on your server if you like; private notes and tags on any album or
  artist.
- **Playlist suggestions.** At the bottom of a playlist, a few songs that would
  fit, each with a **+**. Add one and the suggestions turn to songs like it, so
  a playlist builds itself the way it does on Spotify. Refresh for others.
- **Kultr Studio.** The whole look in one place: start from Cream, Night,
  Ember, Paper or Console, change colours, corners and glass, put the player
  together from blocks with an info line you write yourself, and share the
  result as a link or a file.
- **Home your way.** Widgets for now playing, your listening this week, the
  next mix, a station, a crate or a shortcut, in three sizes, plus the shelves
  you choose: Rediscover (loved albums you haven't played for a year), most
  played, recently added and more.
- **In the player.** Hold Next to mix into the next track instead of
  skipping; a glass lens magnifies the time and beats as you scrub; a sleep
  timer that winds down with calmer music.
- **Listening.** A monthly recap of what you played on this phone, and the
  session saved as a playlist in one tap.
- **Offline.** Download albums, playlists, favourites or the whole library, at
  a bitrate of your choosing, on Wi-Fi only if you like. A Downloads page shows
  what is coming down, what is queued or failed, and what is already on the
  phone. Downloaded tracks play before the network is tried, and a stream
  cache keeps recent tracks too.
- **AirPlay** to a HomePod, Apple TV or any AirPlay speaker from the player.
- **Now Playing widget** for the home screen in every size (small and medium
  with play, pause and skip; large and extra large with shuffle, repeat and
  the next songs in the queue, tap one to play it) and the lock screen.
- **Long-press menus and swipes.** Long-press a track, album, artist or
  playlist to play it next, queue it, favourite, download or remove it;
  swipe a track to play it next or add it to the queue.
- **Listening on your server.** Every play is sent to Navidrome with the time
  it happened (offline plays go later, exactly once), and plays from your
  other devices come back, so "played recently" and "played the most" are the
  same everywhere.
- **Song editor (admins).** Trim a song's start and end, cut sections out,
  and change its details, lyrics and cover, or an album's in all its songs at
  once. Cuts keep the original quality (MP3 to the frame; FLAC, WAV, AIFF and
  Apple Lossless to the sample; AAC copied). Navidrome can't write files, so
  Kultr saves into the music folder over SFTP or WebDAV and has Navidrome
  rescan; each original stays on the phone for 7 days.
- **Several servers.** Sign in to more than one server, name them as you
  like, and switch between them. Each has its own library, downloads and
  history. Passwords are kept in the iOS Keychain.
- **Audio:** ten-band equaliser with presets, ReplayGain (track or album),
  per-network streaming bitrate, sleep timer (after minutes or at the end of
  the track).
- **Also:** synced and plain lyrics, ratings and favourites, playlist editing,
  scrobbling with an offline queue, listening stats, internet radio, a
  now-playing screen tinted by the artwork, and settings backup and restore.

## Getting it

Kultr isn't on the App Store. You install it yourself, a process called
*sideloading*, which works on any iPhone or iPad running iOS 26 or later
without jailbreaking. There are two ways, a cheap one and a free one.

**➡️ Step-by-step guide for first-timers: [docs/INSTALL.md](docs/INSTALL.md)**

### Cheap: FlareStore

**[FlareStore](https://flarestore.vip/r/evropiani) is by far the easiest
method.** It costs a few dollars for a whole year, needs no computer, and
there is nothing to refresh every week. Get a plan (the cheapest is enough),
install the FlareStore app, add the source
`https://evropiani.com/apps.json` and install Kultr from it.
[Step by step](docs/INSTALL.md#cheap-flarestore)

<sub>Referral link: the price is the same for you, and evropiani gets a share.</sub>

### Free: your own Apple ID

You need a free Apple ID, and either a computer (Windows, macOS or Linux) or,
on iOS 27, just the iPhone. Download `Kultr.ipa` from the
[latest release](https://github.com/evropiani/Kultr_iOS/releases/latest),
then install it with your Apple ID:

- **With a computer:** [Sideloadly](https://sideloadly.io) (Windows, macOS),
  [AltStore](https://altstore.io) (Windows, macOS) or
  [Impactor](https://github.com/khcrysalis/PlumeImpactor) (Linux).
- **Without a computer:** connect
  [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044), let
  [SideInstaller](https://github.com/FrizzleM/SideInstaller) (only from
  [sideinstaller.net](https://sideinstaller.net/)) install SideStore, and
  install `Kultr.ipa` in SideStore. That works start to finish on iOS 27; iOS
  26 needs a pairing file made on a computer once.
  [How](docs/INSTALL.md#without-a-computer-sideinstaller-and-localdevvpn)

With a free Apple ID the app has to be re-signed every 7 days. SideStore and
Sideloadly can do that for you automatically. Your library, downloads and
settings survive it.

### Updates

**Source for FlareStore, AltStore and SideStore:**
`https://evropiani.com/apps.json`
Add it once and new versions arrive as updates. Installing a new release over
the old one keeps your library, downloads and settings.

The IPA is unsigned: the tool you install it with signs it for your device.
Every push to `main` is built by GitHub Actions, and the resulting IPA
replaces the one on the current release.

## Building

Requirements: macOS with Xcode 26 or newer (the iOS 26 SDK; the app itself runs on iOS 26 and later). Then:

```sh
swift test --package-path KultrCore     # core unit tests, no simulator needed
open Kultr.xcodeproj                    # choose your team under Signing & Capabilities, then Run
```

To build the same unsigned IPA the workflow publishes:

```sh
xcodebuild build -project Kultr.xcodeproj -scheme Kultr -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO
mkdir -p Payload && cp -R build/Build/Products/Release-iphoneos/Kultr.app Payload/
zip -qry Kultr.ipa Payload
```

### Releasing

Bump `MARKETING_VERSION` in `Kultr.xcodeproj/project.pbxproj`, add notes as
`.github/release-notes/v<version>.md`, and push to `main`. The **iOS** workflow runs the core tests, builds the IPA and publishes
it as the GitHub release `v<version>`. A version that is out already is only
checked, never replaced. The build number is the workflow's run number.

The outside packages are locked to the versions in
`Kultr.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
After changing them in the project, start the workflow on a branch with
`relock` and commit the file it prints.

It then adds the release to the AltStore / SideStore source, kept in a gist that
evropiani.com/apps.json copies
([evropiani.json](https://gist.github.com/evropiani/6e3a3c18525a228d03924674430c4d48),
by `.github/scripts/build-source.py`, which lists every evropiani iOS app),
when the repository has a `GIST_TOKEN` secret (a token with only the *gist*
scope). The **Source** workflow runs the same script on a timer and by hand.

## How it is put together

| Part | What it holds |
| --- | --- |
| `KultrCore` | Plain Swift, no UIKit or AVFoundation: the Subsonic API client, the tag reader (ID3, FLAC, MP4, WAV) and the catalogue builder for music on the phone, the song editor's tag writer and lossless cutter (AVFoundation only where it is there), the version and release-notes readers, the audio analysis (FFT, tempo, key, structure), the InjeKt transition planner, the two-deck playback engine, the library sync, the SQLite library mirror, and the settings model with its import/export. A Swift package, unit-tested with `swift test`. The app compiles the same sources directly. |
| `Kultr` | The iOS app: a database per server, a download queue, background refresh for sync, a player that drives two AVFoundation decks through the core engine (with an audio tap for fades, EQ and filters), Now Playing and remote-command integration, and the SwiftUI interface. |

SwiftUI, AVFoundation, MediaPlayer, SQLite3, CryptoKit, Network and
BackgroundTasks from the iOS SDK. One outside package, for saving edited
songs over SFTP: [Citadel](https://github.com/orlandos-nl/Citadel) (with
SwiftNIO SSH).

## License

GNU General Public License v3.0, see [LICENSE](LICENSE). You may use, change
and share Kultr for iOS, and whoever passes a changed version on has to share
its code under the same license. Up to version 2.7.0, Kultr for iOS was under
the Apache License 2.0.

The license covers the code, not the names “evropiani” and “Kultr” or
their logos and icons. If you publish a version of your own, give it another
name and icon.
