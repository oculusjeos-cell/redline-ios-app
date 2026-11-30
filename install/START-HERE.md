# Install Redline on your iPhone from Windows

You need the `Redline.ipa` file, a USB cable, your iPhone, and a free Apple Account. If the IPA is missing, download **Redline-iPhone** from the newest successful build while signed into GitHub and extract it on Windows. [iOS build](https://github.com/oculusjeos-cell/redline-ios-app/actions/workflows/ios.yml)

## Update an existing Sideloadly installation

1. In Redline, tap **Settings > Export backup** and save the file outside the app.
2. Connect and unlock your iPhone. Drag the new `Redline.ipa` into Sideloadly and click **Start** with the same Apple Account and unchanged bundle identifier settings you used for the existing app. Leave the existing Redline installed so iOS updates it in place.
3. Open Redline and check your trip history. **Map** is the first tab. Enable **Precise Location** for road matching and turn-by-turn guidance. If iOS says **Untrusted Developer**, go to **Settings > General > VPN & Device Management**, open your matching developer profile, and follow the trust prompt. Developer Mode is a separate setting. [Sideloadly setup and refresh](https://sideloadly.io/faq)

## First install

1. Follow AltStore's [Windows setup](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) to install AltServer and the Apple components it calls for. Use the downloads linked by AltStore. If you already use AltStore Classic on this Windows PC, skip to step 4.
2. Start AltServer. Connect and unlock the iPhone, choose **Trust** if asked, then choose **Install AltStore** and your iPhone from the AltServer tray menu. Enter your Apple Account directly into AltServer if prompted.
3. On the iPhone, follow AltStore's steps for trusting your developer app and enabling **Developer Mode**. Developer Mode requires a restart and confirmation after unlocking. [Apple Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
4. Move `Redline.ipa` to the iPhone's **Files** app using your preferred file-transfer method. Keep the iPhone connected to Windows and AltServer running. In **AltStore Classic > My Apps**, tap **+**, select `Redline.ipa`, and finish the install. [AltStore install and refresh](https://faq.altstore.io/altstore-classic/your-altstore)
5. Open Redline. For automatic recording, open its **Settings** tab, turn on **Automatic detection**, allow location, then grant **Always** with **Precise Location** enabled in iOS Settings. Allow **Motion & Fitness** when offered. Leave Background App Refresh enabled for Redline when available. For manual recording, grant While Using and start the drive before locking the phone.

### Direct USB alternative

To install directly over USB and skip transferring the IPA to Files, [Sideloadly](https://sideloadly.io/) documents direct USB installation. Follow its Windows requirements, drag `Redline.ipa` into Sideloadly, select the connected iPhone, and start signing with your Apple Account. Use default signing settings and keep the package unmodified. Enable automatic refresh if you want Sideloadly to renew it when your iPhone is reachable. Stick with the same installer and account for subsequent updates to preserve the signed identity. [Sideloadly setup and refresh](https://sideloadly.io/faq)

## Refresh and update

- A Personal Team profile is valid for seven days. Refresh before expiry in **AltStore Classic > My Apps > Refresh All**, with AltServer running and the iPhone on USB or on the same network with Wi-Fi syncing enabled. If it expires, try refreshing before deleting any app. [Apple free-provisioning limits](https://developer.apple.com/help/account/basics/about-your-developer-account) · [AltStore refresh](https://faq.altstore.io/altstore-classic/your-altstore)
- Before updating, use **Redline > Settings > Export backup** and save the file outside Redline. Keep AltStore's experimental **Randomize Bundle IDs** off. Install the new IPA with the same Apple Account, directly over Redline. A different signed app identity can appear as a new installation with an empty library. If that happens, keep the earlier copy until you export a backup and restore it in the new copy. [AltStore release notes](https://github.com/altstoreio/FAQ/blob/main/release-notes/altstore.md)

## First road test

1. While parked, open Redline and start a manual trip. Lock the iPhone and leave Redline in the background while driving. After parking, finish the trip and confirm the time, mileage and route include the locked portion.
2. For an automatic test, open Redline, confirm **Automatic detection armed**, set the phone down, lock it, and drive. After parking, allow several minutes for the stop to register. Inspect the trip and check how much of the beginning was captured.
3. Export a backup. After any later app update, check that the recorded trip remains visible. After force-quitting, a reboot, or a signing refresh after expiry, reopen Redline before relying on it again.

To start and finish recording using vehicle signals, follow the [vehicle recording setup](VEHICLE-RECORDING.md).

GitHub verifies the device binary and background-location bundle declaration before packaging. Apple lists Background Modes for free developer accounts. AltStore's signing code preserves the existing Info.plist entries while setting the signed bundle identifier. The first locked-phone check verifies your installed build, permissions, and iOS background delivery. [Apple's iOS capability matrix](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) · [AltStore signing source](https://raw.githubusercontent.com/altstoreio/AltStore/develop/AltStore/Operations/ResignAppOperation.swift)

For guidance, start a short route while parked, then listen for a turn prompt with the phone locked. Check **Alerts only** and **Mute** on later drives. The app requests background location and uses playback audio during spoken prompts. The built IPA declares both modes. iOS permission, reception, audio output, and process lifetime affect what continues after locking.

To verify the downloaded file in PowerShell, run `Get-FileHash .\Redline.ipa -Algorithm SHA256` in its folder and compare the value with `Redline.ipa.sha256`.
