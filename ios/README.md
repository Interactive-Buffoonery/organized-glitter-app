# iPhone and iPad

The App scheme embeds the web tracker using Capacitor. Run the
[initial setup](../README.md#run-the-ios-preview) before building. The source
of the mobile interface is the web repo's `src/preview`. The native host supplies
pull to refresh, haptics, photo permissions, launch artwork and a Debug feedback
editor. The SwiftUI archive is independent of this target.

## Simulator

For subsequent launches use the existing sample data. From the app root,
with `OG_WEB_ROOT` set, start the local database in its own terminal.

```sh
(cd "$OG_WEB_ROOT" && LOCAL_POCKETBASE_HTTP_HOST=127.0.0.1 LOCAL_POCKETBASE_PORT=18173 pnpm pb:local)
```

Run `npm run bundle` after changing web code, styles or files in `Bridge/`.
The build generates an ignored Swift file that includes private Debug settings.
Edit the source in `Bridge/`. Never commit the generated file, web bundle or
local signing settings. To check the simulator build from the app root, run

```sh
xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .tmp/DerivedData build
```

Check light and dark entry screens, login, library shelves, photo zoom and quick
logging. Use the More tab for settings, lists, stats and Randomizer.

## Private phone build

Use a separate checkout for device builds. Supply `DEVELOPMENT_TEAM` and
`GLITTER_DEV_URL` (an HTTPS development PocketBase origin) locally and run
`bash scripts/build/phone.sh` from the root. The device needs Developer Mode
and a matching signing profile. The feedback endpoint requires a signed-in
Tailscale client on the Mac. Registration is hidden for this build.

With `GLITTER_DEV_URL=https://data.organizedglitter.app`, the build is
OG Dev. It uses the original native app ID and production web credentials
entitlement for Discord and Google. It updates Glitter Login in place.
Other private servers continue to use the separate Glitter Dev app ID.

The Debug app can send screenshots and uses real records on the selected server. Keep
it private. Never distribute this build or submit it to TestFlight. Rebuild
the simulator bundle before switching back to samples. See the
[automation guide](../scripts/README.md) for unattended installs.
