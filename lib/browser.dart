import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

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

/// Home shows the newest files. Elsewhere folders come first, except in Trash.
Comparator<Item> ordering(Place view, String term, Order sort, bool ascending) {
  if (view == Place.home && term.isEmpty) {
    return (a, b) => b.modified.compareTo(a.modified);
  }
  return (a, b) {
    if (a.folder != b.folder && view != Place.trash) return a.folder ? -1 : 1;
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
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
  };
}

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

  /// Where Filemate starts without asking. On phones and Macs this is its own
  /// folder rather than the user's files.
  final String initialRoot;

  /// The folder the system lets Filemate show, once the user has allowed one.
  String? allowed;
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

  /// iOS moves the app's own folder between updates, so its path is no key.
  String get _store =>
      Platform.isIOS && root == initialRoot ? 'documents' : root;
  String get starsKey => 'stars.$_store';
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

  /// Waiting for the first results. [reading] goes on until there are no more.
  bool loading = false;
  bool reading = false;
  bool _settled = false;

  /// Shows what was found so far, in a view that was never read to its end.
  bool get partial => reading && !loading && !_settled;
  bool busy = false;
  bool hidden;
  bool dark;
  bool grid;
  bool ascending = true;
  Order sort = Order.name;
  String query = '';
  void Function()? _stop;
  Duration _took = Duration.zero;
  DateTime _readAt = DateTime(0);

  /// How many rows to show. [more] doubles it.
  static const page = 10000;
  int limit = page;
  String? error;

  /// The folder the system refused to open, if that caused the [error].
  String? denied;
  Listing listing = const Listing([]);
  List<Item> items = [];
  List<Item> folders = [];

  /// The last full count of the library, or as far as the first one has come.
  Listing index = const Listing([], whole: false);
  Tally count([Place view = Place.home]) =>
      index.tally.entries.where((e) => view.accepts(e.key)).fold(
        (files: 0, bytes: 0),
        (sum, e) => (
          files: sum.files + e.value.files,
          bytes: sum.bytes + e.value.bytes,
        ),
      );
  List<Item> get picked =>
      [...folders, ...items].where((e) => selected.contains(e.path)).toList();
  Browser(this.fs, this.preferences, {String? own})
    : initialRoot = own ?? fs.root,
      allowed = own == null || own == fs.root ? null : fs.root,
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
    labels = Labels(root, preferences, name: _store);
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
    index = const Listing([], whole: false);
    _reset();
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
    index = const Listing([], whole: false);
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
    limit = page;
    sort = place == Place.recent || inBin ? Order.modified : Order.name;
    ascending = sort == Order.name;
    _reset();
  }

  void _reset() {
    _settled = false;
    selected.clear();
    listing = const Listing([]);
    items = [];
    folders = [];
    refresh();
  }

  void search(String term) {
    query = term.trim();
    limit = page;
    _reset();
  }

  void more() {
    limit *= 2;
    refresh();
  }

  void changeOrder(Order value) {
    ascending = sort == value
        ? !ascending
        : value != Order.modified && value != Order.size;
    sort = value;
    // Other rows may come first in this order if there are too many to show.
    if (reading || listing.more) {
      refresh();
      return;
    }
    items = [...items]..sort(ordering(place, query, sort, ascending));
    notifyListeners();
  }

  /// Reads the current view again. This completes with the first results, and
  /// a large library goes on filling in. Files known to be new can be [added].
  Future<void> refresh([Iterable<String> added = const []]) =>
      _read(added: added);

  /// Catches up when the window comes back. A library that takes long to read
  /// is only checked near its top until ten times as long has passed.
  void wake() {
    if (reading) return;
    _read(quick: DateTime.now().difference(_readAt) < _took * 10);
  }

  Future<void> _read({Iterable<String> added = const [], bool quick = false}) {
    _stop?.call();
    loading = reading = true;
    error = null;
    denied = null;
    notifyListeners();
    final shown = Completer<void>();
    final clock = Stopwatch()..start();
    final port = ReceivePort();
    final worker = Isolate.spawn(_work, (
      port.sendPort,
      (
        disk: fs,
        view: place,
        path: directory,
        show: hidden,
        term: query.toLowerCase(),
        sort: sort,
        ascending: ascending,
        cap: limit,
        stars: stars.toList(),
        known: [
          for (final item in [...listing.folders, ...listing.items]) item.path,
          ...added,
        ],
        total: listing.total,
        quick: quick,
      ),
    ));
    void stop() {
      _stop = null;
      loading = reading = false;
      port.close();
      worker.then((it) => it.kill(priority: Isolate.immediate));
      if (!shown.isCompleted) shown.complete();
    }

    _stop = stop;
    port.listen((message) {
      if (message case (final Listing data, final bool last)) {
        listing = data;
        items = data.items;
        folders = data.folders;
        selected.retainAll([...items, ...folders].map((item) => item.path));
        if (home &&
            (data.whole || !index.whole && data.scanned >= index.scanned)) {
          index = data;
        }
        if (data.whole) {
          _settled = true;
          _took = clock.elapsed;
          _readAt = DateTime.now();
        }
        loading = false;
        if (last) stop();
      } else {
        error = explain(message);
        if (message is PathAccessException) denied = directory;
        stop();
      }
      if (!shown.isCompleted) shown.complete();
      notifyListeners();
    });
    return shown.future;
  }

  @override
  void dispose() {
    _stop?.call();
    super.dispose();
  }
}

