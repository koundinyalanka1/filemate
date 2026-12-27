# Filemate

[![Native builds](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml/badge.svg)](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml)

Filemate is a local file manager for Android, iOS, Linux, macOS and Windows. It uses Flutter and manages local files offline. No account or sync service is required.

![Filemate Home with file categories, folders and recent documents](docs/desktop.png)

## Get started

Choose **New → Import files** to bring in files from the system picker, or create a folder or text file. Android, iOS and macOS hide your files from new apps, so Filemate asks for access on first launch. On iOS and desktop, **Open folder** switches the library to a directory you choose. Use the menu in the top left to reach settings and storage on smaller screens.

- **Find** files by typing part of a name. Search starts in the current folder or view. Home searches the entire library. Results appear while Filemate is still looking. Choose **Show more** at the end of a list that is longer than 10,000 items.
- **Organize** files in a list or grid. Sort by name, date, type or size. Star important items to keep them together.
- **Select** with a long press, Ctrl-click, Command-click or the three-dot menu. Choose **Copy** or **Cut**, navigate to a destination and choose **Paste here**. New copies receive a numbered suffix if the name is taken.
- **Open** pictures, PDFs, music and videos in Filemate. DOCX, PPTX, XLSX and OpenDocument files have a text preview. Edit UTF-8 text and code up to 1 MiB with Find, Undo and Redo. Filemate checks for changes on disk before saving. Use **Open externally** for other formats or full-fidelity layout.
- **Compress** files or folders into a ZIP. **Password ZIP** creates an AES-256 encrypted copy. Entry names remain visible and originals stay in place. Extract ZIP or TAR archives directly. Opening unencrypted RAR or 7z archives requires a compatible native libarchive library, such as libarchive.so.13 on Linux or the system library on macOS. Windows needs a matching archive.dll beside the executable. The mobile packages do not bundle libarchive.
- **Restore** deleted files from Trash, or use **Undo** immediately. Trash lives in the library’s hidden `.filemate-trash` folder and continues to use disk space. Emptying it permanently removes the items. Back up important data before testing.

<p align="center">
  <img src="docs/phone.png" width="310" alt="Filemate with compact navigation in light mode">
  <img src="docs/phone-dark.png" width="310" alt="Filemate with compact navigation in dark mode">
</p>

The screenshots show the Linux release with a sample library at desktop and phone widths. The app reads the files on your device.

## Split view

Open **Split view** in the sidebar. Use the plus menu on each side to open local folders, network locations, cloud accounts or Android devices in tabs. On narrow screens, switch sides to see the other folder. Drag items across the divider or select them and use the copy button. Keep a local folder on one side.

**Queue** tracks progress, rate and estimated time for transfers with known sizes. Pause and resume large local copies between chunks. Remote transfers pause between files. Retry resumes at the first unfinished item. Finish or cancel the queue before closing Split view. The queue lasts for this session.

**Compare and sync** offers two operations.

- **Two-way sync** previews missing items in both directions, including hidden files. Review the arrows, then choose **Queue copies**. Conflicting versions remain in place for manual review. Sync never propagates deletions. Run it again to pick up new files.
- **Find matching files** checks nonempty files across locations using size and SHA-256. A remote comparison can temporarily download entire files. Results are read-only.

## File tools

Select several items and choose **Bulk rename**. Preview the result of changing the template or replacing text. **{name}** uses the original stem, **{n}** adds a sequence number and **{ext}** includes the extension and dot. Filemate rejects collisions. The last 40 rename actions can be undone or redone while that library stays open.

Use **Tags & color** to label files and recolor folders. **File tools → Advanced search** combines name, extension, size, modification date, UTF-8 text and tag filters. Search covers up to 100,000 entries and returns up to 1,000 matches. Tags, colors and the accent preference are local to the app. Choose **Verify SHA-256** to calculate a file digest and compare it with a trusted value.

## Private vault

Open **Private vault** to set a password of at least 12 characters. Select files and choose **Copy to vault**. The original files stay in place. Check the encrypted copies before deciding what to do with the originals. Open the vault to export a decrypted copy to the current folder or permanently delete a vault entry.

The app uses PBKDF2-HMAC-SHA256 with 600,000 iterations to protect a random vault key. AES-256-GCM protects names, sizes and file chunks. Encrypted file lengths still reveal approximate sizes. There is no password reset. Uninstalling the app or clearing app data may destroy the vault.

Optional app lock covers the interface at startup and when the app enters the background or is hidden. It does not encrypt ordinary files or stop active transfers. Device authentication is optional where the OS supports biometrics or Windows Hello. Enabling it stores the password-derived key in platform secure storage and gates access with local authentication. Use the vault password on Linux or when device authentication is unavailable.

