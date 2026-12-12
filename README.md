# Filemate

[![Native builds](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml/badge.svg)](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml)

Filemate is a local file manager for Android, iOS, Linux, macOS and Windows. It uses Flutter and works offline. No account or sync service is required.

![Filemate Home with file categories, folders and recent documents](docs/desktop.png)

## Get started

Choose **New → Import files** to bring in files from the system picker, or create a folder or text file. On desktop, **Open folder** switches the library to a directory you choose. Use the menu in the top left to reach settings and storage on smaller screens.

- **Find** files by typing part of a name. Search starts in the current folder or view. Home searches the entire library. Choose **Scan more** to extend a large search.
- **Organize** files in a list or grid. Sort by name, date, type or size. Star important items to keep them together.
- **Select** with a long press, Ctrl-click, Command-click or the three-dot menu. Choose **Copy** or **Move**, navigate to a destination and choose **Paste here**. New copies receive a numbered suffix if the name is taken.
- **Open** pictures to zoom in. Edit UTF-8 text up to 1 MiB. Filemate checks for changes on disk before saving. Other file types open through an installed app.
- **Compress** one or more items into a ZIP beside the first selected item. Extract a ZIP into a new folder next to it.
- **Restore** deleted files from Trash, or use **Undo** immediately. Trash lives in the library’s hidden `.filemate-trash` folder and continues to use disk space. Emptying it permanently removes the items. Back up important data before testing.

<p align="center">
  <img src="docs/phone.png" width="310" alt="Filemate with compact navigation in light mode">
  <img src="docs/phone-dark.png" width="310" alt="Filemate with compact navigation in dark mode">
</p>

The screenshots show the Linux release with a sample library at desktop and phone widths. The app reads the files on your device.

## Android USB on macOS

Open Filemate on your Mac and connect your unlocked Android phone with a USB data cable. Allow the accessory if macOS asks. Filemate checks at launch, on resume and every two seconds while open. Choose **Browse** in the connection notice or open **Android USB** in the sidebar. You can also open the browser before plugging in the phone.

![Android files in Filemate with the MTP tab selected](docs/android-usb.png)

The screenshot shows the browser with a simulated phone. Switch tabs to use either connection.