typedef Request = ({
  Library disk,
  Place view,
  String path,
  bool show,
  String term,
  Order sort,
  bool ascending,
  int cap,
  List<String> stars,

  // What the view showed before, and how many matches there were. Rows that
  // still exist stay while the library is read again.
  List<String> known,
  int total,

  // Stop after a first look at the folders nearest the top.
  bool quick,
});

void _work((SendPort, Request) job) {
  final (out, request) = job;
  try {
    scan(request, (listing, last) => out.send((listing, last)));
  } catch (e) {
    out.send(e);
  }
}

/// Reads one view and hands it to [show], the last time with everything. In a
/// large library it also shows what it has found after [first] entries, and
/// again each time that number doubles.
void scan(
  Request r,
  void Function(Listing found, bool last) show, {
  int first = 5000,
}) {
  final order = ordering(r.view, r.term, r.sort, r.ascending);
  bool match(Item it) => it.name.toLowerCase().contains(r.term);
  if (r.view == Place.trash) {
    final data = r.disk.trashList();
    final result = data.items.where(match).toList()..sort(order);
    return show(Listing(result, skipped: data.skipped), true);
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
    return show(Listing(result..sort(order)), true);
  }

  final home = r.view == Place.home && r.term.isEmpty;
  final recursive = r.view != Place.files || r.term.isNotEmpty;
  final filesOnly = r.view == Place.recent || r.view.category;
  bool wants(String name, bool folder, String parent) => home
      ? !folder || parent == r.disk.root
      : !(folder && filesOnly) &&
            r.view.accepts(kindOf(name)) &&
            name.toLowerCase().contains(r.term);

  // Only rows that fit are kept, so memory stays small in any library.
  final cap = home ? 8 : r.cap;
  final rows = <Item>[], folders = <Item>[];
  Item? lowest;
  void trim() {
    rows.sort(order);
    if (recursive && rows.length > cap) {
      rows.length = cap;
      lowest = rows.last;
    }
  }

  void add(Item item) {
    if (home && item.folder) {
      folders.add(item);
    } else if (lowest == null || order(item, lowest!) < 0) {
      rows.add(item);
      if (recursive && rows.length > cap * 2) trim();
    }
  }

  // Rows from last time that the walk has yet to come across.
  final waiting = <String>{};
  var gone = 0;
  if (recursive) {
    for (final path in r.known) {
      final stat = FileStat.statSync(path);
      final folder = stat.type == FileSystemEntityType.directory;
      if (stat.type != FileSystemEntityType.notFound &&
          wants(p.basename(path), folder, p.dirname(path)) &&
          waiting.add(path)) {
        add(Item(path, stat.modified, folder ? 0 : stat.size, folder));
      } else {
        gone++;
      }
    }
  }

  final tally = <Kind, Tally>{};
  final refused = <String>[];
  var found = 0, scanned = 0, skipped = 0, next = first, whole = true;
  void report(bool last) {
    trim();
    folders.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    final total = last && whole
        ? found
        : [found, r.total - gone, rows.length].reduce(max);
    show(
      Listing(
        [...rows],
        more: !home && total > rows.length,
        total: total,
        scanned: scanned,
        whole: last && whole,
        skipped: skipped,
        refused: [...refused],
        folders: [...folders],
        tally: {...tally},
      ),
      last,
    );
  }

  r.disk.walk(
    r.path,
    (item) {
      scanned++;
      if (item != null) {
        found++;
        if (home && !item.folder) {
          final sum = tally[item.kind] ?? (files: 0, bytes: 0);
          tally[item.kind] = (
            files: sum.files + 1,
            bytes: sum.bytes + item.size,
          );
        }
        if (!waiting.remove(item.path)) add(item);
      }
      if (recursive && scanned == next) {
        if (r.quick) {
          whole = false;
          return false;
        }
        report(false);
        next *= 2;
      }
      return true;
    },
    hidden: r.show,
    recursive: recursive,
    wants: wants,
    skip: (folder, denied) {
      skipped++;
      if (denied) refused.add(folder);
    },
  );
  if (whole) {
    rows.removeWhere((item) => waiting.contains(item.path));
    folders.removeWhere((item) => waiting.contains(item.path));
  }
  report(true);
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
