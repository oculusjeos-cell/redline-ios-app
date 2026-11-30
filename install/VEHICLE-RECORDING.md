# Set up vehicle recording on iPhone

1. In **Settings > Vehicle recording**, choose the signal source below and save the name of the car. The app saves the name on this iPhone.
2. In iPhone **Settings > Apps > Redline > Location**, choose **Always** and enable **Precise Location**. If **Always** is missing, request background location from Redline first. Open Redline after setup.
3. A connection signal has to remain unopposed for 60 seconds to start a trip. A disconnect signal has to remain unopposed for 60 seconds to finish that vehicle trip. Reconnecting within 60 seconds keeps the current trip recording. Manual start and finish are available in the Dashboard.

## Bluetooth + Driving Focus

Use this for a named system Bluetooth connect signal, with Driving Focus turning off as the stop signal. The Focus signal can also be affected by manual Focus changes or another connected car.

1. In iPhone **Settings > Focus > Driving > While Driving**, choose **When Connected to Car Bluetooth**. Driving Focus changes how iPhone handles notifications. Verify while parked that it turns on for this car and turns off when the car disconnects.
2. Open **Shortcuts > Automation**. Add **Bluetooth**, select the exact paired car, and choose **Run Immediately**. In its actions choose **Record Redline Vehicle Signal** with **Bluetooth connected**. Enter the same vehicle name you saved in Redline.
3. Add **Wait** for 60 seconds. Add **Recheck Redline Vehicle Signal**. For its **Signal token**, choose the result of **Record Redline Vehicle Signal** from the variable picker.
4. Add a second automation for **Driving** Focus **When Turning Off**. Choose **Run Immediately** if offered. Add the same three actions, setting the first action to **Driving Focus turned off**. Use the same vehicle name in the first action.
5. Add a **Driving** Focus **When Turning On** automation with only **Record Redline Vehicle Signal**, using **Driving Focus turned on** and the same vehicle name. This signal cancels a pending Focus stop during the wait. Starting a trip still requires the selected car's Bluetooth connect automation.

Apple documents a Bluetooth connection trigger for a selected device. The Shortcuts Bluetooth trigger does not expose a paired-device disconnect. If Driving Focus stays on when the car disconnects, use CarPlay, the audio route mode, or manual finish. [Apple's Bluetooth and Focus triggers](https://support.apple.com/guide/shortcuts/apde31e9638b/ios) · [Driving Focus setup](https://support.apple.com/108384)

## CarPlay

If your car actually connects to Apple CarPlay, choose **CarPlay** in Redline. Create **CarPlay Connects** and **CarPlay Disconnects** automations in Shortcuts. Set both to **Run Immediately**. Use the same three actions above and pick **CarPlay connected** and **CarPlay disconnected** as the first action values. The system events apply to any CarPlay connection. The saved name matches the settings in the two Redline actions. [Apple's CarPlay triggers](https://support.apple.com/guide/shortcuts/apd8ebfc4e8e/ios)

## Bluetooth audio route

Choose **Bluetooth audio route** and use the active Bluetooth audio name shown in Redline, or type it exactly. Leave Redline open for the connection's 60-second wait. It can detect removal of that audio route while iOS lets the app run. Selecting a different audio output does not count as a confirmed disconnect. This mode observes the active audio route. A paired Bluetooth connection can remain active without that audio route. iOS does not launch Redline for an audio route change. [Apple's audio route documentation](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes)

## Verify while parked

With your iPhone unlocked and Redline open, connect for at least a minute and check that a vehicle trip started. Disconnect for less than a minute, reconnect, and check that the same trip is still recording. Then disconnect and wait at least a minute. Verify the trip appears once in **Trips**. Repeat once while locked if you plan to use it that way. Start a separate manual trip and confirm a vehicle signal leaves it recording.

iOS chooses when personal automations and background location can run. The Recheck action gives a delivered automation a second chance to process its pending signal after the wait. iOS can delay or skip automations, especially while the app is unavailable. Reopen Redline after a restart, force quit, or signing refresh and verify the status. Location loss can leave gaps in the route. Revoked permission or an old trip recovered after the app was terminated can interrupt it. Use manual recording until your phone and car pass the checks above. [Apple on background location](https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background) · [Apple on automatic Shortcuts](https://support.apple.com/guide/shortcuts/apd602971e63/ios)
