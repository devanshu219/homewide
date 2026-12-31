# URL Schemes

Control Homewide from Terminal, shell scripts, [Shortcuts](https://support.apple.com/guide/shortcuts-mac), [Raycast](https://raycast.com), or any app that can open URLs. This makes it easy to automate volume changes, build keyboard shortcuts, or integrate Homewide into your workflow.

## Actions

| Action | Format | Description |
|--------|--------|-------------|
| Set volume | `homewide://set-volumes?app=BUNDLE_ID&volume=PERCENT` | Set volume (0–100, or up to 400 with boost) |
| Step volume | `homewide://step-volume?app=BUNDLE_ID&direction=up` | Nudge volume up or down by ~5% |
| Set mute | `homewide://set-mute?app=BUNDLE_ID&muted=true` | Mute or unmute an app |
| Toggle mute | `homewide://toggle-mute?app=BUNDLE_ID` | Toggle mute state |
| Set device | `homewide://set-device?app=BUNDLE_ID&device=DEVICE_UID` | Route an app to a specific output |
| Reset | `homewide://reset` | Reset all apps to 100% and unmuted |

## Examples

```bash
# Set Spotify to 50% volume
open "homewide://set-volumes?app=com.spotify.client&volume=50"

# Set different volumes for different apps at once
open "homewide://set-volumes?app=com.spotify.client&volume=80&app=com.hnc.Discord&volume=40"

# Mute multiple apps at once
open "homewide://set-mute?app=com.spotify.client&muted=true&app=com.apple.Music&muted=true"

# Step Discord volume down
open "homewide://step-volume?app=com.hnc.Discord&direction=down"

# Route an app to a specific device
open "homewide://set-device?app=com.spotify.client&device=YOUR_DEVICE_UID"

# Reset everything
open "homewide://reset"
```

## Use Cases

**Meeting mode** — Mute everything except your video call app:

```bash
open "homewide://set-mute?app=com.spotify.client&muted=true&app=com.apple.Music&muted=true"
```

**Focus playlist** — Set music to a low background level and silence notifications:

```bash
open "homewide://set-volumes?app=com.spotify.client&volume=30&app=com.apple.systemuiserver&volume=0"
```

**Gaming setup** — Boost a game and lower Discord:

```bash
open "homewide://set-volumes?app=com.game.example&volume=400&app=com.hnc.Discord&volume=40"
```

These commands work in Terminal, shell scripts, Automator, Raycast script commands, macOS Shortcuts (using "Open URL"), and any other tool that can open URLs.

## AirPlay sync

Homewide can delay other outputs so they play in time with an AirPlay speaker such as a HomePod chosen in System Settings > Sound.

| Action | Format | Description |
|--------|--------|-------------|
| Set sync offset | `homewide://set-sync-offset?device=DEVICE&ms=MS` | Manual delay for an output, -2000 to 3000 ms (clamped). `0` clears it. Repeat `device`/`ms` pairs to set several. |
| Reset sync offset | `homewide://reset-sync-offset?device=DEVICE` | Clear the offset for one device. Without `device`, clears every offset. |
| Sync the AirPlay speaker | `homewide://sync-airplay` | Same as Sync now: plays short tones and listens with the microphone. With `?ms=MS` it sets the correction directly. Applies to the current connection only. |
| AirPlay alignment | `homewide://set-airplay-align?enabled=VALUE` | `true`, `false`, `1`, `0`, `yes`, `no` or `toggle` |

`DEVICE` matches a device UID exactly first, then a name (case-insensitive), then the friendly title such as `AirPlay speaker`. A pair with a missing or non-numeric `ms` is ignored.

```bash
# Delay the built-in speakers by 120 ms
open "homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=120"

# Set two devices at once
open "homewide://set-sync-offset?device=MacBook%20Pro%20Speakers&ms=80&device=AirPlay%20speaker&ms=-20"

# Clear all offsets
open "homewide://reset-sync-offset"

# Turn AirPlay alignment off
open "homewide://set-airplay-align?enabled=false"
```

## Outputs for everything or for one app

| Action | Format | Description |
|--------|--------|-------------|
| Outputs for everything | `homewide://set-outputs?mac=BOOL&airplay=BOOL` | Mac speakers and AirPlay speaker on or off |
| Outputs for one app | `homewide://set-outputs?app=BUNDLE_ID&mac=BOOL&airplay=BOOL&device=DEVICE` | This app plays on exactly these outputs. Repeat `device` for more Bluetooth, USB or HDMI outputs; leave it out to keep the current ones; `device=` removes them. |
| Remove an app's choice | `homewide://set-outputs?app=BUNDLE_ID&reset=1` | The app plays like everything else again |

The app may be closed: its choice then applies when it opens. At least one output has to stay on.

```bash
# Chrome only on the Mac
open "homewide://set-outputs?app=com.google.Chrome&mac=1&airplay=0&device="

# Safari on the Mac, the HomePod and a Bluetooth speaker
open "homewide://set-outputs?app=com.apple.Safari&mac=1&airplay=1&device=Beats%20Flex"
```

## Finding Bundle IDs

App names shown in Homewide map to bundle IDs. Common ones:

| App | Bundle ID |
|-----|-----------|
| Spotify | `com.spotify.client` |
| Apple Music | `com.apple.Music` |
| Chrome | `com.google.Chrome` |
| Safari | `com.apple.Safari` |
| Discord | `com.hnc.Discord` |
| Slack | `com.tinyspeck.slackmacgap` |
| Zoom | `us.zoom.xos` |
| Firefox | `org.mozilla.firefox` |
| Arc | `company.thebrowser.Browser` |

To find any app's bundle ID:

```bash
osascript -e 'id of app "App Name"'
```

## Finding Device UIDs

In Homewide, click the pencil icon to enter edit mode, tap the **info button** on a device row to open the device inspector, then click the copy button next to the UID to put it on the clipboard.
