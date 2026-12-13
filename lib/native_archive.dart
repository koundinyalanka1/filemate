import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'library.dart';

typedef _Ptr = Pointer<Void>;

/// Read entries only. libarchive never receives an output path.
void unpackNative(String path, String Function(String, bool) target) {
  final DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open(
      Platform.isMacOS
          ? '/usr/lib/libarchive.2.dylib'
          : Platform.isWindows
          ? p.join(p.dirname(Platform.resolvedExecutable), 'archive.dll')
          : Platform.isIOS
          ? p.join(
              p.dirname(Platform.resolvedExecutable),
              'Frameworks',
              'libarchive.dylib',
            )
          : Platform.isAndroid
          ? 'libarchive.so'
          : 'libarchive.so.13',
    );
  } on ArgumentError {
    throw const Problem('RAR and 7z need libarchive on this device.');
  }
  final reader = lib.lookupFunction<_Ptr Function(), _Ptr Function()>(
    'archive_read_new',
  );
  int Function(_Ptr) op(String key) =>
      lib.lookupFunction<Int32 Function(_Ptr), int Function(_Ptr)>(key);
  final free = op('archive_read_free');
  final open = lib
      .lookupFunction<
        Int32 Function(_Ptr, Pointer<Utf8>, Size),
        int Function(_Ptr, Pointer<Utf8>, int)
      >('archive_read_open_filename');
  final next = lib
      .lookupFunction<
        Int32 Function(_Ptr, Pointer<_Ptr>),
        int Function(_Ptr, Pointer<_Ptr>)
      >('archive_read_next_header');
  final read = lib
      .lookupFunction<
        IntPtr Function(_Ptr, Pointer<Uint8>, Size),
        int Function(_Ptr, Pointer<Uint8>, int)
      >('archive_read_data');
  Pointer<Utf8> Function(_Ptr) field(String key) =>
      lib.lookupFunction<
        Pointer<Utf8> Function(_Ptr),
        Pointer<Utf8> Function(_Ptr)
      >(key);
  final name = field('archive_entry_pathname_utf8');
  final link = field('archive_entry_hardlink');
  final type = op('archive_entry_filetype');
  const error = Problem('Unsupported, damaged or encrypted archive.');
  final handle = reader();
  if (handle == nullptr) throw error;
  const block = 128 * 1024;
  final buf = calloc<Uint8>(block);
  final entry = calloc<_Ptr>();
  final source = path.toNativeUtf8();
  try {
    for (final format in ['7zip', 'rar', 'rar5']) {
      try {
        op('archive_read_support_format_$format')(handle);
      } on ArgumentError {
        continue;
      }
    }
    if (open(handle, source, block) != 0) throw error;
    var left = 2 * 1024 * 1024 * 1024;
    while (true) {
      final code = next(handle, entry);
      if (code == 1) break;
      if (code != 0 || entry.value == nullptr) throw error;
      final kind = type(entry.value);
      final member = name(entry.value);
      if (member == nullptr ||
          link(entry.value) != nullptr ||
          (kind != 0x4000 && kind != 0x8000)) {
        throw error;
      }
      final out = target(member.toDartString(), kind == 0x4000);
      if (kind == 0x4000) continue;
      final file = File(out).openSync(mode: FileMode.write);
      try {
        while (true) {
          final n = read(handle, buf, block);
          if (n == 0) break;
          if (n < 0 || n > block) throw error;
          left -= n;
          if (left < 0) throw const Problem('Archive expands beyond 2 GB.');
          file.writeFromSync(buf.asTypedList(n));
        }
      } finally {
        file.closeSync();
      }
    }
  } finally {
    free(handle);
    malloc.free(source);
    calloc.free(entry);
    calloc.free(buf);
  }
}
