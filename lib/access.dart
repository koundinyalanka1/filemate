import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library.dart';

const _storage = MethodChannel('filemate/storage');

/// The folder allowed earlier, if the system still accepts it. Never prompts.
Future<String?> restoreAccess() =>
    _storage.invokeMethod<String>('restoreAccess');

/// Show the system's own permission prompt. Returns null when it is declined.
/// Without a [folder], the answer is also the library on the next launch.
Future<String?> requestAccess([String? folder]) async {
  try {
    return await _storage.invokeMethod<String>('requestAccess', folder);
  } on PlatformException catch (e) {
    throw Problem(e.message ?? 'Unable to ask for access.');
  }
}

/// Reopen the folder the user allowed. Returns null when Filemate has to ask.
Future<Library?> allowedLibrary(SharedPreferences prefs) async {
  try {
    final folder = await restoreAccess();
    if (folder != null) {
      final disk = Library(folder);
      await prefs.setBool('access.granted', true);
      return disk;
    }
  } on FileSystemException {
    // The folder was removed, or its drive is not connected.
  } on PlatformException {
    // Start in the app's own folder. Home offers to ask again.
  } on MissingPluginException {
    // This platform needs no permission to list files.
  }
  // Access was withdrawn. Ask again instead of opening an empty library.
  if (prefs.getBool('access.granted') == true) {
    await prefs.remove('access.granted');
    await prefs.remove('access.asked');
  }
  return null;
}

/// Who has to agree before a refused file or folder opens.
enum Lock {
  /// The user owns it, but the owner's own permission is switched off.
  owner,

  /// The operating system has a permission window for it.
  system,

  /// It belongs to another account. An administrator can share it.
  admin,

  /// Nothing the user can allow would open it.
  never,
}

final _appOnly = RegExp(r'/Android/(data|obb)(/|$)');

/// Android keeps these folders to the app that made them, even from an app
/// with All files access.
bool closedToApps(String path) => Platform.isAndroid && _appOnly.hasMatch(path);

/// Works out who refused [path], after opening it failed.
Lock lockOn(String path) {
  if (closedToApps(path)) return Lock.never;
  final stat = FileStat.statSync(path);
  final folder = stat.type == FileSystemEntityType.directory;
  if (Platform.isLinux || Platform.isMacOS) {
    final mode = stat.mode & 0xfff;
    // Only the owner can set a mode, so writing the same one back identifies
    // them without changing the item.
    if (mode | _readable(folder) != mode && _setMode(path, mode)) {
      return Lock.owner;
    }
    if (Platform.isLinux) return Lock.admin;
  }
  return folder ? Lock.system : Lock.never;
}

/// Ask whoever holds the [lock] on [path]. True once it can be read, and null
/// if the user declined or answers in another app.
Future<bool?> openLock(Lock lock, String path) async {
  final stat = FileStat.statSync(path);
  final folder = stat.type == FileSystemEntityType.directory;
  switch (lock) {
    case Lock.owner:
      _setMode(path, stat.mode & 0xfff | _readable(folder));
    case Lock.admin:
      if (!await _askAdministrator(path, folder)) return null;
    case Lock.system when Platform.isWindows:
      // Explorer owns this prompt and adds the user to the folder's access list.
      await Process.start('explorer.exe', [
        path,
      ], mode: ProcessStartMode.detached);
      return null;
    case Lock.system:
      if (await requestAccess(path) == null) return null;
    case Lock.never:
      return false;
  }
  return readable(path);
}

/// Opens [path] the way a listing or preview would. Other errors are left to
/// the operation that follows.
Future<bool> readable(String path) async {
  try {
    if (await FileSystemEntity.isDirectory(path)) {
      await Directory(path).list(followLinks: false).isEmpty;
      // Listing names is not enough. Looking behind them needs its own right.
      return await FileSystemEntity.type('$path${Platform.pathSeparator}.') !=
          FileSystemEntityType.notFound;
    }
    await (await File(path).open()).close();
    return true;
  } on PathAccessException {
    return false;
  } on FileSystemException {
    return true;
  }
}

int _readable(bool folder) => folder ? 0x140 : 0x100;

/// Calls the system in this process. The Mac sandbox does not pass folders the
/// user allowed on to child processes such as chmod.
bool _setMode(String path, int mode) {
  final chmod = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Uint32),
        int Function(Pointer<Utf8>, int)
      >('chmod');
  final name = path.toNativeUtf8();
  try {
    return chmod(name, mode) == 0;
  } finally {
    malloc.free(name);
  }
}

/// Linux has no permission window for folders, so its administrator prompt adds
/// this account to the item's access list. Only [path] itself is changed.
Future<bool> _askAdministrator(String path, bool folder) async {
  const failed = Problem(
    'This item belongs to another account. Ask its owner or an administrator to share it with yours.',
  );
  final user = DynamicLibrary.process()
      .lookupFunction<Uint32 Function(), int Function()>('getuid')();
  final ProcessResult result;
  try {
    result = await Process.run('pkexec', [
      'setfacl',
      '--physical',
      '--modify',
      'u:$user:${folder ? 'rx' : 'r'}',
      '--',
      path,
    ]);
  } on ProcessException {
    throw failed;
  }
  // polkit reserves 126 for a dismissed prompt.
  if (result.exitCode == 126) return false;
  if (result.exitCode != 0) throw failed;
  return true;
}
