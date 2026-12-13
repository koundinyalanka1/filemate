import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'archives.dart';
import 'organize.dart';
import 'library.dart';
import 'usb/devices.dart';

part 'transfers.dart';

enum Place {
  home('Home'),
  files('All files'),
  recent('Recent'),
  starred('Starred'),
  trash('Trash'),
  images('Images'),
  documents('Documents'),
  videos('Videos'),
  audio('Audio');

  final String title;
  const Place(this.title);
  bool get category => index >= images.index;
  bool accepts(Kind kind) => switch (this) {
    images => kind == Kind.image,
    documents => [Kind.pdf, Kind.sheet, Kind.document].contains(kind),
    videos => kind == Kind.video,
    audio => kind == Kind.audio,
    _ => true,
  };
}

enum Order { name, modified, size, type }

typedef Location = ({Place place, String path});
typedef Operation = String? Function(Library fs, String path);

// A recursive search can include a folder alongside its own children.
List<String> topLevel(List<Item> items) {
  final paths = items.map((item) => item.path).toSet();
  return paths.where((path) {
    var parent = p.dirname(path);
    while (parent != p.dirname(parent)) {
      if (paths.contains(parent)) return false;
      parent = p.dirname(parent);
    }
    return true;
  }).toList();
}

class Batch {
  final Map<String, String?> done = {};
  String? failure;
}

Future<T> worker<T>(Library fs, T Function(Library fs) task) =>
    Isolate.run(() => task(fs));

String explain(Object e) {
  if (e is Problem) return e.message;
  if (e is FileSystemException) return e.osError?.message ?? e.message;
  if (e is FormatException) {
    return 'This file is damaged or uses an unsupported format.';
  }
  return e.toString();
}

Future<Batch> runBatch(Library fs, List<String> paths, Operation task) =>
    worker(fs, (disk) {
      final batch = Batch();
      for (final path in paths) {
        try {
          batch.done[path] = task(disk, path);
        } catch (e) {
          batch.failure = '${p.basename(path)} · ${explain(e)}';
          break;
        }
      }
      return batch;
    });

class Browser extends ChangeNotifier {
  final SharedPreferences preferences;
  final String initialRoot;
  Library fs;
  final backStack = <Location>[];
  final forwardStack = <Location>[];
  Place place = Place.home;
  String directory;
  String get root => fs.root;
  String get destination => place == Place.files ? directory : root;
  String get title => query.isNotEmpty
      ? 'Search results'
      : place == Place.files && directory != root
      ? p.basename(directory)
      : place.title;
  Location get current => (place: place, path: directory);
  bool get home => place == Place.home && query.isEmpty;
  bool get inBin => place == Place.trash;
  bool get canWrite =>
      query.isEmpty && (place == Place.files || place == Place.home);
  bool get hasBack =>
      backStack.isNotEmpty || query.isNotEmpty || selected.isNotEmpty;
  String get starsKey => Platform.isIOS ? 'stars.documents' : 'stars.$root';
  Set<String> stars = {};
  Set<String> selected = {};
  List<String> clip = [];
  PhoneClip? remote;
  int get clipCount => remote?.entries.length ?? clip.length;
  void remoteClipboard(PhoneClip incoming) {
    remote = incoming;
    clip = [];
    clipSource = null;
    moving = incoming.cut;
    clear();
  }

  Library? clipSource;
  bool moving = false;
  bool loading = false;
  bool busy = false;
  bool hidden;
  bool dark;
  bool grid;
  bool ascending = true;
  Order sort = Order.name;
  String query = '';
  int _request = 0;
  int limit = 5000;
  String? error;
  Listing listing = const Listing([]);
  List<Item> items = [];
  List<Item> folders = [];
  List<Item> indexed = [];
  int get bytes => indexed.fold(0, (total, f) => total + f.size);
  List<Item> get picked =>
      [...folders, ...items].where((e) => selected.contains(e.path)).toList();
  Browser(this.fs, this.preferences)
    : initialRoot = fs.root,
      directory = fs.root,
      dark = preferences.getBool('dark') ?? false,
      hidden = preferences.getBool('hidden') ?? false,
      grid = preferences.getBool('grid') ?? false {
    _loadStars();
  }

