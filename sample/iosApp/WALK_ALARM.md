# Walk Alarm (iOS)

A wake-up alarm with **no snooze**. To turn it off you have to get up and either walk a set distance with the phone (measured by GPS along the path you walk) or scan a QR code you've put somewhere away from bed. You choose which for each alarm. When you've walked far enough, the app shows **"Good Morning :)"**.

Code: `iosApp/WalkAlarm/`. The original Alarmee library demo is still in the app, under **Library demo** (top right).

## Alarms

- Add as many alarms as you like with **+**. Each has its own time, days, label and way to turn it off: **Walking** (with a distance) or **Scan QR code**.
- **Days:** tap the day circles, or use **Every day**, **Weekdays**, **Weekends** or **Once**. A one-time alarm turns itself off after it rings.
- Tap an alarm to edit it, swipe left to delete it, and use the switch to turn it on or off.

## Scan QR code (instead of walking)

1. On the alarm list, open **Your QR code**, tap **Print or save**, and print it (or save the image and print it elsewhere).
2. Stick it somewhere away from bed, e.g. on the fridge downstairs.
3. Edit an alarm, set **Turn off by** to **Scan QR code**, and save.

When that alarm rings, tap **Scan code**. The app opens the camera, and only scanning that exact code turns the alarm off. Any other QR code is rejected. While you head to it, the alarm goes quiet when you're moving and rings again when you stop. If you haven't scanned within 2 minutes, it rings nonstop until you do.

GPS isn't used, so this works anywhere indoors. Keep a spare copy outside the bedroom (e.g. emailed to yourself): if the code is lost while an alarm is ringing, nothing else turns that alarm off. **Make a new code** stops the old printout from working.

## It never stops until you're up

Once an alarm rings, nothing but walking the distance or scanning the code turns it off:

- **Stop** on the alarm only silences it for 15 seconds.
- **A safety net of system alarms is booked in advance**, starting right after the next alarm: every 3 minutes for the first hour, then every 10 minutes for 4 more hours. These ring even if the app is force-quit, killed or crashed. Every time the alarm rings or you press Stop, the app pushes the net forward again, so it always reaches hours past the last ring.
- **On the walk screen** the app rings by itself whenever you stop moving, and turns the volume all the way up while ringing. iOS doesn't let apps do this officially: it uses a hidden volume control, which is fine for an app you install yourself but could be rejected on the App Store. It also vibrates.

The only ways to end it without walking are things no app can block: powering off the phone, deleting the app, or turning off its Alarms permission in Settings.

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

The distance can be 20 to 500 m per alarm. **Test: ring in 10 seconds** runs the whole flow end to end, safety net included.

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
5. In the app, add an alarm with **+** and allow **Alarms**. The first time an alarm rings, allow **Location** (and make sure **Precise** is on) for walking alarms, or **Camera** for scan alarms.

## Limits

- **GPS indoors is weak.** To keep GPS drift from counting as walking, fixes worse than ±50 m are ignored, moves smaller than the GPS uncertainty don't count, and jumps faster than 7 m/s are thrown out. The walk screen shows the signal strength. Head toward a window or outside.
- The distance tracking follows the approach of [iOS-Open-GPX-Tracker](https://github.com/merlos/iOS-Open-GPX-Tracker). No code was copied from it; it's GPL-3.0.
- Turning off the alarm or location permission in Settings, or deleting the app, stops the alarm. No iOS app can prevent that.
- The in-app alarm plays through the silent switch but can't raise the phone's volume. If the volume is all the way down, you only get the vibration. iOS doesn't let apps change the system volume.
- If you allow only approximate location, the walk can't be measured until you allow precise location.
