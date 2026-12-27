import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library.dart';

class Labels {
  final String root;
  final SharedPreferences prefs;
  final values = <String, ({String tags, int color})>{};
  final String key;
  Labels(this.root, this.prefs, {String? name})
    : key = 'labels.${name ?? root}' {
    for (final row in prefs.getStringList(key) ?? <String>[]) {
      final data = jsonDecode(row);
      values[p.join(root, data[0] as String)] = (
        tags: data[1] as String,
        color: data[2] as int,
      );
    }
  }
  String tags(String path) => values[path]?.tags ?? '';
  int color(String path) => values[path]?.color ?? 0;
  void save() {
    prefs.setStringList(key, [
      for (final item in values.entries)
        jsonEncode([
          p.relative(item.key, from: root),
          item.value.tags,
          item.value.color,
        ]),
    ]);
  }

  void assign(List<Item> items, String tags, int color) {
    for (final item in items) {
      if (tags.isEmpty && color == 0) {
        values.remove(item.path);
      } else {
        values[item.path] = (tags: tags, color: color);
      }
    }
    save();
  }

  void rewrite(Map<String, String?> paths) {
    if (values.isEmpty) return;
    final old = Map.of(values);
    values.clear();
    for (final entry in old.entries) {
      final path = entry.key;
      var cursor = path;
      while (cursor != root &&
          !paths.containsKey(cursor) &&
          p.dirname(cursor) != cursor) {
        cursor = p.dirname(cursor);
      }
      if (!paths.containsKey(cursor)) {
        values[path] = entry.value;
        continue;
      }
      final next = paths[cursor];
      if (next != null) {
        values[cursor == path
                ? next
                : p.join(next, p.relative(path, from: cursor))] =
            entry.value;
      }
    }
    save();
  }
}

Map<String, String> renderNames(
  List<Item> items,
  String template,
  String find,
  String replacement,
) {
  final result = <String, String>{};
  final used = <String>{};
  for (final (index, item) in items.indexed) {
    final ext = item.folder ? '' : p.extension(item.name);
    final stem = item.name.substring(0, item.name.length - ext.length);
    final name = template.replaceAllMapped(
      RegExp(r'\{(name|ext|n)\}'),
      (m) => switch (m[1]) {
        'name' => find.isEmpty ? stem : stem.replaceAll(find, replacement),
        'ext' => ext,
        _ => (index + 1).toString().padLeft(3, '0'),
      },
    );
    validateName(name);
    final out = p.join(p.dirname(item.path), name);
    if (!used.add(out.toLowerCase())) {
      throw const Problem('Multiple items would have the same name.');
    }
    if (item.path != out) result[item.path] = out;
  }
  return result;
}

typedef Stamp = ({DateTime time, int size, bool folder});
typedef RenamePlan = Map<String, ({String to, Stamp stamp})>;
RenamePlan makePlan(List<Item> items, Map<String, String> names) => {
  for (final item in items)
    if (names.containsKey(item.path))
      item.path: (
        to: names[item.path]!,
        stamp: (time: item.modified, size: item.size, folder: item.folder),
      ),
};

Future<RenamePlan> renameAll(Library disk, RenamePlan plan) => Isolate.run(() {
  for (final step in plan.entries) {
    final path = step.key;
    final target = step.value.to;
    validateName(p.basename(target));
    if (p.dirname(path) != p.dirname(target)) {
      throw const Problem('Rename within one folder.');
    }
    final stat = disk.entity(path).statSync();
    final expected = step.value.stamp;
    if (stat.modified != expected.time ||
        (stat.type == FileSystemEntityType.directory) != expected.folder ||
        !expected.folder && stat.size != expected.size) {
      throw const Problem('Selection changed. Refresh before renaming.');
    }
    disk.vacant(target);
  }
  final inverse = <String, ({String to, Stamp stamp})>{};
  try {
    for (final step in plan.entries) {
      final out = disk.rename(step.key, p.basename(step.value.to));
      inverse[out] = (to: step.key, stamp: step.value.stamp);
    }
    return inverse;
  } catch (_) {
    for (final step in inverse.entries.toList().reversed) {
      disk.rename(step.key, p.basename(step.value.to));
    }
    rethrow;
  }
});

class SearchFilter {
  final String name, extension, content, tag;
  final int min, max;
  final DateTime? after, before;
  SearchFilter(List<String> f)
    : name = f[0].toLowerCase(),
      extension = f[1].toLowerCase().replaceFirst(RegExp(r'^\.'), ''),
      min = f[2].isEmpty ? 0 : int.parse(f[2]) * 1024,
      max = f[3].isEmpty ? 0 : int.parse(f[3]) * 1024,
      after = f[4].isEmpty ? null : DateTime.parse(f[4]),
      before = f[5].isEmpty
          ? null
          : DateTime.parse(f[5]).add(const Duration(days: 1)),
      content = f[6].toLowerCase(),
      tag = f[7].toLowerCase() {
    if (min < 0 ||
        max < 0 ||
        max != 0 && min > max ||
        after != null && before != null && !after!.isBefore(before!)) {
      throw const Problem('Check the date and size ranges.');
    }
  }
  Future<Listing> run(
    Library disk,
    String root,
    bool hidden,
    Map<String, String> tags,
  ) => Isolate.run(() {
    final data = disk.list(
      root,
      recursive: true,
      hidden: hidden,
      query: name,
      limit: 100000,
    );
    final matches = <Item>[];
    var skipped = data.skipped;
    for (final file in data.items) {
      if (extension.isNotEmpty &&
              p.extension(file.name).toLowerCase() != '.$extension' ||
          file.size < min ||
          max > 0 && file.size > max ||
          after != null && file.modified.isBefore(after!) ||
          before != null && !file.modified.isBefore(before!) ||
          tag.isNotEmpty &&
              !(tags[file.path] ?? '').toLowerCase().contains(tag)) {
        continue;
      }
      if (content.isNotEmpty) {
        if (file.folder || !isText(file.path)) continue;
        try {
          if (!disk.readText(file.path).toLowerCase().contains(content)) {
            continue;
          }
        } catch (_) {
          skipped++;
          continue;
        }
      }
      matches.add(file);
      if (matches.length == 1000) {
        return Listing(matches, more: true, skipped: skipped);
      }
    }
    return Listing(matches, more: data.more, skipped: skipped);
  });
}

Future<String> checksum(Library disk, String path) async {
  final file = disk.entity(path) as File;
  final stat = await file.stat();
  final hash = await sha256.bind(file.openRead()).first;
  final after = await file.stat();
  if (stat.modified != after.modified || stat.size != after.size) {
    throw const Problem('File changed during hashing.');
  }
  return hash.toString();
}