## Storage & cleanup

Open **Storage & cleanup** in the sidebar or tap the pie chart on Home on a smaller screen. The top bar shows available and total space on the drive where the library lives, when the operating system reports it. The ring shows the file sizes in the selected library, including recoverable files in Trash. Choose a category to filter by name and review the largest files first.

<p align="center">
  <img src="docs/storage.png" width="590" alt="Storage breakdown with file counts, sizes, percentages and cleanup shortcuts">
  <img src="docs/storage-dark.png" width="228" alt="Storage and cleanup on a narrow screen in dark mode">
</p>

The screenshots use sample files and simulated drive capacity.

| Review | What Filemate shows |
| --- | --- |
| Old temp files | Files ending in `.tmp`, `.temp`, `.part`, `.crdownload` or `.download` last modified at least seven days ago. Check for unfinished downloads before moving them. Newer temporary files are protected in the dashboard. |
| Duplicate files | On request, Filemate computes SHA-256 hashes of same-size files and offers extra copies for review. It keeps the oldest match, using path order to break ties. It compares contents again before moving a copy. Empty and temporary files are excluded. |
| Large files | Files of 100 MiB or more, excluding temporary files and Trash. |
| Empty folders | Folders without any children, including hidden items. Filemate checks again before removal. |
| Similar photos | A visual estimate using a difference hash and average color. Review the two images before selecting a candidate. The scan considers up to 2,500 images, skipping unsupported images, animations, files over 24 MiB and images over 20 megapixels. |
| Screenshots and downloads | Suggested items last modified at least 30 days ago. Modification time cannot tell when you last used a file. |
| Review Trash | Restore individual items or permanently delete them after confirmation. **Empty trash** affects the entire library’s Trash, including earlier deletions. |

The **Folder map** groups files by top-level folder. Choose a rectangle to review its files. **Usage history** keeps the latest total per scan day for up to 30 days on this device. Filemate warns when reported drive space falls below 10% on opening a library or its dashboard.

**Settings → Automatic Trash cleanup** is off by default. Enable 7, 30 or 90 days for the current library to permanently remove expired Trash entries when you open it. This includes items already in Trash.

Nothing is selected automatically. Choose the files to remove, review the count and size, then confirm **Move to Trash**. Moving files to Trash keeps them on the drive. To reclaim space, review Trash and permanently delete only what you no longer need.

Storage analysis runs locally in a background worker. It respects **Show hidden files** for active files, skips symbolic links, and reports partial totals if an entry is unavailable or the scan reaches 250,000 entries. Select a smaller folder to inspect it separately. The scan counts logical file lengths, so links to the same data, compression and sparse files can affect how much disk space you recover. Filemate only measures locations it can access. It does not clean system caches or other apps’ private data.

## Copy, cut and paste

Use the selection toolbar or the keyboard shortcuts below. Filemate’s clipboard travels with you between folders and libraries. Copy stays available for repeated pastes. Use the × to clear it. Cut moves items only when you paste.

Local copies use up to three concurrent native file copies in a background worker. Filemate stages each item before publishing it. Same-drive moves use a rename. Across drives, Filemate checks the file contents and moves the original into the source library’s Trash. That keeps the source recoverable and uses space until you empty Trash. **Stop** lets in-flight file operations finish and stops pending work. Completed items stay in place.

## Quick share

Select one or more files and choose **Quick share** from the toolbar or menu. Choose **Share folder nearby** on a folder to allow read-only browsing, or compress it to ZIP for the system share sheet.