  late Labels labels;
  final undoNames = <RenamePlan>[], redoNames = <RenamePlan>[];
  void redraw() => notifyListeners();
  void _loadStars() {
    labels = Labels(root, preferences);
    undoNames.clear();
    redoNames.clear();
    stars = (preferences.getStringList(starsKey) ?? [])
        .map((rel) => p.join(root, rel))
        .toSet();
  }

  void _saveStars() {
    preferences.setStringList(
      starsKey,
      stars.map((path) => p.relative(path, from: root)).toList(),
    );
  }

  void toggleStar(List<Item> targets) {
    if (targets.every((e) => stars.contains(e.path))) {
      stars.removeAll(targets.map((e) => e.path));
    } else {
      stars.addAll(targets.map((e) => e.path));
    }
    _saveStars();
    clear();
    if (place == Place.starred) refresh();
  }

  void rewrite(String old, String? path) => rewriteBatch({old: path});

  void rewriteBatch(Map<String, String?> moved) {
    labels.rewrite(moved);
    if (stars.isEmpty || moved.isEmpty) return;
    stars = stars.expand((s) {
      var old = s;
      while (!moved.containsKey(old)) {
        if (p.dirname(old) == old) return [s];
        old = p.dirname(old);
      }
      final path = moved[old];
      if (path == null) return <String>[];
      return [s == old ? path : p.join(path, p.relative(s, from: old))];
    }).toSet();
    _saveStars();
  }

  void theme() {
    dark = !dark;
    preferences.setBool('dark', dark);
    notifyListeners();
  }

  void visibility() {
    hidden = !hidden;
    preferences.setBool('hidden', hidden);
    refresh();
  }

  void layout(bool tiles) {
    grid = tiles;
    preferences.setBool('grid', grid);
    notifyListeners();
  }

  void select(String path) {
    if (!selected.add(path)) selected.remove(path);
    notifyListeners();
  }

  void selectAll() {
    selected = items.map((e) => e.path).toSet();
    notifyListeners();
  }

  void clear() {
    selected.clear();
    notifyListeners();
  }

  void clipboard(List<Item> targets, bool cut) {
    remote = null;
    clipSource = fs;
    clip = topLevel(targets);
    moving = cut;
    clear();
  }

  void finishPaste(Batch result) {
    if (moving || result.failure != null) {
      clip.removeWhere(result.done.containsKey);
      remote?.entries.removeWhere((e) => result.done.containsKey(e.name));
    }
    if (clipCount == 0) cancelClip();
    clear();
  }

  void cancelClip() {
    remote = null;
    moving = false;
    clipSource = null;
    clip = [];
    notifyListeners();
  }

  void setBusy(bool value) {
    busy = value;
    notifyListeners();
  }

  void switchTo(Library next) {
    backStack.clear();
    forwardStack.clear();
    fs = next;
    _loadStars();
    indexed = [];
    _show((place: Place.home, path: root));
  }

  void go(Place next, [String? folder]) {
    final target = (place: next, path: folder ?? root);
    if (current != target) {
      backStack.add(current);
      forwardStack.clear();
    }
    _show(target);
  }

  void back() {
    if (selected.isNotEmpty) {
      clear();
      return;
    }
    if (query.isNotEmpty) {
      search('');
      return;
    }
    if (backStack.isEmpty) return;
    forwardStack.add(current);
    _show(backStack.removeLast());
  }

  void forward() {
    if (forwardStack.isEmpty) return;
    backStack.add(current);
    _show(forwardStack.removeLast());
  }

  void _show(Location target) {
    query = '';
    place = target.place;
    directory = target.path;
    limit = 5000;
    sort = place == Place.recent || inBin ? Order.modified : Order.name;
    ascending = sort == Order.name;
    _reset();
  }

  void _reset() {
    selected.clear();
    listing = const Listing([]);
    items = [];
    folders = [];
    refresh();
  }

  void search(String term) {
    query = term.trim();
    limit = 5000;
    _reset();
  }

  void changeOrder(Order value) {
    ascending = sort == value
        ? !ascending
        : value != Order.modified && value != Order.size;
    sort = value;
    _arrange();
    notifyListeners();
  }

