// Made by .github/scripts/update-log.py from .github/release-notes; don't edit by hand.

/** Every released version's notes, newest first, as JSON. */
let UPDATE_LOG_JSON = ####"""
[
 {
  "version": "2.6.0",
  "date": "2026-12-26",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "Play on device has a new name, Konnekt, and it now plays your music on devices that aren't yours."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Play on device is now Konnekt.** It has a new name, and your linked devices stay linked."
     },
     {
      "kind": "bullet",
      "text": "**Share your music with a code.** Show a code or QR code, scan or type it on another device, and play your music there. It works on other networks too, and the other device doesn't need your login."
     },
     {
      "kind": "bullet",
      "text": "**You decide who stays connected.** Shared devices have their own list in the player. Tap ✕ to disconnect one. Connecting again takes a new code."
     },
     {
      "kind": "bullet",
      "text": "**Real volume control.** The volume slider now changes the other device's own volume. In a browser it changes Kultr's."
     },
     {
      "kind": "bullet",
      "text": "**On or off, right in the player.** You no longer have to open Settings to switch Konnekt on or off. The Konnekt button is on Home too."
     }
    ]
   },
   {
    "title": "Good to know",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Sharing needs the newest Kultr on both devices:** 2.6 here, 1.22 on the web and the computer, 2.7 on Android."
     },
     {
      "kind": "bullet",
      "text": "**How the music gets there.** The other device plays it from your Navidrome server by a link that ends with the connection. If it can't reach your server, your iPhone sends the music itself, encrypted and straight to the other device. Keep Kultr running on it meanwhile."
     },
     {
      "kind": "bullet",
      "text": "**This iPhone's volume.** iOS lets no app set the volume, so Kultr moves Apple's own slider for it. Where that doesn't work, the slider changes Kultr's volume and says so."
     },
     {
      "kind": "bullet",
      "text": "**The download is bigger,** because the direct way needs its own technology (WebRTC)."
     }
    ]
   }
  ]
 },
 {
  "version": "2.5.1",
  "date": "2026-12-23",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "A tap on the song in iOS's own player opens Kultr."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Open on the player.** Coming back to Kultr while music plays shows the full player, from the Lock Screen, the Dynamic Island or the Home Screen. Pull it down to browse. To have Kultr open where you left it, turn off Settings → Appearance → Open on the player."
     }
    ]
   },
   {
    "title": "Fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Tapping the song on the Lock Screen, in the Dynamic Island or in Control Center did nothing.** Some stores install Kultr under another ID than the one they sign it with, and iOS looked for an app that didn't exist. Kultr now tells iOS where to find it."
     },
     {
      "kind": "bullet",
      "text": "**A Kultr Studio style opened from a link** shows up while the player is open too."
     }
    ]
   }
  ]
 },
 {
  "version": "2.5.0",
  "date": "2026-12-23",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "See which downloads your server no longer has, link devices more safely, and a long list of fixes."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**No longer on your server.** Downloads → On this phone lists the downloaded songs that aren't on your server any more, because the file was removed there or the song got a new entry after its file or tags changed. They counted as downloads before, but showed up nowhere. Play them, or delete them one by one or all at once. Kultr says when one is only an older copy of a song you still have."
     },
     {
      "kind": "bullet",
      "text": "**Play on device: linking is safer.** Both devices show six digits instead of four, and nobody else in your Navidrome account can make them match any more. A new device also asks \"Did you just allow this device?\". Devices that are linked stay linked. **Linking a new one needs the newest Kultr on both:** 2.5 here, 1.19 on the web and the computer, 2.6 on Android."
     }
    ]
   },
   {
    "title": "Fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Playlists.** Removing a song from a sorted list could take out another one. It takes the right one now, also when the playlist changed on another device meanwhile. A playlist that can't be read right now keeps its songs."
     },
     {
      "kind": "bullet",
      "text": "**Sync.** An album whose songs couldn't be read stayed empty until a full sync. It is tried again the next time, and Kultr says what it couldn't read."
     },
     {
      "kind": "bullet",
      "text": "**Music on this iPhone.** A folder or an iCloud file that can't be read for a moment no longer takes its songs out of your library. Damaged music files can't make Kultr crash any more."
     },
     {
      "kind": "bullet",
      "text": "**Song editor.** When the connection drops while a file is being replaced, Kultr connects again, looks, and puts things right. If it can't tell, the original stays instead of being deleted. An error message from the server is no longer taken for a song."
     },
     {
      "kind": "bullet",
      "text": "**Playing.** Songs still play when the iPhone's storage is full, and Kultr waits a little before it asks a server again that said no."
     },
     {
      "kind": "bullet",
      "text": "**Removing a linked device** needs your server now, and says so when it can't be reached. Before, the removed device could come back on its own."
     }
    ]
   },
   {
    "title": "Safer",
    "lines": [
     {
      "kind": "bullet",
      "text": "The part that saves edited songs over SFTP has a security fix for how it checks your server's identity."
     }
    ]
   }
  ]
 },
 {
  "version": "2.4.1",
  "date": "2026-12-21",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "A small fix for Play on device."
     }
    ]
   },
   {
    "title": "Fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**The queue stays up to date on the other device.** Playing and pausing again about two and a half seconds later could make a connected device look gone for a moment. The device controlling the music then stopped hearing about changes to the queue."
     }
    ]
   },
   {
    "title": "Good to know",
    "lines": [
     {
      "kind": "bullet",
      "text": "New in 2.4: **Play on device**. Play on one device and control it from another. Turn it on once on each device: in the player's devices button or in Settings → Play on device."
     }
    ]
   }
  ]
 },
 {
  "version": "2.4.0",
  "date": "2026-12-21",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "Kultr on your iPhone and Kultr on your computer now work together."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Play on device.** Tap the devices button in the player, pick another device that has Kultr open, and the music carries on there from the same spot with the same queue. Your iPhone is its remote control: play, pause, skip, seek, volume, the queue, or start something else. \"This iPhone\" brings the music back."
     },
     {
      "kind": "bullet",
      "text": "**The other way too.** Your computer or a browser can control this iPhone while Kultr is open or playing here."
     },
     {
      "kind": "bullet",
      "text": "**Turned on by you.** It is off until you switch it on, once on each device: in the player's devices button or Settings → Play on device. Devices signed in to the same Navidrome account find each other. All others pair with a code. Each new device has to be allowed once, and you can remove it again."
     },
     {
      "kind": "bullet",
      "text": "**Private.** What your devices say to each other is encrypted, and your music and your server's password never go through Kultr's messenger. It runs at Cloudflare and only sees that devices connect, when, and from which internet address."
     }
    ]
   },
   {
    "title": "Good to know",
    "lines": [
     {
      "kind": "bullet",
      "text": "Works with [Kultr on the web](https://evropiani.com/KultrWeb/), Kultr 1.18 for Windows and Linux, and Kultr 2.5 for Android."
     },
     {
      "kind": "bullet",
      "text": "iOS puts Kultr to sleep soon after the music stops in the background. Open it again and your other devices find it."
     },
     {
      "kind": "bullet",
      "text": "Music that plays on another device has no controls on the iPhone's Lock Screen."
     },
     {
      "kind": "bullet",
      "text": "Songs that are only on this iPhone play on another device only if it has them too."
     }
    ]
   }
  ]
 },
 {
  "version": "2.3.3",
  "date": "2026-12-21",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "Kultr's new home is evropiani.com."
     }
    ]
   },
   {
    "title": "Changed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Announcements come from evropiani.com.** The short notes Kultr shows now and then are read from the new site first, and from kultr.cc when it can't be reached."
     },
     {
      "kind": "bullet",
      "text": "**Website** in Settings → About opens [evropiani.com/Kultr](https://evropiani.com/Kultr/)."
     }
    ]
   },
   {
    "title": "Good to know",
    "lines": [
     {
      "kind": "bullet",
      "text": "Getting updates through SideStore, AltStore or FlareStore? The source is now `https://evropiani.com/apps.json`. The old link keeps working."
     }
    ]
   }
  ]
 },
 {
  "version": "2.3.2",
  "date": "2026-12-10",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**The clock is right after a jump.** Kultr opened your downloaded songs without asking iOS for exact timing. iOS then guessed where a moment sits in a FLAC file from its average bitrate, and every jump landed early in the song: dragging the dot, InjeKt skipping a song's intro, and picking a song up where you left it. The clock still showed the time asked for, so it ran ahead of the music and passed the end time while the song played on for another 15 to 20 seconds. Downloaded songs and songs in the stream cache now open with exact timing, so the clock, the end time and the music agree."
     },
     {
      "kind": "bullet",
      "text": "**InjeKt mixes on time.** Its mix-out point and beat matching follow the same clock, so they now land where they're meant to."
     },
     {
      "kind": "bullet",
      "text": "**2.3.1 got the cause wrong.** The end time was the song's real length all along; the clock was what was off. 2.3.1's length checks stay in, since they keep the end time right if the player ever misjudges a length."
     }
    ]
   },
   {
    "title": "Good to know",
    "lines": [
     {
      "kind": "bullet",
      "text": "A song that streams without being downloaded still gets iOS's guess when you jump in it the first time, because exact timing there would make every song slower to start. From its next play it comes from the stream cache and is exact."
     }
    ]
   }
  ]
 },
 {
  "version": "2.3.1",
  "date": "2026-12-10",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**The end time is the song's real length.** Kultr took the length from the player, and the player only estimates it for some files (FLAC and MP3 among them) from their first seconds. A loud start makes that guess well short: a song showed 3:02 and played on past 3:20. Now, while the player's guess is shorter than the length your server read from the file, Kultr shows the server's. And as soon as the whole file is on your iPhone (downloaded, in your music folders, or fully streamed into the cache), Kultr measures it and uses that."
     },
     {
      "kind": "bullet",
      "text": "**InjeKt mixes out at the real end.** It planned from the same short length, so it could start the next song while this one still had twenty seconds to go. When a song turns out to be another length than the plan was made for, InjeKt plans the mix again."
     },
     {
      "kind": "bullet",
      "text": "**The seek bar's dot is whole at 0:00 and at the end.** It was drawn half outside the bar's area and cut off there, so it looked tucked behind something."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "When the measured length differs from the first one, the playback log notes both."
     }
    ]
   }
  ]
 },
 {
  "version": "2.3.0",
  "date": "2026-12-09",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "Edit your songs right in Kultr: cut them, fix their details, and save them on your server."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Song editor.** Hold a song (or open the player's **…** menu) and tap **Edit song…**."
     },
     {
      "kind": "subbullet",
      "text": "**Sound:** drag the start and end to trim, tap **Cut** to take a section out of the middle, and drag its edges. Zoom in up to 16×, move the selected edge by a tenth of a second or a second, and tap **Hear it** to listen to three seconds either side of it, the way the edit will sound. - **Details:** title, artist, album, album artist, track, disc, year, genre, lyrics and the cover (from Photos or Files)."
     },
     {
      "kind": "bullet",
      "text": "**Original quality.** Nothing is re-encoded into something worse. MP3s are cut at the nearest frame (a few hundredths of a second), FLAC, WAV, AIFF and Apple Lossless to the sample, and AAC is copied as it is. Ogg and Opus files can't be edited."
     },
     {
      "kind": "bullet",
      "text": "**Whole albums.** On an album, **…** → **Edit album…** changes the album, album artist, year, genre or cover in every song at once."
     },
     {
      "kind": "bullet",
      "text": "**Saved on your server.** Navidrome can't change music files itself, so Kultr saves the edited file straight into your music folder over **SFTP** or **WebDAV** (a seedbox's login works), then asks Navidrome to scan. Set it up in **Settings → Song editing**; the login stays on this iPhone and is never in a settings export. Music in folders on your iPhone is saved in place."
     },
     {
      "kind": "bullet",
      "text": "**Originals kept for a week.** Before a song is saved over, its original is kept on your iPhone for 7 days. Put it back from **Settings → Song editing**."
     },
     {
      "kind": "bullet",
      "text": "**For admins.** Editing only shows for admin accounts on the server (and for music on your iPhone)."
     }
    ]
   }
  ]
 },
 {
  "version": "2.2.0",
  "date": "2026-12-09",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "News about the K apps, shown right in Kultr."
     }
    ]
   },
   {
    "title": "New",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Announcements.** Now and then Kultr shows a short note when you open it, for example about a new K app to try or an update worth getting. Tap **Close** (or the note's button) and that note is gone for good; the next new one shows up without updating Kultr. Kultr looks for them at kultr.cc when it opens and when you come back to it. Offline, nothing shows."
     }
    ]
   }
  ]
 },
 {
  "version": "2.1.2",
  "date": "2026-11-17",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Found why the music stops after a song or two: iOS closed Kultr for using too much processor time.** Your playback log had iOS's own report: Kultr used 48 seconds of processor time in under a minute, and iOS closes a background app that busy. The time went into one loop. The player reported \"nothing changed\" hundreds of times a second, often after an InjeKt blend left a song at a slightly different tempo, and every report made Kultr update the Lock Screen and the widget all over again. iOS then closed Kultr, which is also why play on the Lock Screen and your AirPods couldn't bring it back."
     },
     {
      "kind": "bullet",
      "text": "**Kultr now ignores reports that change nothing.** It updates the Lock Screen and the widget only when the song, its position or the play state really changes, and reuses the widget's cover links instead of building them each time."
     },
     {
      "kind": "bullet",
      "text": "**The playback check keeps running.** Every player update used to restart Kultr's own timer, so in a flood of updates it never fired. That timer watches for silence and writes the log's \"still running\" marks."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "If the player floods Kultr with updates again, the playback log notes it once, with where they came from."
     },
     {
      "kind": "bullet",
      "text": "iOS's processor reports in the log now show the whole path through Kultr's code, including what started it."
     },
     {
      "kind": "bullet",
      "text": "2.1.1's \"start playing at once\" nudge is gone. It changed the player's rate behind its back, and nothing showed it helped."
     }
    ]
   }
  ]
 },
 {
  "version": "2.1.1",
  "date": "2026-11-14",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Play brings the music back after it stopped by itself.** When a track failed or got stuck in the background, pressing play on the Lock Screen or on your headphones did nothing, or paused something that was already silent. The only way out was to open Kultr and pick a song. Now play loads the track again where it stopped."
     },
     {
      "kind": "bullet",
      "text": "**A song that runs dry mid-way is picked up again.** A stream that stalled without failing left Kultr waiting for ever; after half a minute of quiet iOS put it to sleep. Kultr now loads the song again where it was after 12 seconds, and once more after 21, both before iOS steps in."
     },
     {
      "kind": "bullet",
      "text": "**A dropped connection no longer costs you the song.** When the connection dropped mid-song (leaving Wi-Fi, for instance), Kultr skipped ahead through up to four songs in a few seconds and then stopped. It now tries the same song again where it was, twice, before moving on."
     },
     {
      "kind": "bullet",
      "text": "**Kultr survives iOS restarting its audio system.** That left the players dead until Kultr was closed and opened again. It now starts them over and plays on."
     },
     {
      "kind": "text",
      "text": "This makes Kultr recover from the stops I could find in its code. If the music still stops by itself, please send me the playback log (**Settings → About → Playback log**, then the share button) right after it happens: it records what iOS did to Kultr at that moment."
     }
    ]
   }
  ]
 },
 {
  "version": "2.1.0",
  "date": "2026-11-09",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Suggested songs under a playlist.** At the bottom of a playlist you can change, a few songs that would fit, each with a **+**. Add one and it goes to the end of the playlist, and the suggestions turn to songs like the one you just added (\"More like …\"). **Refresh** offers different ones. An empty playlist starts from what you play most. Suggestions come from the same picker as Karousel: your server's similar songs and artists when it has them, then your own library's artists, genres and favourites, never a song already in the playlist. It works for the music on your iPhone too."
     },
     {
      "kind": "bullet",
      "text": "**Like, shuffle and repeat from CarPlay, Apple Watch and Siri.** Kultr now answers the like, shuffle and repeat controls iOS offers outside the app, and shows which are on. iOS has no room for an app's own buttons beside the Lock Screen's controls, so those stay play, skip and back."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "The suggestion rules are shared with Kultr for Android and the web, with the same tests."
     }
    ]
   }
  ]
 },
 {
  "version": "2.0.1",
  "date": "2026-11-02",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Holding a widget on Home does something now.** In 2.0.0 a widget took the touch itself (to open the player, start a station and so on), so holding one to edit never got through. Now holding a widget opens a menu, like on the iPhone's home screen. **Edit widgets** makes them wiggle: the minus takes one away, dragging one onto another moves it, and Add a widget offers the rest. **Size**, **Add a widget** and **Remove widget** work from the menu directly."
     }
    ]
   },
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Widgets in Settings.** Settings → Home page has a Widgets section at the top. Switch widgets off altogether, or add, remove, move and resize them there."
     }
    ]
   }
  ]
 },
 {
  "version": "2.0.0",
  "date": "2026-11-02",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "heading",
      "text": "Stations"
     },
     {
      "kind": "bullet",
      "text": "**Endless mixes from your own library.** Warm Up, Night Drive, Peak Hour, Deep Focus, Wind Down, Unplayed gems, Favourites and a station per decade, as the first shelf on Home. Karousel keeps to the station's rules, and InjeKt mixes each track into the next."
     },
     {
      "kind": "bullet",
      "text": "**The dial.** The Stations page has a glass dial that clicks at each station. While a station plays, turning it mixes into the next one."
     },
     {
      "kind": "bullet",
      "text": "**Your own.** Every station is a set of rules you can change: tempo, energy, key, genres, years, your tags, rating, never played, favourites and when the music was added. The page counts the tracks that fit as you go."
     },
     {
      "kind": "heading",
      "text": "Planning and asking"
     },
     {
      "kind": "bullet",
      "text": "**Energy planner.** Tap \"Plan a set\" on Home and draw how the next hour should feel, calm to peak. Kultr builds a set that follows your line, with tempos and keys that mix. Play it, or keep it as a playlist."
     },
     {
      "kind": "bullet",
      "text": "**Search does things.** Type \"play Night Drive\", \"shuffle\" and an artist, \"sleep in 30 minutes\", \"next\", \"open settings\" or \"plan an hour\", and tap the orange row or press Return. With Apple Intelligence on, Kultr reads requests in your own words, on the iPhone itself."
     },
     {
      "kind": "heading",
      "text": "Your collection"
     },
     {
      "kind": "bullet",
      "text": "**Crates.** Library → Crates: folders of albums, artists and tracks. Fill one by hand (hold anything and tap Add to crate) or by rules (\"4 stars and up, added this year\"), and keep it as a playlist on your server if you like."
     },
     {
      "kind": "bullet",
      "text": "**Notes and tags.** Album and artist pages have Your notes: tags of your own and a note. Tap a tag to see everything with it. They stay on your phone, and in a settings backup."
     },
     {
      "kind": "bullet",
      "text": "**Rediscover.** A new Home shelf with albums you hearted or played a lot and haven't played for a year."
     },
     {
      "kind": "bullet",
      "text": "**Monthly recap.** Listening has a page for each month: how long you listened, your top tracks, albums and artists, and your longest day."
     },
     {
      "kind": "heading",
      "text": "Make it yours"
     },
     {
      "kind": "bullet",
      "text": "**Kultr Studio.** Settings → Kultr Studio: the whole look in one place. Start from Cream, Night, Ember, Paper or Console, change colours, corners, glass and the playhead, and put the player together from blocks, with an info line you write yourself. Share it as a link or a file; opening someone's link shows the style first."
     },
     {
      "kind": "bullet",
      "text": "**Widgets on Home.** Now playing, your listening this week, the next mix, a station, a crate or a shortcut, small, medium or large. Hold one to move or remove it, and add more."
     },
     {
      "kind": "heading",
      "text": "The player"
     },
     {
      "kind": "bullet",
      "text": "**Hold Next to mix.** Hold the Next button and Kultr mixes into the next track over the whole crossfade instead of skipping. A tap still skips."
     },
     {
      "kind": "bullet",
      "text": "**Glass lens.** Drag along the progress bar and a lens shows the time large, with the beats around it."
     },
     {
      "kind": "bullet",
      "text": "**Save the session.** The button at the top of Up next keeps what you've played, or the whole queue, as a playlist."
     },
     {
      "kind": "bullet",
      "text": "**Wind down.** With a sleep timer, the last 15 minutes play Karousel's calmest picks first."
     }
    ]
   },
   {
    "title": "What's different",
    "lines": [
     {
      "kind": "bullet",
      "text": "**What's new, every time.** The first start after an update shows what changed, including every update since the version you last opened, like this list."
     },
     {
      "kind": "bullet",
      "text": "**Update log.** Settings → About → Update log has what changed in every version, from 1.0.0 to now."
     },
     {
      "kind": "bullet",
      "text": "**Loading and empty pages.** Pages show their shape while they load instead of a spinner, and empty pages say why and what to do."
     }
    ]
   }
  ]
 },
 {
  "version": "1.4.0",
  "date": "2026-11-02",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**A new look, laid out like Apple Music.** Cream pages, warm black text and one orange for everything you can tap. In dark mode it's warm charcoal with a brighter orange, and Night mode is still pure black. There are no gradients anymore: the washes, glows and tinted backgrounds are gone, and the album cover is the colour on screen."
     },
     {
      "kind": "bullet",
      "text": "**A new icon: the K in orange on cream.** Settings → Appearance → App icon lets you switch between **Cream**, **Ember** (cream on orange), **Night** (orange on black) and **Classic** (the old blue)."
     },
     {
      "kind": "bullet",
      "text": "**Library is a list.** Playlists, Artists, Albums, Songs, Genres, Favourites, Downloads and Radio, with your most recently added albums below. Each opens as its own page with a filter field under the title. This replaces swiping between tabs."
     },
     {
      "kind": "bullet",
      "text": "**Text follows your iPhone's text size.** Set a larger size in Settings → Display & Brightness → Text Size and Kultr follows it everywhere."
     }
    ]
   },
   {
    "title": "What's different",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Glass only where things float:** the tab bar, the mini player, toolbar and player buttons, and sheets. Buttons inside pages are solid, sand with an orange label, and the main action on a screen is orange."
     },
     {
      "kind": "bullet",
      "text": "**Home:** tap a shelf's title, like \"Played the most ›\", to see all of it."
     },
     {
      "kind": "bullet",
      "text": "**Album, artist and playlist pages:** Play and Shuffle are two matching buttons, the all-caps label above the title is gone, and each track's ••• is orange."
     },
     {
      "kind": "bullet",
      "text": "**The player sits on cream** instead of the blurred cover. Year, genre, format, bitrate and rating are one line instead of five pills; the genre and the rating can still be tapped."
     },
     {
      "kind": "bullet",
      "text": "**Settings** has orange symbols instead of coloured tiles."
     },
     {
      "kind": "bullet",
      "text": "**Widgets** are cream in light mode and charcoal in dark."
     },
     {
      "kind": "bullet",
      "text": "**Spacing is even everywhere,** on one scale of 4 to 32 points."
     },
     {
      "kind": "text",
      "text": "**Your settings:** on the first start after updating, Kultr moves to the new defaults. Periwinkle becomes orange, the colour stops coming from the artwork, and the blurred cover behind pages turns off. A colour you picked yourself is kept. Settings → Appearance turns any of these back on: \"Colour from artwork\", \"Blurred artwork background\" and the accent colours."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "The swipe pager, its tab strip, the filter field, the chips and every gradient are gone. The Library list, the icon picker and the one-time switch to the new defaults take their place, so the app is about the same size."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.9",
  "date": "2026-11-02",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Pulling the full player down is smooth now, including the first time.** 1.3.8 made each frame of the pull cheaper, but not enough. The player was Kultr's own card drawn over the app. On every frame of the pull, Kultr redrew the card, cut it to shape, shrank it, and redrew the glass tab bar under it. The phone couldn't keep up, so the first pull jumped and paused, and every pull moved at 30 frames a second. The player is now an iOS sheet, and iOS moves it by itself at the screen's full frame rate. Pull down from the top of the player to close it; if you've scrolled down to the queue, the list scrolls back up first."
     },
     {
      "kind": "bullet",
      "text": "**Menus from the player open on top of it.** Add to playlist, Rate and the sleep timer used to open behind the player, and so did the short messages at the top of the screen, like \"Shuffle on\". They now show over it."
     }
    ]
   },
   {
    "title": "What's different",
    "lines": [
     {
      "kind": "bullet",
      "text": "**The player looks slightly different.** It has iOS's own grabber at the top and rounded top corners. The blurred cover behind it stays."
     },
     {
      "kind": "bullet",
      "text": "**Radio station names on cards are bold,** like every other card title."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "**About 220 more lines are gone.** The pull-down code is replaced by the sheet. Album, artist, playlist and radio cards drew the same layout four times, and now draw it once. The same goes for the heart buttons, the three quality pickers in Settings, adding to the queue and the sign-in fields. The Library pager tracked your swipe twice and now tracks it once. Leftovers from the old floating tab bar are deleted. Nothing else should look or work differently."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.8",
  "date": "2026-11-02",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Kultr now needs iOS 26 or later.** Its look is built on iOS 26's Liquid Glass. Supporting iOS 17 and 18 meant keeping a second copy of the tab bar, the glass effects and the buttons, about 400 lines that only older iPhones ran. That copy is gone. If your iPhone runs iOS 17 or 18, keep 1.3.7."
     }
    ]
   },
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Pulling the full player down is smooth.** The first pull often stuttered and jumped. While the player moved, Kultr redrew everything in it, including the cover, the progress bar and the queue, and blurred a shadow the size of the screen, for every frame of your finger's movement. Now only the card moves, and its contents stay as they are. It also follows your finger from the start instead of jumping about 15 points."
     },
     {
      "kind": "bullet",
      "text": "**A beat-matched song keeps its tempo to the end.** After an InjeKt mix, a song plays at the tempo it was matched to. If the next transition was a plain crossfade, Kultr used to reset the song to normal speed as the crossfade began. Now no song changes speed partway through."
     }
    ]
   },
   {
    "title": "Under the hood",
    "lines": [
     {
      "kind": "bullet",
      "text": "**About 340 lines of code that no longer did anything are gone.** That includes InjeKt's old tempo-blending mode, which eased the playing track toward the next one's tempo. It hasn't run since 1.3.1, and its two settings were already hidden. Ending and cancelling a mix, seeking, starting downloads and the download buttons on the Sync and Downloads screens each existed twice; each now exists once. A dozen unused leftovers are deleted."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.7",
  "date": "2026-10-30",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Found why the music stops in the background.** Kultr's playback log showed that iOS closed Kultr for using too much processor time. iOS allows a background app about 80% of one core for a minute, and Kultr went over that just as an InjeKt mix began."
     },
     {
      "kind": "bullet",
      "text": "**Less work in the background.** While Kultr isn't on screen, it no longer reads the playback position five times a second or redraws the animated progress bar. Those were the two things I could find that kept running for nothing."
     },
     {
      "kind": "text",
      "text": "That may not account for all of the processor time, so this version also measures it:"
     },
     {
      "kind": "bullet",
      "text": "**Processor use in the playback log.** Every 30 seconds in the background, Kultr checks how much of the processor it's using. When that reaches 40% of a core, it logs which threads are using it. The five-minute background status line now includes processor use as well."
     },
     {
      "kind": "bullet",
      "text": "**Full detail in iOS's reports.** When iOS closes Kultr for using too much processor time or memory, its report pinpoints the exact code that was running. The log now shows that in full. Reports iOS sent to earlier versions are written again with the full detail, if iOS still has them."
     },
     {
      "kind": "text",
      "text": "If the music still stops, send me the playback log again. It should now show exactly what used the processor time."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.6",
  "date": "2026-10-30",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Karousel no longer lets the music stop at the end of the queue.** Karousel used to look for more music only once, when the last song started. If your server sent nothing back, it tried again only after that song had ended. iOS suspends an app that goes quiet in the background, so the music often stopped before Karousel found anything. Now Karousel keeps looking every 15 seconds while the last song plays. Its songs are lined up and mixed in like any others, so the music doesn't pause at the end of the queue."
     },
     {
      "kind": "bullet",
      "text": "**When the queue runs out, Kultr waits for the search that is already running** instead of starting a new one. At that point it has usually already found something."
     },
     {
      "kind": "bullet",
      "text": "**Karousel uses your downloads when the server can't be reached.** Before each search Kultr now checks whether your server is answering, not just whether the phone is online. If the server is at home and you're out, Karousel picks only downloaded songs from your library: same artists, same genres, what you play most and have hearted. Everything it adds plays without the server. Before, it waited for a server that couldn't answer, then picked songs that couldn't stream."
     },
     {
      "kind": "bullet",
      "text": "**A slow server can't hold Karousel up.** Karousel waits up to 20 seconds in total for your server's similar songs and artists, then fills in from your library. Before, each request could take up to a minute."
     },
     {
      "kind": "bullet",
      "text": "Karousel songs found for a queue you've since replaced are no longer added to the new one."
     },
     {
      "kind": "text",
      "text": "The playback log (Settings → About) now also shows each Karousel search and how long it took."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.5",
  "date": "2026-10-27",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Music that goes quiet in the background comes back by itself.** iOS keeps an app running in the background only while it makes sound, and something could still silence Kultr mid-song: iOS stopping the player, or a stream that stalled without failing. Kultr waited, and after half a minute of quiet iOS suspended it, so the music stopped until you pressed play. Now, when Kultr should be playing but has been silent for four seconds, it tells the player to play again. If that doesn't work by twelve seconds, it reloads the song where it stopped. Both happen well before iOS would suspend it."
     },
     {
      "kind": "bullet",
      "text": "**A stalled stream gives up sooner.** A connection that stops sending without dropping used to hang for a minute, longer than iOS lets a quiet app run. It now fails after 20 seconds, so Kultr can retry the song while it is still running."
     },
     {
      "kind": "bullet",
      "text": "**Lighter in the background.** Kultr frees its cover-art memory when you leave it. Of the apps playing in the background, iOS closes the largest first when it needs memory."
     },
     {
      "kind": "bullet",
      "text": "**The library check iOS runs in the background now finishes on time.** If it ran out of time, iOS could close Kultr while music was playing."
     }
    ]
   },
   {
    "title": "New: Playback log",
    "lines": [
     {
      "kind": "text",
      "text": "**Settings → About → Playback log** records what played, every pause and its cause (Lock Screen, headphones, a call, iOS), and what iOS did to Kultr in the background. That includes memory warnings, suspensions, crashes and the cases where iOS closed it. If the music still stops by itself, open the log, tap the share button and send it to me, so I can see exactly what happened."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.4",
  "date": "2026-10-26",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**A sharp full-screen cover on the Lock Screen.** iOS can show the cover of what's playing across the whole Lock Screen: tap the small cover in the player there to switch between big and small, and iOS remembers your choice. Kultr used to send a cover only 600 pixels wide, which looked soft stretched over the whole screen; it now sends one four times the size, so it stays crisp."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.3",
  "date": "2026-10-25",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Music started from the widget keeps playing.** Tapping play on the widget without opening Kultr starts it in the background, and iOS keeps a background app running only while it is making sound. Between two songs — while the next one loads, or a stream catches up — there can be a moment of silence, and iOS could put Kultr to sleep right then, so the music stopped after a few songs until you tapped play again. Kultr now asks iOS for time to bridge those moments, so the next song always gets to start."
     },
     {
      "kind": "bullet",
      "text": "**The next song is always lined up in time.** InjeKt waits for both songs to be analysed before it plans a blend. In the background iOS slows that work down, and a plan could still be missing when a song ended, so the next one only started loading then — in silence. Both songs are now analysed side by side, the wait is cut short when the song is running out, and fifteen seconds before the end Kultr goes ahead with a plain crossfade if the plan still isn't ready."
     },
     {
      "kind": "bullet",
      "text": "**Less going on in the background.** Started from the widget, Kultr now leaves the library check and any waiting downloads until you open it, and analyses only the next song ahead, so the music has the phone and the connection to itself."
     },
     {
      "kind": "bullet",
      "text": "A late notice from iOS that Kultr had been asleep no longer pauses what is playing."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.2",
  "date": "2026-10-23",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Importing works again.** **Import settings** (Settings → Backup and reset) and **choosing a music folder** (on the welcome screen, on Home and in Settings → Music on this iPhone) now open the iPhone's own Files picker every time. Before, the picker sometimes simply didn't appear."
     },
     {
      "kind": "bullet",
      "text": "**Exporting settings** uses the same Files picker, so you choose where the file goes, named for the day you saved it."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.1",
  "date": "2026-10-23",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**No more stutter around InjeKt blends.** Matching tempos meant changing a track's speed bit by bit while it played: before the blend, the playing track was eased toward the next one's tempo, and afterwards the new track was eased back to its own. On iPhone, every one of those small speed changes made the player rebuffer for a moment, so you heard dozens of tiny hiccups around each blend. Now a track's speed is never changed while it plays: the next track starts at the tempo of the one playing, lines up on the bar as before, and keeps that tempo until it ends. The next blend meets it there, the way a DJ keeps a set at one tempo. Tracks too far apart in tempo are blended without matching, at their own speed."
     },
     {
      "kind": "bullet",
      "text": "**Smoother playback in general.** The part that fades, swaps the bass and applies the equaliser runs right where the sound is made, and it could wait on the rest of the app or set aside memory while doing so, which can make the sound drop out for an instant at any point in a song. It now never waits and never sets aside memory there, and a plain fade takes a fraction of the work it did."
     },
     {
      "kind": "bullet",
      "text": "**The next tracks are analysed after a blend, not during it,** so the phone has its hands free while both tracks are playing."
     },
     {
      "kind": "text",
      "text": "The \"Meet in the middle\" and \"Tempo share\" settings are gone from Settings → InjeKt, as the playing track no longer changes tempo."
     }
    ]
   }
  ]
 },
 {
  "version": "1.3.0",
  "date": "2026-10-22",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "text",
      "text": "**Karousel: the music never stops.** From Kultr for Android, which brought it over from KultrDL."
     },
     {
      "kind": "text",
      "text": "Tap the shuffle button in the player once for shuffle, a second time for **Karousel** (the ∞ icon), and a third time to turn both off. With Karousel on, Kultr adds more music like what's been playing whenever your queue gets to its last song, and keeps going for as long as you listen."
     },
     {
      "kind": "bullet",
      "text": "**Where the songs come from:** your server's similar songs to the track playing, the best-known songs of similar artists and of the artists you're hearing (these need Last.fm set up on Navidrome), and your own library: songs by any of those artists, then the same genres, then what you play most and have hearted."
     },
     {
      "kind": "bullet",
      "text": "**Offline and on your iPhone:** without a connection it carries on with your downloaded songs; with music on this iPhone it uses your folders."
     },
     {
      "kind": "bullet",
      "text": "**Mixes well:** with InjeKt on, the similar songs that mix best out of the track playing come first."
     },
     {
      "kind": "bullet",
      "text": "**Variety:** no more than two songs by one artist at a time, never the same artist twice in a row, and nothing already queued or played in the last three hours."
     },
     {
      "kind": "bullet",
      "text": "**Its own heading.** Karousel's songs show under *Karousel* in Up next, and stay there after Kultr restarts. Turn it off and they leave the queue; turn it on after the music has stopped and it plays on."
     },
     {
      "kind": "bullet",
      "text": "**Repeat:** turning Karousel on switches repeat off, since a repeating queue never runs out."
     },
     {
      "kind": "bullet",
      "text": "**On the large widget** the shuffle button switches the same way and shows ∞ while Karousel is on."
     },
     {
      "kind": "text",
      "text": "Karousel takes over from \"Keep playing similar music\" and keeps its setting, so if that was on (the default), Karousel is on. Its switch is now in **Settings → Playback**."
     },
     {
      "kind": "text",
      "text": "### Also"
     },
     {
      "kind": "bullet",
      "text": "**Shuffle and repeat** sit on a tinted disc while they're on, so you can tell at a glance."
     },
     {
      "kind": "bullet",
      "text": "**Night mode** can be switched on while the theme is Light: it switches to Dark, as asking for black means you want it dark."
     },
     {
      "kind": "bullet",
      "text": "**The icon** is now drawn from the same outline as Kultr for Android's, so it's sharp at every size."
     }
    ]
   }
  ]
 },
 {
  "version": "1.2.4",
  "date": "2026-10-04",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**A new icon.** Kultr has a new look on your Home Screen: a blue **K** on dark grey. The same logo now appears on the welcome screen, the sign-in page, in Settings and in SideStore."
     }
    ]
   }
  ]
 },
 {
  "version": "1.2.3",
  "date": "2026-10-03",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Night mode.** A pure black look for OLED screens. Kultr's dark grey turns true black, raised panels only just lift off it, and the blurred artwork behind the pages is dimmer. It's easier on the eyes in the dark and saves battery, because black pixels on an OLED screen are switched off. Turn it on in **Settings → Appearance → Night mode**. It applies whenever Kultr is dark, so with the theme on **System** you get light by day and pure black once your iPhone switches to dark."
     }
    ]
   }
  ]
 },
 {
  "version": "1.2.2",
  "date": "2026-10-03",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**The widget stays still when you play or pause.** Tapping play or pause on the Now Playing widget no longer pushes the times, the buttons and the Up next list down and back up again — on every size, small to extra large. The large widget keeps showing all four songs up next while music plays, instead of dropping the last one."
     }
    ]
   }
  ]
 },
 {
  "version": "1.2.1",
  "date": "2026-10-02",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Large and extra-large widgets.** The Now Playing widget now comes in every Home Screen size. **Large** shows the song with its artwork, the time played and the time left, all the controls — shuffle, previous, play/pause, next and repeat — and **Up next**: the next songs in your queue, each with its cover; tap one to play it straight away. **Extra large** (iPad) puts the song and its controls on the left and a longer Up next list on the right. Add them like any widget: touch and hold the Home Screen, tap **Edit → Add Widget**, choose **Kultr** and swipe to the size you want."
     }
    ]
   }
  ]
 },
 {
  "version": "1.2.0",
  "date": "2026-10-02",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Play the music on your iPhone.** Kultr is now also a player for your own files, with no server and no account. Choose the folders your music is in — on this iPhone, in iCloud Drive or on a drive you plug in — and Kultr reads their tags and covers (MP3, FLAC, AAC/ALAC, WAV and AIFF), groups them into albums, artists and genres, and picks up new and changed files on its own. Favourites, ratings, play counts, playlists, InjeKt mixing, the widget and the lock screen all work. Folders and scanning are in **Settings → Music on this iPhone**, and you can switch between it and your servers."
     },
     {
      "kind": "bullet",
      "text": "**A welcome on first start.** New installs open with a short welcome, ask whether your music is on a Navidrome server or on this iPhone, and then show around: InjeKt mixing, the glass tab bar and swipes, touch-and-hold menus, the widget or offline downloads, and making Kultr yours. If you already use Kultr you won't see it."
     },
     {
      "kind": "bullet",
      "text": "**Updates from inside the app.** Kultr checks for new versions (at most twice a day) and shows a banner at the top that you can dismiss. **Settings → About → Check for updates** looks straight away. The update page shows what's new and an **Update with SideStore** (or AltStore) button that hands the new version to it; otherwise it opens the release page."
     },
     {
      "kind": "bullet",
      "text": "**Transcoded tracks play to the end.** With a lower streaming quality, tracks used to stop a moment early, because the server cut them at a guessed size. They now play to their real end."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.7",
  "date": "2026-10-01",
  "sections": [
   {
    "title": "What's fixed",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Kultr no longer crashes on launch after you pause and close it.** In 1.1.6, putting the last queue back at launch made the new widget code reach for a part of the app that wasn't built yet, so Kultr closed straight away, every time, until it was reinstalled. Install 1.1.7 over it — no need to delete anything: your servers, library and downloads are kept, and your last queue comes back."
     },
     {
      "kind": "bullet",
      "text": "Should resuming the last queue ever fail like that again, Kultr now starts once without it instead of getting stuck."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.6",
  "date": "2026-10-01",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**A Now Playing widget.** Put Kultr on your home screen or lock screen: what's playing with its artwork, a progress bar that runs by itself, and play/pause (and skip, on the medium size) right on the widget. Long-press the home screen → **Edit** → **Add Widget** → **Kultr**. Sizes: small and medium for the home screen, a line and a ring for the lock screen."
     },
     {
      "kind": "subbullet",
      "text": "The widget is an extra part of the app. With a free Apple ID that counts as one more app towards the limit of 3, so if SideStore or AltStore says you've reached it, let it remove the widget — Kultr works the same without it. - Tapping play when nothing is loaded picks up where you left off."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.5",
  "date": "2026-09-25",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "text",
      "text": "From Kultr for the web, what makes sense on an iPhone:"
     },
     {
      "kind": "bullet",
      "text": "**Favourites can always be taken back.** A heart changes the moment you tap it, and tapping it again undoes it — on track rows and their menus, albums, artists and the full player. If the server refuses, the heart goes back and you are told why."
     },
     {
      "kind": "bullet",
      "text": "**Plays are counted by how much of the track you heard,** measured from how far it moved on rather than from how often Kultr checked. Listening with the phone locked or Kultr in the background counts in full; seeking still does not count."
     },
     {
      "kind": "bullet",
      "text": "**Install without a computer.** The guide now explains how to install Kultr on the iPhone alone, with LocalDevVPN, SideInstaller and SideStore — which also re-signs Kultr every week for you. It works start to finish on iOS 27; iOS 18 to 26 need a pairing file made on a computer once. [How](https://github.com/evropiani/Kultr_iOS/blob/main/docs/INSTALL.md#without-a-computer-sideinstaller-and-localdevvpn)"
     },
     {
      "kind": "bullet",
      "text": "**Change a server's password.** In Settings → your server, touch and hold a server and choose **Change password…**; the address, username and name are filled in for you."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.4",
  "date": "2026-09-24",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Closing the player is smooth again.** Pulling the full player down no longer shakes: it moves as one card with your finger, with rounded corners and a shadow over the dimmed app, and carries on down when you let go."
     },
     {
      "kind": "bullet",
      "text": "**Rename your servers.** In Settings → your server, swipe a server or touch and hold it and choose **Rename**. Leave the name empty to go back to the server's address."
     },
     {
      "kind": "bullet",
      "text": "**Settings lists your servers once.** The card at the top opens them; the extra Servers row is gone (it only appears while you're signed out)."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.3",
  "date": "2026-09-24",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Library tabs:** the underline now moves to the page you're on — tap a name or swipe between pages and it follows (it used to stay under Albums)."
     },
     {
      "kind": "bullet",
      "text": "**No playlists yet:** the message is centred on the page again."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.2",
  "date": "2026-09-24",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Glass like Apple Music.** Kultr follows your iPhone's light or dark setting now (you can still pick one in Settings → Appearance), so on iOS 26 the tab bar and mini player are the same clear liquid glass as in Apple Music, with your music showing through."
     },
     {
      "kind": "bullet",
      "text": "**On iOS 17 and 18** Kultr's own bar looks much more like it too: a clear, rounded slab of glass with a lit edge. The tab you are on sits in a quiet glass pill, and when you touch the bar a clear lens, bigger than the bar, follows your finger and magnifies the tabs under it."
     },
     {
      "kind": "bullet",
      "text": "**Readable colours in light mode.** When the colour taken from the artwork is too pale for a light background, it is deepened just enough to read."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.1",
  "date": "2026-09-24",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Search grows out of the search button.** Tap the round search button and it stretches to the left into the search field, right in the bar, while the tabs fold into a single button that takes you back to where you were. The field moves up with the keyboard, so it stays under your thumb while you type — no more field at the top with the search icon still left at the bottom. Choosing Search starts typing straight away, and what you typed is kept while you look at other tabs. On iOS 26 this is the system's own liquid glass search tab; on iOS 17 to 18 Kultr's floating glass bar does the same."
     }
    ]
   }
  ]
 },
 {
  "version": "1.1.0",
  "date": "2026-09-24",
  "sections": [
   {
    "title": "What's new",
    "lines": [
     {
      "kind": "bullet",
      "text": "**Liquid glass.** On iOS 26 Kultr uses the system's own liquid glass tab bar: touch it and a clear lens follows your finger between the tabs, search has its own round button beside it, and the bar shrinks out of the way while you scroll. The mini player rides on the tab bar, and download progress floats above it as another piece of glass. On iOS 17 to 18, Kultr draws a floating glass bar that behaves the same way."
     },
     {
      "kind": "bullet",
      "text": "**Feels like an iPhone app.** Every tab keeps its own pages with iOS's navigation bar and swipe-back; search is iOS's search field; Settings is a list of pages with native switches, pickers and sliders; album, artist and playlist pages have large artwork with Play and Shuffle side by side."
     },
     {
      "kind": "bullet",
      "text": "**Long-press anything** — a track, album, artist or playlist — for a menu to play it next, add it to the queue, favourite, download or remove it. Swipe a track right to play it next, left to add it to the queue. Choose **Select** in the menu to pick several tracks at once."
     },
     {
      "kind": "bullet",
      "text": "**Swipe between Library tabs.** Albums, artists, songs, playlists, genres, favourites, downloads and radio are pages you can swipe through; the underline follows your finger, and each page keeps its own filter. The Songs page scrolls smoothly through libraries of any size."
     },
     {
      "kind": "bullet",
      "text": "**Your listening lives on your server.** Every play is sent to Navidrome with the time it happened. Plays made offline go later, exactly once, and a play for a track that was deleted no longer holds up the rest. Plays from your other devices come back too, when you check for updates and whenever you open the app."
     },
     {
      "kind": "bullet",
      "text": "**Jump back in and the Listening page** are built on your server's numbers, so they are the same on every device: played recently, played the most, top artists, a refresh button (or pull down), and how many plays are still waiting to be sent. The setting is now called **Send plays to Navidrome**."
     },
     {
      "kind": "bullet",
      "text": "**InjeKt plans as soon as a track starts,** so the planner has the whole track to choose a mix point from and the plan shows straight away. The next track is only loaded about 30 seconds before the mix. **Analyse ahead** now looks one track further."
     },
     {
      "kind": "bullet",
      "text": "**Pick up where you left off.** Pressing play on headphones or in Control Center with nothing loaded resumes the last queue where it stopped."
     },
     {
      "kind": "bullet",
      "text": "**Motion that goes both ways,** with haptics: highlights slide, rows move, the selection bar animates in and out. **Reduce motion** (in Kultr or in iOS's Accessibility settings) turns these off."
     },
     {
      "kind": "bullet",
      "text": "Pull down on Home or Sync to check for changes on the server."
     }
    ]
   }
  ]
 },
 {
  "version": "1.0.1",
  "date": "2026-09-23",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "Fixes to the first release."
     }
    ]
   }
  ]
 },
 {
  "version": "1.0.0",
  "date": "2026-09-23",
  "sections": [
   {
    "title": "",
    "lines": [
     {
      "kind": "text",
      "text": "The first release of Kultr for iOS."
     }
    ]
   }
  ]
 }
]
"""####
