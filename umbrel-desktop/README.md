# Umbrel Desktop

A dedicated Mac app (universal: Intel + Apple Silicon) for your Umbrel server.

- Loads your Umbrel dashboard in its own window; fullscreen with Ctrl+Cmd+F, or tick "Launch in Fullscreen".
- Opening an app from the dashboard opens it in its own native window and adds it to **Manage Apps & Shortcuts** (Cmd+Shift+A), with its icon and name auto-detected.
- **Create Mac App** builds a real `.app` in `~/Applications` with its own Dock icon, name, squircle icon and Cmd-Tab entry. Drag it to the Dock.
- Settings live in `~/Library/Application Support/Umbrel Desktop`, so updates never reset them.

## Build

On a Mac: `npm install && npm run dist` -> `dist/*.dmg`.
Or run the "Build Mac app" GitHub Action and download the artifact.

First launch of an unsigned build: right-click the app > Open.

## Notes

- Each shortcut keeps its own login session, so you sign in once per shortcut.
- Shortcuts are cloned from the installed app. After updating Umbrel Desktop, click "Create Mac App" again to refresh them.
- Shortcuts need the packaged app; `npm start` is for testing the launcher only.