  void _arrange() {
    final all = listing.items;
    folders = home
        ? all.where((f) => f.folder && p.dirname(f.path) == root).toList()
        : [];
    folders.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    items = all.where((f) => !home || !f.folder).toList();
    items.sort((a, b) {
      if (a.folder != b.folder && !inBin) return a.folder ? -1 : 1;
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (home) return b.modified.compareTo(a.modified);
      final compared = switch (sort) {
        Order.name => byName,
        Order.modified => a.modified.compareTo(b.modified),
        Order.size => a.size.compareTo(b.size),
        Order.type => a.kind.index.compareTo(b.kind.index),
      };
      return compared == 0
          ? byName
          : ascending
          ? compared
          : -compared;
    });
    if (home) items = items.take(8).toList();
  }

  Future<void> refresh() async {
    final ticket = ++_request;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final data = await compute(scan, (
        disk: fs,
        view: place,
        path: directory,
        show: hidden,
        term: query.toLowerCase(),
        cap: limit,
        stars: stars.toList(),
      ));
      if (ticket != _request) return;
      listing = data;
      if (home) indexed = listing.items.where((i) => !i.folder).toList();
      _arrange();
      selected.retainAll([...items, ...folders].map((item) => item.path));
    } catch (e) {
      if (ticket != _request) return;
      error = explain(e);
    } finally {
      if (ticket == _request) {
        loading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _request++;
    super.dispose();
  }
}

typedef Request = ({
  Library disk,
  Place view,
  String path,
  bool show,
  String term,
  int cap,
  List<String> stars,
});

Listing scan(Request r) {
  bool match(Item it) => it.name.toLowerCase().contains(r.term);
  if (r.view == Place.trash) {
    final data = r.disk.trashList();
    return Listing(data.items.where(match).toList(), skipped: data.skipped);
  }
  if (r.view == Place.starred) {
    final result = <Item>[];
    for (final path in r.stars) {
      try {
        if (!r.show &&
            p
                .split(p.relative(path, from: r.disk.root))
                .any((s) => s.startsWith('.'))) {
          continue;
        }
        final entity = r.disk.entity(path);
        final stat = entity.statSync();
        final dir = entity is Directory;
        final it = Item(path, stat.modified, dir ? 0 : stat.size, dir);
        if (match(it)) result.add(it);
      } on Problem {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    return Listing(result);
  }
  final data = r.disk.list(
    r.path,
    hidden: r.show,
    query: r.term,
    recursive: r.view != Place.files || r.term.isNotEmpty,
    filesOnly: r.view == Place.recent || r.view.category,
    limit: r.cap,
  );
  if (!r.view.category) return data;
  return Listing(
    data.items.where((it) => r.view.accepts(it.kind)).toList(),
    more: data.more,
    skipped: data.skipped,
  );
}

// Construct isolate callbacks here, away from widget closures which can capture
// a BuildContext and other objects that cannot be sent across isolate ports.
extension DiskJobs on Library {
  Future<String> newItem(String dest, String name, bool folder) =>
      worker(this, (disk) => disk.create(dest, name, isFolder: folder));
  Future<String> renameItem(String path, String name) =>
      worker(this, (disk) => disk.rename(path, name));
  Future<String> importItem(String path, String dest) =>
      worker(this, (disk) => disk.importFile(path, dest));
  Future<Batch> pasteItems(
    List<String> paths,
    String dest,
    bool move, {
    Library? from,
    TransferProgress? progress,
  }) => _paste(this, from ?? this, paths.toList(), dest, move, progress);
  Future<Batch> removeItems(List<String> paths, bool permanent) => runBatch(
    this,
    paths,
    (disk, path) => permanent
        ? disk.removeFromTrash(path, permanently: true)
        : disk.trash(path),
  );
  Future<Batch> restoreItems(List<String> paths) =>
      runBatch(this, paths, (disk, path) => disk.removeFromTrash(path));
  Future<String> zipItems(
    String dest,
    List<String> paths,
    String filename, {
    String? password,
  }) => worker(
    this,
    (disk) => disk.compress(dest, paths, filename, password: password),
  );
  Future<String> unzipItem(String path, {String? password}) =>
      worker(this, (disk) => disk.extract(path, password: password));
  Future<String> loadText(String path) =>
      worker(this, (disk) => disk.readText(path));
  Future<void> writeText(String path, String original, String content) =>
      worker(this, (disk) => disk.saveText(path, original, content));
}
