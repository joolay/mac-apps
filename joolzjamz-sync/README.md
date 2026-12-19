# JoolzJamz Sync (macOS)

Copies chosen JoolzJamz playlists from your Umbrel onto an SD card.

Build: `./build-app.sh` (needs Xcode or the Command Line Tools). Then drag "JoolzJamz Sync.app" to Applications; first launch: right-click > Open.

Use: enter the JoolzJamz address and your JoolzApp admin email and password (only a sign-in token is kept, in the Keychain), tick playlists, pick one or two cards (they are synced at the same time), Sync.

On the card: one folder per playlist, songs named `001 - Artist - Title.mp3` (playlist order), plus a `.m3u8`. Songs already on the card with the same size are skipped, so re-syncing is quick. Songs not yet saved as music files on the Umbrel are saved there first (the Umbrel does one save at a time), then copied; the list shows how many are ready per playlist.

Uses these JoolzJamz routes: `POST /api/account/login`, `GET /api/state`, `/api/tracks`, `/api/saved`, `/api/library/file`.

Updates: the app checks the GitHub releases of joolay/mac-apps at launch and every 6 hours (never during a sync), downloads a newer `joolzjamz-sync-v<version>` release, swaps itself and reopens. "Check for updates" at the bottom does it on demand. To publish a version: raise the number in `joolzjamz-sync/VERSION` and merge to main; the workflow builds the universal app and publishes release `joolzjamz-sync-v<version>` with `JoolzJamz-Sync-universal.zip`.
