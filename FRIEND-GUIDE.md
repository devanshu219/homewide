# Homewide

Set the volume of each app on your Mac separately, and play sound on several speakers at once, including a HomePod or another AirPlay speaker.

Needs macOS 15.4 or later. Made and tested on an Apple silicon Mac. It is also built for Intel Macs, but has not been tried on one.

## Install (about 3 minutes)

1. Open the `.dmg` file and drag Homewide onto Applications.
2. Open it from Applications. macOS says it could not verify the app. Click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security**, scroll down to the line about Homewide and click **Open Anyway**. Enter your Mac password.
4. Allow **System Audio Recording** when asked. Without it the app cannot change the volume of other apps. The sound is not saved.
5. Click the new icon in the menu bar, at the top right of the screen.

macOS shows the warning because the app was not checked by Apple. You only do steps 2 and 3 once, not for updates.

## Permissions it may ask for later

- **Accessibility**: for the volume keys, and for connecting an AirPlay speaker from the menu.
- **Microphone**: to hear the short test sounds that measure how late each speaker is. It asks the first time two speakers play together.
- **Bluetooth**: asked at the first start, to connect paired speakers and headphones from the menu.
- **Automation**: asked the first time you use the playback buttons for Music or Spotify while another app is playing.
- **Notifications**: asked the first time there is something to tell, such as an update or a disconnected speaker.

## The menu

1. **Play on** at the top is for everything. **Single** plays on one speaker, **Multi** on every speaker you click.
2. Every app that plays has its own volume. Click the speaker name under the app to give it speakers of its own, or a boost. **Follow** goes back to the choice at the top.
3. The back, pause and forward buttons show only when they are sure to control that app.

## Browser tabs

Each tab can have its own speakers, volume and playback buttons.

1. Open **Settings** in the menu and turn on **Browser tabs**.
2. **Chrome, Brave or Edge:** open the browser's Extensions page and turn on Developer mode. Click **Show add-on** in Homewide, then drag the folder "Homewide Tabs" onto that page. **Safari:** first turn on **Safari > Settings > Advanced > Show features for web developers**, then **Developer > Allow unsigned extensions**. Safari forgets that choice each time it quits. After that click **Open Safari settings** in Homewide, tick Homewide Tabs and allow it on every website.
3. Click **Copy code** in Homewide's settings and paste the code into the page that Homewide Tabs opens in the browser. To see that page again, click the add-on's icon. The code keeps other programs from reading your tabs.
4. Reload the tabs that were already open. They now show under the browser in the menu.

Some sound cannot leave the browser: copy-protected music and films, live calls, and pages that play from another website. Homewide says so, and the tab keeps playing on the browser's speakers. A tab with its own speakers sounds a little later than its picture.

## Amazon Echo and Google speakers

They have no AirPlay, so they connect over Bluetooth. This has not been tried with a real one yet.

1. Say "Alexa, pair" or "Hey Google, pair Bluetooth" to the speaker.
2. On the Mac, open **System Settings > Bluetooth** and click **Connect** next to it. Next time you can connect it from the app's menu.
3. In the app's menu choose **Multi** and tick the speaker and your Mac.
4. Bluetooth sound can be late. The app plays soft test sounds for 13 seconds and corrects it. If you still hear an echo, press **Sync now**, or use **−** and **+** next to it.

## Good to know

- **One volume for all.** The volume keys, the on-screen slider and Control Center move every ticked speaker together and keep the balance between them. The sliders in the app's menu change one speaker only. A volume change made on the HomePod itself also moves the others.

- **No icon in the menu bar?** The menu bar may be full. Click the « arrow there, or quit another menu bar app.
- **An echo between two speakers?** The app syncs each new connection by itself. If you still hear one, pause other sound and press **Sync now** in the menu.
- **On a call?** The call app plays only on the Mac's chosen output until the call ends.
- **Video is slightly ahead of the sound on an AirPlay speaker.** AirPlay itself is late. For video, play on your Mac or headphones.
- **Sound jumps to the wrong speaker?** Open Settings > Speakers and drag the speaker you prefer to the top.
- **The original FineTune cannot run at the same time.** Both would change the same sound, so Homewide closes it.
- System Settings may flash for a moment while an AirPlay speaker connects.

## Updates

The app looks for a new version once a day. When there is one, an **Update** button appears at the top of its menu. Click it, then Install. To look right away: Settings > General > Check now.

## Something not working?

Open **Settings > Report**. Write what went wrong, click **Make report**, then **Share**, and send the file to the person who gave you the app. Do not post it in public. It holds the app's log, its crash reports, your settings and the names of your apps and speakers. Nothing is sent until you share it.

## Remove it

Quit it from its menu and drag it from Applications to the Bin.

## Licence

Homewide is a version of [FineTune](https://github.com/ronitsingh10/FineTune) by Ronit Singh, modified in December 2026. Both are free software under the GPL-3.0 licence, without warranty. You may use, change and share it under the same licence. The licence is inside the app (Settings > About), and the source code of every version is at https://github.com/devanshu219/homewide.