| Connection | Setup | What you can browse |
| --- | --- | --- |
| MTP | Choose **File transfer** in the phone’s USB notification and allow access. Close other apps using MTP. USB debugging can stay off. | Volumes shared by the phone, including an SD card when exposed |
| ADB | Install [Android SDK Platform Tools](https://developer.android.com/tools/releases/platform-tools) on the Mac. Start the local server with `adb start-server` if it isn’t already running. Enable USB debugging on the phone and approve the Mac’s key only if you trust it. | Shared storage under `/sdcard` with the permissions granted by Android |

Filemate reads the local ADB server on `127.0.0.1:5037`. It updates the view when the phone authorizes the Mac or disconnects. If multiple devices are available, choose one under **Android files**. MTP and ADB list their own devices independently.

Open a local destination folder first. In the Android browser, navigate folders, filter by filename and use the download icon to copy an individual file to that folder. The footer shows where it will go. Copies keep both files when a name is taken. Phone access is read-only.

A charging-only cable or USB mode may leave the phone invisible to macOS. If storage is locked or another app holds the MTP session, unlock the phone, close the other app and use **Try again**. Some cameras use the same USB interface as MTP and can appear as USB devices.

## Storage and access

| Platform | Where files live |
| --- | --- |
| Android | Starts in app storage. **Switch storage** requests access to shared device storage. Android still restricts protected paths. Import and share work without granting broad storage access. |
| iOS | Uses Filemate’s Documents directory, available in Apple Files under **On My iPhone** or **On My iPad**. Use the picker to import and the share sheet to export. Other apps’ private directories are inaccessible. |
| Linux and Windows | Starts in the current user’s home folder. **Open folder** selects another folder or drive. |
| macOS | Starts in the sandboxed Documents directory. **Open folder** grants access to a selected directory for the session. |

**Recent** shows modification times. Home counts, file sizes and category totals reflect the current scan. Recursive scans start at 5,000 entries and skip symbolic links. Enable **Show hidden files** in Settings to include dotfiles. Refresh after external changes. Filesystem permissions still apply.

Copying works between libraries. Moves use the filesystem’s rename operation. If a drive boundary prevents a move, copy first and verify the destination before deleting the original. ZIP extraction rejects links, unsafe paths, more than 10,000 entries and declared output over 2 GiB.

## Desktop shortcuts

| Action | Keys |
| --- | --- |
| Search | Ctrl + K or Ctrl + F |
| Create folder | Ctrl + Shift + N |
| Select all files in the list | Ctrl + A |
| Copy, cut, paste | Ctrl + C, X, V |
| Rename | F2 |
| Move to Trash | Delete |
| Back, forward | Alt + Left, Right |
| Refresh | F5 |
| Clear selection, search or transfer | Escape |

Use Command in place of Ctrl on macOS. Right-click an item to open its action menu.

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
| Linux | `flutter build linux --release` | Clang, CMake, Ninja, pkg-config and GTK 3 development headers. The runtime needs GTK 3 and OpenGL ES 2. |
| Windows | `flutter build windows --release` | Windows with Visual Studio and Desktop development with C++ |
| macOS | `flutter build macos --release` | macOS with Xcode and network access for the first USB library build |
| Android | `flutter build apk --debug` | Android SDK 36 and JDK 21 |
| iOS Simulator | `flutter build ios --simulator --debug --no-codesign` | macOS with Xcode and an installed simulator runtime |

[GitHub Actions](https://github.com/koundinyalanka1/filemate/actions/workflows/build.yml) checks all five targets when app code changes. Open a run to download its successful builds for seven days. Keep the desktop binaries, libraries and data files together. On Linux, extract the inner tarball and run `./bundle/filemate`.

These are development builds. The Android APK uses debug signing. The iOS artifact runs in Simulator. Device installation and store distribution require your own signing configuration. Review Android’s All files access requirements before Google Play submission.

## Source guide

- [Filesystem and Trash](lib/library.dart) implement path checks, staged copies, editing and recovery.
- [ZIP handling](lib/archives.dart) creates and extracts archives.
- [Browser state](lib/browser.dart) handles navigation, indexing, sorting and background jobs.
- [Views](lib/views.dart), [actions](lib/actions.dart) and [design](lib/design.dart) implement the responsive interface.
- [Tests](test) use temporary directories for real file operations and cover phone, tablet and desktop layouts.

Inter is bundled under the [SIL Open Font License](assets/Inter-OFL.txt). Icons use [Lucide](https://lucide.dev/license). The Filemate mark is in [assets/filemate.svg](assets/filemate.svg).

### Mac USB dependencies and checks

The Xcode build runs [build.sh](macos/usb/build.sh) to fetch, verify and build [libusb 1.0.29](https://github.com/libusb/libusb/releases/download/v1.0.29/libusb-1.0.29.tar.bz2) and [libmtp 1.1.22](https://github.com/libmtp/libmtp/releases/download/v1.1.22/libmtp-1.1.22.tar.gz) from the upstream source releases. Both are dynamically linked. Their LGPL licenses are packaged under `Filemate.app/Contents/Resources/USB`. The app stays sandboxed, with USB and outgoing connection entitlements. Android Platform Tools are installed separately.

The Mac CI job loads the packaged libraries and checks discovery, then runs a simulated phone through the C bridge and Dart bindings. The Flutter suite covers hot-plug changes, stale results, authorization and transfers against a local ADB test server. These checks do not exercise a physical USB cable or a particular phone’s firmware.

For a hardware check, connect a phone before launch and again with the Android browser open. Browse MTP with debugging off. Then start ADB, accept the phone prompt and switch tabs. Copy a known file through each path, compare its contents and unplug while viewing a folder. Confirm the listing clears and reconnecting shows the device again.
