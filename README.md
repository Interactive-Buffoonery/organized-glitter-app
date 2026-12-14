# Organized Glitter apps

Organized Glitter tracks diamond paintings and coloring projects. This repository
packages the [shared web client](https://github.com/Interactive-Buffoonery/organized-glitter-web/tree/dev)
for phones, tablets and desktop. Use matching `dev` branches for development.
The website, React screens and PocketBase backend live in the web repository.

| Directory | Purpose |
| --- | --- |
| [ios](ios/README.md) | Capacitor app for iPhone and iPad on iOS 26 or later |
| [android](android/README.md) | Reserved for a future Capacitor Android app |
| [desktop](desktop/README.md) | Electron prototype with a native photo picker |
| [assets](assets/README.md) | Styles shared by packaged mobile builds |
| [scripts](scripts/README.md) | Build, feedback and optional phone updates |
| [archive/swiftui-prototype](archive/swiftui-prototype/README.md) | Original SwiftUI app, tests and design references |

## Run the iOS preview

Use a Mac with Xcode 26 or newer, an iOS 26 simulator, Node 24, npm and
pnpm 11.1.3. Start with a dedicated web checkout without environment files.
The sample setup writes a local test database. Keep it separate from real data.

From the app repository, point to the web checkout and install both dependency sets.

```sh
export OG_WEB_ROOT="$(cd ../organized-glitter-web && pwd)"
npm ci
(cd "$OG_WEB_ROOT" && pnpm install --frozen-lockfile && pnpm pb:install:test -- --destination=local-pb-db/pocketbase)
npm run samples
```

Leave that terminal running. In a second terminal, from the same app directory,
build the shared screens and sync Capacitor before opening Xcode.

```sh
export OG_WEB_ROOT="$(cd ../organized-glitter-web && pwd)"
npm run bundle
open ios/App/App.xcodeproj
```

Choose the App scheme and an iOS 26 simulator. Use the sample account from the
local setup. See the [iOS guide](ios/README.md) for repeat launches and device builds.

## Development

Open feature pull requests against `dev`. Keep React, TypeScript, database
migrations and API rules in the web repository. Put platform integrations
here. A change that spans both should keep each intermediate revision usable.
Check the [contribution guide](CONTRIBUTING.md) and [design guide](DESIGN.md).

The code uses the [Apache License 2.0](LICENSE). The name, icon and official
artwork remain proprietary under the [brand terms](BRAND.md).
