# Walk Alarm (iOS)

A wake-up alarm with **no snooze**. To turn it off you have to get up and walk a set distance with the phone, measured by GPS along the path you walk. When you've walked far enough, the app shows **"Good Morning :)"**.

Code: `iosApp/WalkAlarm/`. The original Alarmee library demo is still in the app, under **Library demo** (top right).

## How it behaves

| You do this | What happens |
|---|---|
| The alarm rings | A full AlarmKit alarm: it rings through silent mode and Focus and shows on the lock screen. Buttons: **Start walking** and **Stop**. No snooze. |
| Tap **Stop** | It rings again 15 seconds later. Stop never turns it off. |
| Tap **Start walking** | The app opens (unlock first) and keeps ringing until you start moving. A live map shows your path and the GPS signal strength. The screen stays on. |
| Keep moving | The alarm stays quiet. |
| Stand still for 8 seconds | It rings again (and vibrates). |
| Move without gaining distance for 90 seconds (shaking the phone in bed, pacing on the spot) | It rings again, even though you're moving. |
| Close the app or it gets killed | A backup system alarm rings 3 minutes after the last 10 m of progress. |
| Walk the full distance (default 50 m) | All pending re-rings are cancelled and a full-screen **"Good Morning :)"** appears. The daily alarm stays on for tomorrow. |

You can change the distance from 20 to 500 m. **Test: ring in 10 seconds** runs the whole flow end to end.

## Requirements

- An iPhone on **iOS 26 or later**. AlarmKit doesn't exist on older iOS.
- **Xcode 26 or later** on the Mac.
- JDK 21. Gradle downloads it automatically if it's missing. The Kotlin part of the app builds inside Xcode's "Compile Kotlin Multiplatform" build step.

## First run on the Mac

```bash
git clone -b walk-to-dismiss https://github.com/plutobox/alarmee.git
cd alarmee
open sample/iosApp/iosApp.xcodeproj
```

In Xcode:

1. Select the **iosApp** target, then **Signing & Capabilities**. Set **Team** to your own Apple ID / team.
2. Change the **Bundle Identifier** to something unique, e.g. `com.yourname.walkalarm`. Do the same for the **AlarmeeNotificationService** target, keeping it as `<your app id>.AlarmeeNotificationService`.
3. **Free Apple ID (no paid developer account):** remove the **Push Notifications** capability from the iosApp target. Free accounts can't sign it, and the walk alarm doesn't need it.
4. Plug in the iPhone, select it as the run destination, and press **Run**. The first time, approve the developer profile on the phone: Settings > General > VPN & Device Management.
5. In the app: tap **Turn alarm on**, then allow **Alarms**. When the walk screen first opens, allow **Location** and make sure **Precise** is on.

## Limits

- **GPS indoors is weak.** To keep GPS drift from counting as walking, fixes worse than ±50 m are ignored, moves smaller than the GPS uncertainty don't count, and jumps faster than 7 m/s are thrown out. The walk screen shows the signal strength. Head toward a window or outside.
- The distance tracking follows the approach of [iOS-Open-GPX-Tracker](https://github.com/merlos/iOS-Open-GPX-Tracker). No code was copied from it; it's GPL-3.0.
- Turning off the alarm or location permission in Settings, or deleting the app, stops the alarm. No iOS app can prevent that.
- The in-app alarm plays through the silent switch but can't raise the phone's volume. If the volume is all the way down, you only get the vibration. iOS doesn't let apps change the system volume.
- If you allow only approximate location, the walk can't be measured until you allow precise location.
