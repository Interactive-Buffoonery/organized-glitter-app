# Organized Glitter desktop prototype

This development window runs the existing React app in Electron with a separate local profile. It uses the loopback Vite server on port 5173 and local PocketBase on port 18091. Use sample data only. Popups and external navigation are disabled, including social login. There is no installer, auto-update or production connection.

Use Node 24, pnpm 11.1.3 or newer and, on Mac, Xcode with the macOS SDK. In a trusted organized-glitter-web checkout, run `pnpm install` and the following commands. Start with unused ports and a fresh local PocketBase directory for this checkout. See [local development](https://github.com/Interactive-Buffoonery/organized-glitter-web/blob/dev/docs/pocketbase/local-development.md) before seeding an existing database.

```sh
pnpm pb:install:test -- --destination=local-pb-db/pocketbase
LOCAL_POCKETBASE_URL=http://127.0.0.1:18091 pnpm pb:bootstrap:local -- --seed-examples
```

Leave PocketBase running. In a second terminal, run these commands from organized-glitter-app.

```sh
cd desktop
pnpm install --frozen-lockfile
pnpm start
```

The default web checkout is organized-glitter-web beside organized-glitter-app. For worktrees, set `OG_WEB_ROOT` to the absolute path of the trusted web checkout before starting. The shell loads its Vite configuration and dependencies directly. Use web revision `f636ce51` or a checkout containing its `data-photo-source` markers for the native menu.

For subsequent launches, start the existing database with `LOCAL_POCKETBASE_HTTP_HOST=127.0.0.1 LOCAL_POCKETBASE_PORT=18091 pnpm pb:local` instead of bootstrapping again.

Open a kit and choose **Photo** in the progress note form. Electron opens one native menu for marked single-image inputs. Choose a file, paste a clipboard image when available, or use Apple Photos on Mac. Keep sources in this order across photo pickers. Choose File, Paste from Clipboard, Apple Photos on Mac, then Google Photos when supported and enabled. The Swift helper returns one image over a pipe. The existing form handles validation, cropping and saving. Cancel leaves the draft alone. Only select images you are comfortable using with the local sample account.

The preload intercepts user-activated clicks on marked inputs. The main process owns the menu, file dialog and clipboard access. The renderer cannot ask for a path or read the clipboard directly through this bridge. Browser inputs, drop handlers, multiple selection, camera capture and archive imports stay independent. See the [desktop audit](audit.md) for integration and release gaps.

Run `pnpm test` for the native access boundary. For a manual check, enter a caption, cancel the picker and check the caption remains. Then select a test photo, review the preview, save and reopen the sample project. Check a cloud-only photo separately.