- **System sharing** opens the Android share sheet for Quick Share and other apps, the Apple share sheet for AirDrop, or Windows sharing. Availability depends on the device and installed software.
- **Nearby devices** offers the selected files to another Filemate user on your local network. The recipient pairs by QR code, invitation link or an eight-digit code. See [Nearby on Wi-Fi](#nearby-on-wi-fi).
- **Bluetooth transfer** hands files to the Android Bluetooth activity, macOS Bluetooth File Exchange, or a supported Linux tool such as Blueman when present. Windows opens its Bluetooth wizard, where you choose the recipient and file. iOS uses AirDrop for nearby transfers. Android Bluetooth staging copies are kept in the app cache and cleaned up on later sends after a day.
- **Share by QR code** starts a read-only download page on a private IPv4 address. Keep the sender open and scan the code from a device on the same trusted Wi-Fi network. Anyone who obtains the link and can reach this address can download the selected files over unencrypted HTTP. The link expires after ten minutes. Closing the dialog or selecting **Stop sharing** shuts down the server, including active downloads. You may need to allow local network access.

## Network locations

### Nearby on Wi-Fi

Open **Network locations** from the sidebar or menu. **Nearby on Wi-Fi** listens for file services advertised on the local network while this window is open. Choose a host to connect. Use refresh after switching networks.

| What appears | How to connect |
| --- | --- |
| Filemate | On the sender, select files and choose **Quick share → Nearby devices**. On the receiver, select the sender, compare the displayed certificate key with the sender and enter the eight-digit code. Download a file or select several and copy them to a local folder. |
| WebDAV or WebDAV · TLS | Select a host to fill in the folder URL. Review the server and path, add credentials if needed and choose **Connect**. |
| SMB | Check the address and connect inside Filemate or use your system handler. Your system file manager may send saved credentials. |

<p align="center">
  <img src="docs/nearby.png" width="295" alt="Network locations showing nearby Filemate, WebDAV and SMB services">
  <img src="docs/pair.png" width="295" alt="Filemate receiver asking for the code on the sender's screen">
</p>

These earlier screenshots use simulated services in a narrow desktop window. Current versions also display the sender’s certificate key.

**Use a trusted network.** Filemate advertises the sender’s service name and endpoint. The code, download link and filenames stay out of the advertisement. The code works once, and five incorrect attempts disable pairing for that share. Filemate pairs over TLS and checks the sender’s certificate fingerprint. Verify the displayed key on first use, or scan the sender’s QR code in **Network locations**. You can remember a sender and later forget them in **Trusted devices**. Remembered senders still need a fresh invitation. The separate browser-compatible **Share by QR code** option uses unencrypted HTTP.

Use **Send clipboard** to share text with one recipient after confirmation. **Share folder nearby** gives one paired recipient read-only access to the visible files under the selected folder. Keep the sender open. **Stop sharing** or closing the window ends active downloads, and the share expires after ten minutes.

Some systems allow file names that others refuse. The receiver lists and saves those files with `_` in place of the refused parts, so `a:b.txt` becomes `a_b.txt`. Names that are too long are shortened.

**If a device is missing**, check that both devices are on the same local network, allow local network access and enable file sharing on the host. Discovery uses Bonjour (mDNS/DNS-SD) for Filemate, WebDAV and SMB on private or link-local IPv4 addresses. Linux requires Avahi for discovery. Guest Wi-Fi, client isolation, VPNs and firewalls can block discovery or direct connections. Hosts that do not advertise a supported service will not appear. Try a QR link, a mounted drive or a manual WebDAV address.

### Servers and cloud storage

Use **SMB** to open a share inside Filemate. Signing is enabled and encryption is on by default. **SFTP** needs a password and the SHA-256 host key fingerprint from the server owner. Check this value independently before signing in.

**Cloud storage** connects to Google Drive, OneDrive or Dropbox with a short-lived OAuth access token for the account. Use the minimum file permissions you need. Filemate keeps the token in memory for the session. Browser sign-in and automatic token refresh are not configured. Browse folders, create directories and copy ordinary files in either direction. Cloud deletion and moves are disabled. Export Google-native documents before copying them. The current single-request upload limits are 250 MB for OneDrive and 150 MB for Dropbox. On Apple devices, choose iCloud Drive through the system file or folder picker.

### Manual WebDAV connection

Enter the full WebDAV folder URL, including the path to your account’s files. Use HTTPS for username and password authentication. Servers using two-factor login may require an app password. Anonymous HTTP is supported where the OS allows it. Filemate saves only the folder address if you enable **Remember this address**. Credentials are held in memory for the connection and its clipboard.

Browse folders, download individual files or use the clipboard in both directions. An account needs write permissions for uploads and moves. On desktop, **Open a mounted drive** uses the OS picker for already-connected SMB shares and NAS folders.

## Android connections and camera backup

Desktop Filemate monitors the local Android Platform Tools server. On Windows and Linux, start that server and authorize the computer on the phone. macOS also supports MTP without enabling debugging. For Wi-Fi, use Android’s **Wireless debugging** and pair and connect with Platform Tools first. An authorized wireless connection appears under ADB with a Wi-Fi label.

To back up photos, open a destination folder, connect the authorized phone over USB, then choose **File tools → Android camera backup** and select its serial. On each connection while Filemate is running, the app copies new photos and videos under DCIM. Existing names are skipped. It does not remove files from the phone. Return to the same menu to disable backup.

### Android USB on macOS

Open Filemate on your Mac and connect your unlocked Android phone with a USB data cable. Allow the accessory if macOS asks. Filemate checks at launch, on resume and every two seconds while open. Choose **Browse** in the connection notice or open **Android USB** in the sidebar. You can also open the browser before plugging in the phone.

![Android files in Filemate with the MTP tab selected](docs/android-usb.png)

The screenshot shows the browser with a simulated phone. Switch tabs to use either connection.

| Connection | Setup | What you can browse |
| --- | --- | --- |
| MTP | Choose **File transfer** in the phone’s USB notification and allow access. Close other apps using MTP. USB debugging can stay off. | Volumes shared by the phone, including an SD card when exposed |
| ADB | Install [Android SDK Platform Tools](https://developer.android.com/tools/releases/platform-tools) on the Mac. Start the local server with `adb start-server` if it isn’t already running. Enable USB debugging on the phone and approve the Mac’s key only if you trust it. | Shared storage under `/sdcard` with the permissions granted by Android |

Filemate reads the local ADB server on `127.0.0.1:5037`. It updates the view when the phone authorizes the Mac or disconnects. If multiple devices are available, choose one under **Android files**. MTP and ADB list their own devices independently.

Open a local folder first. In the Android browser, use the download icon to copy a file there, or select files and folders with the circles beside their names. Choose **Copy** or **Cut**, then **Paste on Mac**, or navigate on the phone and choose **Paste here**. To upload, copy or cut local items first, open the phone and paste in the destination folder.

Moves within a phone use its own move operation. Some devices do not support it. ADB uploads use the sync protocol, with scoped shell v2 operations for publishing, creating folders, moving and removing individual items. Both transports respect the phone’s access restrictions.

When cutting between a local folder and an Android or network location, Filemate reads the transferred data back and checks the contents before retiring the original. Local originals go to Trash. Remote originals are removed from their source after verification and are not in Filemate’s Trash. Keep backups. A failed or interrupted operation can leave partial uploads or both copies. Copying within a remote location uses local temporary storage.

A charging-only cable or USB mode may leave the phone invisible to macOS. If storage is locked or another app holds the MTP session, unlock the phone, close the other app and use **Try again**. Some cameras use the same USB interface as MTP and can appear as USB devices.

## Storage and access

| Platform | Where files live |
| --- | --- |
| Android | Asks for **All files access** and then opens shared device storage. Until you allow it, Filemate shows its own app storage. **Switch storage** moves between them. Android keeps `Android/data` and `Android/obb` private to other apps. Import and share work without granting broad storage access. |
| iOS | Asks you to choose a folder on the device or in iCloud Drive and reopens it on later launches. Until then it uses Filemate’s Documents directory, available in Apple Files under **On My iPhone** or **On My iPad**. Use the picker to import and the share sheet to export. Other apps’ private directories are inaccessible. |
| Linux and Windows | Starts in the current user’s home folder. **Open folder** selects another folder or drive. |
| macOS | Asks for a folder, starting with your home folder, and reopens it on later launches. macOS may also ask about Desktop, Documents and Downloads. Until you allow a folder, Filemate shows its sandboxed Documents directory. Scans stay out of your Library folder and Photos, Music and TV libraries. Open one to look inside. |

To go back to Filemate’s own folder on iOS or macOS, choose **Settings → Use Filemate’s own folder**.

**If a folder is locked**, choose **Allow access** beside it. Opening a locked file asks too. Filemate shows the system’s own prompt where there is one. On Windows, File Explorer asks. On macOS and Linux, Filemate can switch your read permission back on for items you own. On Linux, an administrator can approve read access to another account’s item. This needs `pkexec` and `setfacl`. These changes stay on the item after you close Filemate.

**Recent** shows modification times. Home counts and category sizes cover every file Filemate can read in the open library. In a large library they keep growing until the bar at the top stops. Enable **Show hidden files** in Settings to include dotfiles and, on macOS, your Library folder. Refresh after external changes. Filesystem permissions still apply.

ZIP extraction rejects links, unsafe paths, more than 10,000 entries and declared output over 2 GiB.

## Desktop shortcuts

| Action | Keys |
| --- | --- |
| Search | Ctrl + K or Ctrl + F |
| Create folder | Ctrl + Shift + N |
| Select all files in the list | Ctrl + A |
| Copy, cut, paste | Ctrl + C, X, V |
| Rename | F2 |
| Undo or redo a rename | Ctrl + Z or Ctrl + Shift + Z |
| Advanced search, split view, storage, file tools | Ctrl + Shift + F, D, S, T |
| Move to Trash | Delete |
| Back, forward | Alt + Left, Right |
| Refresh | F5 |
| Clear selection, search or transfer | Escape |

Use Command in place of Ctrl on macOS. Right-click an item to open its action menu. Change the four tool shortcuts under **File tools → Keyboard shortcuts**.

## Build and test

Install [Flutter 3.50.3](https://docs.flutter.dev/install/archive) and the native toolchain for your platform. Run `flutter doctor` to check the setup.

```sh
git clone https://github.com/koundinyalanka1/filemate.git
cd filemate
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter devices
flutter run
```

| Target | Build command | Requirements |
| --- | --- | --- |
| Linux | `flutter build linux --release` | Clang, CMake, Ninja, pkg-config, GTK 3, libsecret, libmpv and mimalloc development packages. Install libarchive for 7z and RAR extraction. |
| Windows | `flutter build windows --release` | Windows with Visual Studio and Desktop development with C++ |
| macOS | `flutter build macos --release` | Xcode, CocoaPods for the video plugins and network access for the first build |
| Android | `flutter build apk --debug` | Android SDK 36 and JDK 21 |
| iOS Simulator | `flutter build ios --simulator --debug --no-codesign` | macOS with Xcode and an installed simulator runtime |

[GitHub Actions](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml) checks all five targets when app code changes. Open a run to download its successful builds for seven days. Keep the desktop binaries, libraries and data files together. On Linux, extract the inner tarball and run `./bundle/filemate`.

These are development builds. The Android APK uses debug signing. The iOS artifact runs in Simulator. Device installation and store distribution require your own signing configuration. Review Android’s All files access requirements before Google Play submission.

### Run on a Mac

After `flutter pub get --enforce-lockfile`, run `flutter run -d macos` for development. To launch the release build, run these commands from the project root.

```sh
flutter build macos --release --no-pub
open build/macos/Build/Products/Release/Filemate.app
```

You can drag `Filemate.app` into Applications. On first launch, choose **Continue**, then **Allow** to browse your home folder.

Local builds use ad hoc signing and the Mac’s login keychain. For a team-signed build, open `macos/Runner.xcworkspace`, select a signing team for Runner and enable **Keychain Sharing** for the [data protection keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains). Switching between these builds changes the nearby sharing identity. Keep your vault password so you can set up biometric unlock again.

## Source guide

- [Filesystem and Trash](lib/library.dart) implement path checks, staged copies, editing and recovery.
- [Archive handling](lib/archives.dart), [vault encryption](lib/vault.dart) and [file tools](lib/organize.dart) handle local transformations.
- [Transfer queue](lib/desk.dart) and [folder comparisons](lib/sync.dart) work across local and remote folders.
- [File servers](lib/servers.dart) and [cloud providers](lib/cloud.dart) implement network storage.
- [Browser state](lib/browser.dart) handles navigation, indexing, sorting and background jobs.
- [Access requests](lib/access.dart) reopen allowed folders and unlock refused items on each platform.
- [Storage analysis](lib/storage.dart) measures files and verifies cleanup selections for the [storage dashboard](lib/storage_view.dart).
- [Discovery](lib/discovery.dart) listens for local file services. The [sender](lib/nearby.dart) and [receiver](lib/peer.dart) handle temporary shares.
- [Views](lib/views.dart), [actions](lib/actions.dart) and [design](lib/design.dart) implement the responsive interface.
- [Tests](test) use temporary directories for real file operations and cover phone, tablet and desktop layouts.

Inter is bundled under the [SIL Open Font License](assets/Inter-OFL.txt). Icons use [Lucide](https://lucide.dev/license). The Filemate mark is in [assets/filemate.svg](assets/filemate.svg).

### Mac USB dependencies and checks

The Xcode build runs [build.sh](macos/usb/build.sh) to fetch, verify and build [libusb 1.0.29](https://github.com/libusb/libusb/releases/download/v1.0.29/libusb-1.0.29.tar.bz2) and [libmtp 1.1.22](https://github.com/libmtp/libmtp/releases/download/v1.1.22/libmtp-1.1.22.tar.gz) from the upstream source releases. Both are dynamically linked. Their LGPL licenses are packaged under `Filemate.app/Contents/Resources/USB`. The app stays sandboxed, with USB and outgoing connection entitlements. Android Platform Tools are installed separately.

The Mac CI job loads the packaged libraries and checks discovery, then runs a simulated phone through the C bridge and Dart bindings. The Flutter suite covers hot-plug changes, stale results, authorization and transfers against a local ADB test server. These checks do not exercise a physical USB cable or a particular phone’s firmware.

For a hardware check, connect a phone before launch and again with the Android browser open. Browse MTP with debugging off. Then start ADB, accept the phone prompt and switch tabs. Copy a known file through each path, compare its contents and unplug while viewing a folder. Confirm the listing clears and reconnecting shows the device again.
