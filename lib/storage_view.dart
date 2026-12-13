import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'browser.dart';
import 'design.dart';
import 'library.dart';
import 'storage.dart';

const _palette = {
  FileGroup.documents: ocean,
  FileGroup.images: lavender,
  FileGroup.videos: coral,
  FileGroup.audio: jade,
  FileGroup.archives: Color(0xffe5a02d),
  FileGroup.temporary: Color(0xffe45e9a),
  FileGroup.other: Color(0xff8290b0),
  FileGroup.trash: Color(0xff6c6bce),
};

typedef _Volume = ({int available, int total});

Future<_Volume?> _capacity(String root) async {
  try {
    final result = await const MethodChannel('filemate/storage')
        .invokeListMethod<int>('capacity', root);
    if (result case [final total, final free]
        when total > 0 && free >= 0 && free <= total) {
      return (total: total, available: free);
    }
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
  return null;
}

typedef _Review = ({
  String title,
  String hint,
  List<Item> items,
  bool bulk,
  Map<String, Item>? keep,
});

/// Build the read closures outside the state so a worker never captures its UI.
StorageReport Function(void Function(int)) _measure(
  Library disk,
  bool hidden,
) =>
    (progress) => scanStorage(disk, hidden: hidden, progress: progress);
Duplicates Function(void Function(int)) _compare(
  Library disk,
  List<Item> files,
) =>
    (progress) => findDuplicates(disk, files, progress: progress);

Duplicates Function(void Function(int)) _photos(
  Library disk,
  List<Item> files,
) =>
    (progress) => similarPhotos(disk, files, progress: progress);
Future<int?> lowSpace(String path) async {
  final volume = await _capacity(path);
  return volume != null && volume.available * 10 < volume.total
      ? volume.available
      : null;
}

class StorageDashboard extends StatefulWidget {
  final Browser model;
  const StorageDashboard(this.model, {super.key});
  @override
  State<StorageDashboard> createState() => _StorageDashboardState();
}

class _StorageDashboardState extends State<StorageDashboard> {
  late final disk = widget.model.fs;
  late final hidden = widget.model.hidden;
  StorageReport? report;
  _Volume? volume;
  _Review? review;
  Duplicates? duplicates, similar;
  String get _history => 'storage.${disk.root}.$hidden';
  List<String> get samples =>
      widget.model.preferences.getStringList(_history) ?? [];
  void record(StorageReport data) {
    final date = data.scanned.toIso8601String().substring(0, 10);
    final all = samples.where((e) => !e.startsWith(date)).toList()
      ..add('$date ${data.total}');
    widget.model.preferences.setStringList(
      _history,
      all.skip(math.max(0, all.length - 30)).toList(),
    );
  }

  Future<void> photos() async {
    final job = StorageJob<Duplicates>();
    setState(() {
      checked = 0;
      cancel = job.cancel;
    });
    try {
      similar = await job.start(
        _photos(disk, report!.groups[FileGroup.images]!),
        update,
      );
      if (!mounted || similar == null) return;
      open(
        'Similar photos',
        'Review each pair before moving the right photo to Trash. Similarity is an estimate. Skipped ${similar!.skipped}.',
        similar!.copies,
      );
    } catch (e) {
      if (mounted) setState(() => message = explain(e));
    } finally {
      if (mounted) setState(() => cancel = null);
    }
  }

  final selected = <Item>{};
  List<Item> visible = [];
  String? message, error;
  bool writing = false;
  int checked = 0;
  VoidCallback? cancel;
  bool get working => cancel != null;
  bool get compact => MediaQuery.sizeOf(context).width < 620;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    cancel?.call();
    super.dispose();
  }

  void update(int count) {
    if (mounted) setState(() => checked = count);
  }

  Future<void> refresh({String? notice}) async {
    final job = StorageJob<StorageReport>();
    setState(() {
      checked = 0;
      message = notice;
      review = null;
      selected.clear();
      visible = [];
      report = null;
      duplicates = null;
      error = null;
      cancel = job.cancel;
    });
    _capacity(disk.root).then((v) {
      if (mounted) setState(() => volume = v);
    });
    try {
      final result = await job.start(_measure(disk, hidden), update);
      if (mounted) {
        if (result != null && !result.partial) record(result);
        setState(() => report = result);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Unable to scan this library. Check folder access and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => cancel = null);
    }
  }

  void open(
    String title,
    String hint,
    List<Item> files, {
    bool bulk = false,
    Map<String, Item>? keep,
  }) {
    setState(() {
      selected.clear();
      visible = files;
      review = (title: title, hint: hint, items: files, bulk: bulk, keep: keep);
    });
  }

  Future<void> compare() async {
    if (duplicates == null) {
      final job = StorageJob<Duplicates>();
      setState(() {
        checked = 0;
        cancel = job.cancel;
        message = null;
      });
      try {
        duplicates = await job.start(
          _compare(disk, report!.active.toList()),
          update,
        );
      } catch (_) {
        if (mounted) {
          setState(
            () => message = 'Could not compare files. Rescan to try again.',
          );
        }
      } finally {
        if (mounted) setState(() => cancel = null);
      }
    }
    final matches = duplicates;
    if (!mounted || matches == null) return;
    final skipped = matches.skipped > 0
        ? ' Skipped ${matches.skipped} unavailable files.'
        : '';
    open(
      'Duplicate files',
      'Each row is an extra copy. Filemate keeps the oldest matching file and compares both again before cleanup.$skipped',
      matches.copies,
      bulk: true,
      keep: matches.keep,
    );
  }

  void back() {
    setState(() {
      selected.clear();
      visible = [];
      review = null;
    });
  }

  bool eligible(Item file) =>
      file.folder ||
      groupOf(file) != FileGroup.temporary ||
      report!.scanned.difference(file.modified) >= tempAge;

  Future<void> move() async {
    if (selected.isEmpty || writing) return;
    final files = selected.toList();
    final agree = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Move to Trash?', style: face(21, weight: FontWeight.w700)),
        content: SizedBox(
          width: 360,
          child: Text(
            'Move ${amount(files.length)} (${bytes(fileBytes(files))}) to this library’s Trash? You can restore them there. To free space, empty Trash separately.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: danger),
            child: const Text('Move to Trash'),
          ),
        ],
      ),
    );
    if (agree != true || !mounted) return;
    setState(() => writing = true);
    String notice;
    try {
      final batch = await cleanFiles(disk, files, keep: review!.keep);
      if (!mounted) return;
      final model = widget.model;
      model.rewriteBatch({for (final old in batch.done.keys) old: null});
      if (model.clipSource?.root == disk.root) {
        model.clip.removeWhere(batch.done.containsKey);
        if (model.clip.isEmpty) model.cancelClip();
      }
      model.clear();
      notice =
          'Moved ${amount(batch.done.length)} to Trash. ${batch.failure ?? 'Empty Trash to free space.'}';
    } catch (_) {
      notice =
          'Some files could not be moved. Review Trash before trying again.';
    } finally {
      if (mounted) setState(() => writing = false);
    }
    if (mounted) await refresh(notice: notice);
  }

  @override
  Widget build(BuildContext context) {
    final body = PopScope(
      canPop: !writing && review == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && review != null && !writing) back();
      },
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(compact ? 14 : 24, 15, 12, 14),
              child: Row(
                children: [
                  if (review != null)
                    tool(
                      LucideIcons.arrowLeft,
                      'Storage overview',
                      writing ? null : back,
                    )
                  else
                    Icon(
                      LucideIcons.chartPie,
                      color: context.primary,
                      size: 23,
                    ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      review?.title ?? 'Storage & cleanup',
                      style: face(compact ? 18 : 22, weight: FontWeight.w700),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!working && review == null)
                    tool(LucideIcons.refreshCw, 'Rescan storage', refresh),
                  tool(
                    LucideIcons.x,
                    'Close storage',
                    writing ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Divider(color: context.line, height: 1),
            Expanded(
              child: working || writing || error != null
                  ? loading()
                  : review != null
                  ? details(review!)
                  : overview(report!),
            ),
          ],
        ),
      ),
    );
    if (compact) {
      return Dialog.fullscreen(backgroundColor: context.page, child: body);
    }
    return Dialog(
      backgroundColor: context.page,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(width: 790, height: 716, child: body),
    );
  }

  Widget loading() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (error == null)
            const CircularProgressIndicator()
          else
            Icon(LucideIcons.folderX, color: danger),
          const SizedBox(height: 16),
          Text(
            error ??
                (writing
                    ? 'Moving to Trash…'
                    : report == null
                    ? 'Measuring files…'
                    : 'Comparing file contents…'),
            style: face(16, weight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
          if (checked > 0 && !writing)
            Text(
              '${amount(checked)} checked',
              style: face(13, color: context.muted),
            ),
          if (working && report != null)
            TextButton(onPressed: cancel, child: const Text('Stop comparing')),
          if (error != null)
            TextButton(onPressed: refresh, child: const Text('Try again')),
        ],
      ),
    ),
  );

  Widget notice(String text) => Container(
    padding: const EdgeInsets.all(12),
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(
      color: context.wash,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(text, style: face(13, color: context.ink)),
  );

  Widget overview(StorageReport data) {
    final space = volume;
    final groups = FileGroup.values.toList()
      ..sort((a, b) {
        final diff = data.sizes[b]!.compareTo(data.sizes[a]!);
        return diff == 0 ? a.index.compareTo(b.index) : diff;
      });
    final graph = Center(
      child: SizedBox.square(
        dimension: compact ? 158 : 220,
        child: CustomPaint(
          painter: _StorageRing(data, groups, context.line),
          child: Center(
            child: FractionallySizedBox(
              widthFactor: .68,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('In library', style: face(12, color: context.muted)),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      bytes(data.total),
                      style: face(compact ? 24 : 31, weight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      amount(data.count),
                      style: face(13, color: context.muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final breakdown = Column(
      children: [
        if (!compact)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 23, 4),
            child: DefaultTextStyle.merge(
              style: face(11.5, color: context.muted, weight: FontWeight.w600),
              child: const Row(
                children: [
                  Expanded(child: Text('File type')),
                  SizedBox(
                    width: 54,
                    child: Text('Files', textAlign: TextAlign.right),
                  ),
                  SizedBox(
                    width: 84,
                    child: Text('Size', textAlign: TextAlign.right),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text('Share', textAlign: TextAlign.right),
                  ),
                ],
              ),
            ),
          ),
        for (final group in groups) groupRow(data, group),
      ],
    );
    return SingleChildScrollView(
      padding: EdgeInsets.all(compact ? 16 : 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (message != null) notice(message!),
          if (space != null && space.available * 10 < space.total)
            notice('Low space • Less than 10% of the drive is free.'),
          if (data.partial || data.skipped > 0)
            notice(
              'Partial totals. ${data.partial ? 'Reached the scan limit. ' : ''}${data.skipped > 0 ? 'Skipped ${data.skipped} unavailable entries.' : ''}',
            ),
          Row(
            children: [
              Icon(LucideIcons.hardDrive, color: context.muted, size: 17),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: disk.root,
                  child: Text(
                    p.basename(disk.root),
                    style: face(13, weight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (!compact && space != null)
                Text(
                  '${bytes(space.available)} free of ${bytes(space.total)} on drive',
                  style: face(13, color: context.muted),
                ),
            ],
          ),
          if (space != null) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: 1 - space.available / space.total,
                backgroundColor: context.line,
                color: context.primary,
                minHeight: 6,
              ),
            ),
            if (compact)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${bytes(space.available)} free of ${bytes(space.total)} on drive',
                  style: face(12, color: context.muted),
                ),
              ),
          ],
          const SizedBox(height: 18),
          if (compact) ...[
            graph,
            const SizedBox(height: 18),
            cleanup(data),
            const SizedBox(height: 20),
            Text('By file type', style: face(17, weight: FontWeight.w700)),
            const SizedBox(height: 6),
            breakdown,
          ] else ...[
            Row(
              children: [
                Expanded(flex: 4, child: graph),
                const SizedBox(width: 24),
                Expanded(flex: 6, child: breakdown),
              ],
            ),
            const SizedBox(height: 18),
            cleanup(data),
          ],
          const SizedBox(height: 16),
          if (data.active.isNotEmpty)
            _FolderMap(
              disk,
              data.active.toList(),
              (name, files) => open(name, 'Review files in this area.', files),
            ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Usage history',
              style: face(16, weight: FontWeight.w700),
            ),
            subtitle: const Text('Latest scan per day · up to 30 days'),
            children: [
              for (final sample in samples.reversed)
                ListTile(
                  dense: true,
                  title: Text(sample.split(' ').first),
                  trailing: Text(bytes(int.parse(sample.split(' ').last))),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'Library totals include Trash. ${hidden ? 'Hidden files included.' : 'Hidden files excluded.'} Links are skipped. File sizes may differ from space on disk.',
            style: face(12, color: context.muted),
          ),
        ],
      ),
    );
  }

  Widget groupRow(StorageReport data, FileGroup group) {
    final size = data.sizes[group]!;
    final files = data.groups[group]!;
    final fraction = data.total == 0 ? 0.0 : size / data.total;
    final label = fraction > 0 && fraction < .01
        ? '<1%'
        : '${(fraction * 100).round()}%';
    return Tap(
      files.isEmpty
          ? null
          : () {
              if (group == FileGroup.trash) {
                Navigator.pop(context, true);
              } else {
                open(
                  group.label,
                  group == FileGroup.temporary
                      ? 'Temporary files from the last 7 days are protected. Close the apps that created older files before cleanup.'
                      : 'Largest files first. Review your selection before moving anything to Trash.',
                  files,
                );
              }
            },
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: _palette[group],
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                group.label,
                style: face(13.5, weight: FontWeight.w600),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (!compact)
              SizedBox(
                width: 54,
                child: Text(
                  '${files.length}',
                  textAlign: TextAlign.right,
                  style: face(12, color: context.muted),
                ),
              ),
            const SizedBox(width: 6),
            SizedBox(
              width: 78,
              child: Text(
                bytes(size),
                textAlign: TextAlign.right,
                style: face(13, weight: FontWeight.w600),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                label,
                textAlign: TextAlign.right,
                style: face(12, color: context.muted),
              ),
            ),
            const SizedBox(width: 5),
            Icon(
              LucideIcons.chevronRight,
              size: 14,
              color: files.isEmpty ? context.line : context.muted,
            ),
          ],
        ),
      ),
    );
  }

  Widget cleanup(StorageReport data) {
    final matches = duplicates;
    final options =
        <
          ({
            String label,
            String detail,
            Color color,
            IconData icon,
            VoidCallback tap,
          })
        >[
          (
            label: 'Old temp files',
            detail: '${bytes(fileBytes(data.stale))} · 7+ days',
            color: _palette[FileGroup.temporary]!,
            icon: LucideIcons.brushCleaning,
            tap: () => open(
              'Old temp files',
              'Temporary and partial downloads last modified at least 7 days ago. Check that no app still needs them.',
              data.stale,
              bulk: true,
            ),
          ),
          (
            label: 'Duplicate files',
            detail: matches == null
                ? 'Compare files'
                : '${bytes(fileBytes(matches.copies))} extra',
            color: lavender,
            icon: LucideIcons.copy,
            tap: compare,
          ),
          (
            label: 'Large files',
            detail: '${bytes(fileBytes(data.large))} · 100 MB+',
            color: ocean,
            icon: LucideIcons.fileBox,
            tap: () => open(
              'Large files',
              'Files of at least 100 MB, excluding temporary files. Choose only files you no longer need.',
              data.large,
            ),
          ),
          (
            label: 'Review Trash',
            detail: '${bytes(data.sizes[FileGroup.trash]!)} in Trash',
            color: coral,
            icon: LucideIcons.trash2,
            tap: () => Navigator.pop(context, true),
          ),
          (
            label: 'Empty folders',
            detail: '${data.empty.length} folders',
            icon: LucideIcons.folder,
            color: ocean,
            tap: () => open(
              'Empty folders',
              'Only folders without any contents, including hidden files.',
              data.empty,
              bulk: true,
            ),
          ),
          (
            label: 'Similar photos',
            detail: 'Review pairs',
            icon: LucideIcons.images,
            color: lavender,
            tap: photos,
          ),
          (
            label: 'Screenshots',
            detail: '${data.screenshots.length} · 30+ days',
            icon: LucideIcons.camera,
            color: jade,
            tap: () => open(
              'Screenshots',
              'Screenshots last modified at least 30 days ago.',
              data.screenshots,
            ),
          ),
          (
            label: 'Downloads',
            detail: '${data.downloads.length} · 30+ days',
            icon: LucideIcons.download,
            color: coral,
            tap: () => open(
              'Downloads',
              'Last modified at least 30 days ago. Check which files you still use.',
              data.downloads,
            ),
          ),
        ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Clean up', style: face(17, weight: FontWeight.w700)),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, c) {
            final cols = c.maxWidth >= 640
                ? 4
                : c.maxWidth >= 250
                ? 2
                : 1;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final option in options)
                  SizedBox(
                    width: (c.maxWidth - 10 * (cols - 1)) / cols,
                    child: Tap(
                      option.tap,
                      Padding(
                        padding: EdgeInsets.all(compact ? 11 : 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Icon(
                                  option.icon,
                                  color: option.color,
                                  size: 20,
                                ),
                                Icon(
                                  LucideIcons.chevronRight,
                                  size: 15,
                                  color: context.muted,
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                option.label,
                                style: face(14, weight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 3),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                option.detail,
                                style: face(12, color: context.muted),
                              ),
                            ),
                          ],
                        ),
                      ),
                      radius: 14,
                      fill: context.side,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget details(_Review page) {
    final files = page.items;
    final all = visible.isNotEmpty && visible.every(selected.contains);
    final summary = selected.isEmpty
        ? '${amount(visible.length)} · ${bytes(fileBytes(visible))}'
        : '${selected.length} selected · ${bytes(fileBytes(selected))}';
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 16 : 24,
            12,
            compact ? 16 : 24,
            8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (MediaQuery.sizeOf(context).height -
                      MediaQuery.viewInsetsOf(context).bottom >
                  470)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(page.hint, style: face(13, color: context.muted)),
                ),
              if (files.isNotEmpty)
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: context.side,
                          hintText: 'Filter files',
                          prefixIcon: const Icon(LucideIcons.search, size: 18),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        style: face(14),
                        onChanged: (value) => setState(() {
                          final query = value.trim().toLowerCase();
                          visible = query.isEmpty
                              ? files
                              : files
                                    .where(
                                      (f) =>
                                          f.name.toLowerCase().contains(query),
                                    )
                                    .toList();
                          selected.retainAll(visible);
                        }),
                      ),
                    ),
                    if (page.bulk && visible.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(() {
                          if (all) {
                            selected.clear();
                          } else {
                            selected.addAll(visible);
                          }
                        }),
                        child: Text(all ? 'Clear' : 'Select all'),
                      ),
                  ],
                ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      files.isEmpty
                          ? 'No files to review'
                          : 'No matching files',
                      style: face(15, color: context.muted),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 15),
                  itemCount: visible.length,
                  itemBuilder: (context, i) => page.title != 'Similar photos'
                      ? entry(visible[i], page.keep?[visible[i].path])
                      : Column(
                          children: [
                            Row(
                              children: [
                                for (final item in [
                                  similar!.keep[visible[i].path]!,
                                  visible[i],
                                ])
                                  Expanded(
                                    child: Column(
                                      children: [
                                        Image.file(
                                          File(item.path),
                                          height: 132,
                                          cacheWidth: 360,
                                          errorBuilder: (_, _, _) =>
                                              const Icon(LucideIcons.imageOff),
                                        ),
                                        Text(
                                          item.name,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            entry(visible[i], similar!.keep[visible[i].path]),
                          ],
                        ),
                ),
        ),
        Divider(height: 1, color: context.line),
        Padding(
          padding: EdgeInsets.all(compact ? 10 : 16),
          child: Row(
            children: [
              Expanded(
                child: Text(summary, style: face(13, weight: FontWeight.w600)),
              ),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: selected.isEmpty ? null : move,
                child: const Text('Move to Trash'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget entry(Item file, Item? keeper) {
    final enabled = eligible(file);
    final active = selected.contains(file);
    final path = p.relative(file.path, from: disk.root);
    final original = keeper == null
        ? null
        : p.relative(keeper.path, from: disk.root);
    void toggle() => setState(() {
      if (!selected.add(file)) selected.remove(file);
    });
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Tap(
        enabled ? toggle : null,
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 10, 12, 10),
          child: Row(
            children: [
              Checkbox(
                value: active,
                onChanged: enabled ? (_) => toggle() : null,
              ),
              if (!compact) ...[
                FileArt(file, size: 34, thumbnail: false),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      style: face(14, weight: FontWeight.w600),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${dateLabel(file.modified)}  ·  ${p.dirname(path) == '.' ? 'Library' : p.dirname(path)}',
                      style: face(12, color: context.muted),
                    ),
                    if (original != null)
                      Text(
                        'Keeping $original',
                        style: face(12, color: context.primary),
                      ),
                    if (!enabled)
                      Text(
                        'Recent · protected',
                        style: face(12, color: context.primary),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(bytes(file.size), style: face(13, weight: FontWeight.w600)),
            ],
          ),
        ),
        fill: active ? context.wash : null,
      ),
    );
  }
}

class _StorageRing extends CustomPainter {
  final StorageReport report;
  final List<FileGroup> groups;
  final Color empty;
  _StorageRing(this.report, this.groups, this.empty);

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.shortestSide * .098;
    final rect = (Offset.zero & size).deflate(width * .52);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    if (report.total == 0) {
      canvas.drawOval(rect, paint..color = empty);
      return;
    }
    var angle = -math.pi / 2;
    for (final group in groups) {
      final value = report.sizes[group]!;
      if (value == 0) continue;
      final sweep = 2 * math.pi * value / report.total;
      final gap = value == report.total ? 0.0 : math.min(.032, sweep * .18);
      canvas.drawArc(
        rect,
        angle + gap / 2,
        sweep - gap,
        false,
        paint..color = _palette[group]!,
      );
      angle += sweep;
    }
  }

  @override
  bool shouldRepaint(_StorageRing old) =>
      report != old.report || empty != old.empty;
}

typedef _Region = ({String name, List<Item> files, int size});

class _FolderMap extends StatelessWidget {
  final Library fs;
  final List<Item> items;
  final void Function(String, List<Item>) open;
  const _FolderMap(this.fs, this.items, this.open);
  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<Item>>{};
    for (final file in items) {
      if (file.size <= 0) continue;
      final parts = p.split(p.relative(file.path, from: fs.root));
      (grouped[parts.length == 1 ? 'Top-level files' : parts.first] ??= []).add(
        file,
      );
    }
    final list = [
      for (final entry in grouped.entries)
        (name: entry.key, files: entry.value, size: fileBytes(entry.value)),
    ]..sort((a, b) => b.size.compareTo(a.size));
    if (list.isEmpty) return const SizedBox.shrink();
    if (list.length > 10) {
      final rest = list.skip(9).expand((x) => x.files).toList();
      list.removeRange(9, list.length);
      list.add((name: 'Other folders', files: rest, size: fileBytes(rest)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Folder map', style: face(17, weight: FontWeight.w700)),
        const SizedBox(height: 10),
        SizedBox(
          height: 200,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: region(list, 0),
          ),
        ),
      ],
    );
  }

  Widget region(List<_Region> group, int index) {
    if (group.length == 1) {
      final area = group.single;
      return Tooltip(
        message: '${area.name} · ${bytes(area.size)}',
        child: Material(
          color: const [
            Color(0xff5755cb),
            Color(0xff167a86),
            Color(0xff336ac4),
            Color(0xff9653bc),
            Color(0xffb64d61),
          ][index % 5],
          child: InkWell(
            onTap: () => open(area.name, area.files),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${area.name}\n${bytes(area.size)}',
                  style: face(16, color: Colors.white, weight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final total = group.fold<int>(0, (n, x) => n + x.size);
    int i = 0, size = 0;
    do {
      size += group[i++].size;
    } while (i < group.length - 1 && size * 2 < total);
    final scale = (size * 10000 ~/ total).clamp(1, 9999);
    return LayoutBuilder(
      builder: (_, box) => Flex(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        direction: box.maxWidth > box.maxHeight
            ? Axis.horizontal
            : Axis.vertical,
        children: [
          Expanded(flex: scale, child: region(group.take(i).toList(), index)),
          Expanded(
            flex: 10000 - scale,
            child: region(group.skip(i).toList(), index + i),
          ),
        ],
      ),
    );
  }
}
