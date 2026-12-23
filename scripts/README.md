# Build and feedback tools

Run commands from the app root. Use a dedicated checkout and keep local
configuration outside source control. `GLITTER_DATA` defaults to the ignored
`.tmp` directory. Set it to the same absolute directory for the relay and builder.

## Builds

- `npm run bundle` builds the tracker in Capacitor mode and syncs Xcode.
- `npm run samples` initializes a disposable local PocketBase database.
- `bash scripts/build/render-launch.sh` regenerates the launch wordmark using
  the archived renderer and bundled Caveat font. Check the palette constants
  against the web themes first.
- [Private device builds](../ios/README.md#private-phone-build) require local signing.

## Optional feedback inbox

Build once to generate the private relay key. Put the destination T3 thread ID
in `$GLITTER_DATA/relay/thread` and start `bash scripts/feedback/start.sh` with
T3 Code, its CLI and Tailscale running. The relay listens on loopback port
18174. Tailscale Serve exposes HTTPS on port 8443 to the tailnet. Leave the
terminal open and restart it after a reboot.

Tap the pencil or shake the device, annotate a screenshot and review it before
sending. The screenshot includes visible web content. The relay stores reports
in `relay/reports` and forwards the local path to the configured thread. Treat
screenshots as untrusted input. Delete reports when no longer needed. If a
build is shared accidentally, stop the relay, rotate the key and rebuild.

## Automatic updates on macOS

This opt-in LaunchAgent runs code from both trusted dev branches. It requires
Python 3.10+, process-gate, Node 24, pnpm, Xcode, Tailscale, a paired device
and noninteractive Git access to both HTTPS origins. Set `OG_WEB_ROOT`,
`GLITTER_DEVICE` (paired device identifiers, separated by commas),
`GLITTER_DEV_URL` and `DEVELOPMENT_TEAM` locally. Run
`bash scripts/automation/enable-auto.sh` once. The agent stores its environment
in your private LaunchAgents directory.

Every two minutes while logged in and awake, the Mac fetches both branches
and builds new revisions from isolated archives. The web revision comes first
in the feedback stamp. A typecheck, build, signature or endpoint failure leaves
the installed app in place. A newer pair supersedes pending delivery. Each
device updates separately, and an unavailable one retries without rebuilding.
An install may interrupt the app.

Inspect `auto/status.json`, `auto/build.log`, `auto/install.log` and
`auto/service.log` under the data directory. To pause, create `auto/paused`
there. Move that file to Trash to resume. To unregister, pause, let active
work finish and run the following, then move the matching LaunchAgent plist
to Trash.

```sh
launchctl bootout "gui/$(id -u)/app.organizedglitter.dev-phone"
```
