# HassMenu

[![CI](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/ci.yml)
[![Lint](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/lint.yml/badge.svg?branch=main)](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/lint.yml)
[![Build](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/romkey/mac-menu-bar-hass/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/romkey/mac-menu-bar-hass)](https://github.com/romkey/mac-menu-bar-hass/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A macOS menu bar app for viewing and controlling Home Assistant entities. It's built to run locally and isn't distributed through the App Store.

Built with AI under human guidance.

## Build and install

Requires macOS 15 or later and Xcode (or the Swift toolchain).

```bash
./build.sh            # builds build/HassMenu.app
./build.sh install    # also copies it to ~/Applications and launches it
./build.sh release    # builds for Apple silicon and Intel, and makes build/HassMenu-<version>.zip
```

By default the release build is ad-hoc signed, so macOS blocks a downloaded copy the first time it's opened. To allow it, try to open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. To make a build that opens normally, set `SIGN_IDENTITY` to a Developer ID Application identity and `NOTARY_PROFILE` to a profile saved with `xcrun notarytool store-credentials`.

The app has no Dock icon; it lives in the menu bar as a house icon, which shows a slash when an instance can't be reached.

## Setup

1. Click the menu bar icon and choose **Settings…** (⌘,).
2. **Instances**: click **+** and enter a name, the URL (for example `http://homeassistant.local:8123`) and a long-lived access token. To create a token in Home Assistant, go to your profile, then **Security**, then **Long-lived access tokens**. Click **Test Connection** to check it. You can add as many instances as you like.
3. **Menu Items**: click **+**:
   - **Entities…** lists every entity on an instance, with search and a domain filter. You can select several at once.
   - **Entity by ID** lets you type an entity ID yourself.
   - **Group Header** starts a group. It holds the entities below it, up to the next divider or group header. Groups can be collapsible and can start collapsed.
   - **Divider** adds a section line. It also ends the group above it.

   Drag rows to rearrange them, or use the ↑ ↓ buttons. Press Delete or right-click to remove or duplicate a row. Select an entity to change its display name, its icon (any SF Symbol name), its instance, or to make it read-only.
4. **General**: set the refresh interval and turn on launch at login.

## Controls by domain

| Domain | Control |
|---|---|
| light | on/off switch, plus a brightness slider while the light is on |
| switch, input_boolean, fan, automation, siren, humidifier, remote | on/off switch (fans also get a speed slider) |
| cover | open / stop / close, plus a position slider if supported |
| lock | Lock / Unlock |
| climate | current temperature, target −/+, HVAC mode |
| media_player | previous / play-pause / next, volume |
| input_number, number | slider |
| input_select, select | pop-up menu |
| scene, script, button, input_button | Activate / Run / Press |
| vacuum | start / pause / return to base |
| anything else (sensors, etc.) | formatted state with its unit |

## Sensor trends, history and durations

- **Trends**: a numeric sensor shows ↑ or ↓ while it has been rising or falling over the last 30 minutes. It shows no arrow when the value is steady or there isn't enough recent data (at least 3 minutes).
- **History**: click a numeric sensor to show a graph of its last 24, 12, 6, 4 or 1 hours; click again to hide it. Point at the graph to read a value. The app records values itself while it's running. When it starts, wakes, reconnects or gets a new sensor, it fills gaps from Home Assistant's own history. Gaps remain only where Home Assistant has no values either, for example for entities excluded from its recorder.
- **Durations**: for sensors such as a dryer's remaining time, select the entity in **Settings… → Menu Items** and turn on **Show as a duration (hh:mm)**. Part minutes round up. Negative, unavailable and unknown values show as "Not running". The sensor's unit (seconds, minutes, hours or days) is taken into account; without a unit, seconds are assumed.
- **Notifications**: for a sensor shown as a duration, turn on **Notify when finished** to get a notification on this Mac when its time runs out, such as when the laundry is done. macOS asks for permission the first time. A cycle that is stopped early also counts as finished. If the sensor becomes unavailable or unknown partway through, the app waits until the time should have run out, so restarting Home Assistant doesn't cause a false alarm. HassMenu has to be running to notice; if the Mac was asleep, the notification appears after it wakes.

## Syncing between Macs

Turn on **Settings… → General → Sync settings between Macs** on each Mac. Choose iCloud Drive, or any folder that is synced between them, such as one in Dropbox.

- Menu items (with groups, icons, duration and notification settings) and instance names and URLs are synced, in a file called `HassMenu Settings.json`.
- **Access tokens are never written to that file.** Enter one for each instance on each Mac, under **Instances**.
- Once **Notify when finished** is on for any sensor, Macs that still have HassMenu 1.0 stop syncing until they're updated, because that version would lose the option.
- Sensor history, the refresh interval and launch at login stay separate on each Mac.
- If the folder already has different settings, you choose which to keep. After that, changes are picked up within about 15 seconds of the file arriving. If two Macs are edited at about the same time, the latest edit wins.
- Before synced settings replace others, the old ones are saved in `~/Library/Application Support/HassMenu/Backups` (the latest 10 are kept).

## Notes

- Configuration, including tokens, is stored in `~/Library/Application Support/HassMenu/config.json` with permissions `0600` (only your user can read it).
- Sensor history is stored next to it in `history.json`. It's saved every 5 minutes and when the app quits, and values older than 24 hours are dropped.
- States are fetched with the REST API. The app polls at the configured interval, refreshes when the menu opens, and refreshes after every action.
- `HASSMENU_PREVIEW=1 build/HassMenu.app/Contents/MacOS/HassMenu` shows the menu panel and Settings as ordinary windows, which helps with debugging. Set `HASSMENU_DATA_DIR` to a folder to keep that run's configuration and history separate from your own.
- `swift test` runs the unit tests, and `./lint.sh` checks the code with `swift format`.
- Pushing a tag such as `v1.1` builds the app on GitHub and publishes a release with the ad-hoc signed zip. The tag must match `VERSION` in `build.sh`.
