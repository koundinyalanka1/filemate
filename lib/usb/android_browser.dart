import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../browser.dart';
import 'transfer.dart';
import '../design.dart';
import '../library.dart';
import 'devices.dart';

/// A live view of Android storage, isolated from local file actions and shortcuts.
class AndroidBrowser extends StatefulWidget {
  final DeviceHub hub;
  final Browser? model;
  final Library library;
  final String destination;
  final bool showHidden;
  const AndroidBrowser({
    super.key,
    required this.hub,
    this.model,
    required this.library,
    required this.destination,
    this.showHidden = false,
  });

  @override
  State<AndroidBrowser> createState() => _AndroidBrowserState();
}

class _AndroidBrowserState extends State<AndroidBrowser> {
  DeviceHub get hub => widget.hub;
  final filter = TextEditingController();
  final scroll = ScrollController();
  Connection mode = Connection.mtp;
  bool manual = false;
  Device? phone;
  List<Entry> path = [];
  List<Entry> items = [];
  int ticket = 0;
  bool loading = false;
  String? error;
  String? copying;
  String? status;
  bool failed = false;
  bool get busy => task != null || copying != null;
  bool get ready => phone?.state == DeviceState.ready;
  bool get mtp => mode == Connection.mtp;

  @override
  void initState() {
    super.initState();
    if (hub.adbOnly) {
      mode = Connection.adb;
      manual = true;
    }
    if (network) {
      mode = Connection.webdav;
      manual = true;
    }
    searchFocus.addListener(focusChanged);
    hub.addListener(changed);
    changed();
  }

  @override
  void dispose() {
    hub.removeListener(changed);
    if (mtp) unawaited(hub.mtp.release());
    searchFocus.dispose();
    filter.dispose();
    scroll.dispose();
    super.dispose();
  }

  void focusChanged() => setState(() {});

  void changed() {
    if (busy) return;
    // Prefer MTP on first connection. Respect an explicit tab choice even
    // while the user is changing USB mode or accepting the debugging prompt.
    var next = mode;
    if (!manual && (!ready || !hub.devices(mode).contains(phone))) {
      next = hub.hasMtp || hub.devices(Connection.adb).isEmpty
          ? Connection.mtp
          : Connection.adb;
    }
    final devices = hub.devices(next);
    final selected =
        devices.where((d) => next == mode && d.id == phone?.id).firstOrNull ??
        devices.where((d) => d.state == DeviceState.ready).firstOrNull ??
        devices.firstOrNull;
    if (next != mode || selected != phone) {
      select(next, selected);
    } else {
      setState(() {});
    }
  }

  void select(Connection next, Device? selected) {
    if (mtp && phone != null) unawaited(hub.mtp.release());
    ++ticket;
    setState(() {
      mode = next;
      phone = selected;
      path = [];
      items = [];
      loading = false;
      status = error = null;
      filter.clear();
      this.selected.clear();
    });
    if (ready) load([], enterStorage: true);
  }

  Future<void> load(List<Entry> trail, {bool enterStorage = false}) async {
    final current = phone;
    if (current == null || !ready || busy) return;
    final request = ++ticket;
    final source = hub.source(mode);
    setState(() {
      loading = true;
      error = status = null;
      path = trail;
      items = [];
      filter.clear();
      selected.clear();
    });
    try {
      var entries = await source.list(current, trail.lastOrNull);
      if (!mounted || request != ticket) return;
      if (mtp && enterStorage && entries.length == 1 && entries.single.folder) {
        path = [entries.single];
        entries = await source.list(current, entries.single);
      }
      if (!mounted || request != ticket) return;
      items =
          entries
              .where((e) => widget.showHidden || !e.name.startsWith('.'))
              .toList()
            ..sort((a, b) {
              if (a.folder != b.folder) return a.folder ? -1 : 1;
              return a.name.toLowerCase().compareTo(b.name.toLowerCase());
            });
    } catch (e) {
      if (mounted && request == ticket) error = explain(e);
    } finally {
      if (mounted && request == ticket) {
        setState(() => loading = false);
      }
    }
  }

  Future<void> refresh() async {
    final previous = ticket;
    await hub.refresh();
    if (!mounted || previous != ticket || !ready) return;
    // Open a fresh session if the previous one went away.
    final reset = error != null && mtp;
    await load(reset ? [] : path, enterStorage: reset || path.isEmpty);
  }

  Future<void> copy(Entry file) async {
    if (busy || !ready) return;
    setState(() {
      copying = file.name;
      failed = false;
      status = null;
    });
    try {
      final saved = await importFromPhone(
        hub.source(mode),
        phone!,
        file,
        widget.library,
        widget.destination,
      );
      status =
          'Saved ${p.basename(saved)} to ${p.basename(widget.destination)}';
    } catch (e) {
      failed = true;
      status = explain(e);
    } finally {
      if (mounted) {
        setState(() => copying = null);
        changed();
      }
    }
  }

  final selected = <String>{};
  final searchFocus = FocusNode();
  TransferProgress? task;
  bool get network => hub.server != null;
  bool get readOnly => network && hub.source(mode) is! PhoneWriter;
  bool get copyOnly => hub.source(mode) is CopyOnly;
  String get localName => Platform.isMacOS
      ? 'Mac'
      : hub.adbOnly
      ? 'computer'
      : network
      ? 'device'
      : 'Mac';
  Browser? get model => widget.model;
  bool get volumeList => mtp && path.isEmpty;

  void toggle(Entry entry) {
    if (busy || volumeList) return;
    setState(() {
      if (!selected.add(entry.id)) selected.remove(entry.id);
    });
  }

  void remember(bool cut) {
    if (!ready ||
        busy ||
        selected.isEmpty ||
        volumeList ||
        cut && (readOnly || copyOnly)) {
      return;
    }
    final clip = PhoneClip(
      hub.source(mode),
      phone!,
      mode,
      path,
      items.where((e) => selected.contains(e.id)),
      cut,
    );
    setState(() {
      model?.remoteClipboard(clip);
      selected.clear();
      status = null;
    });
  }

  Future<void> paste({bool local = false}) async {
    final b = model;
    if (b == null ||
        b.clipCount == 0 ||
        !ready ||
        busy ||
        loading ||
        local && b.remote?.source != hub.source(mode) ||
        copyOnly && b.moving ||
        !local && (volumeList || readOnly)) {
      return;
    }
    final remote = b.remote;
    final source = hub.source(mode);
    final job = TransferProgress(b.clipCount, b.moving);
    setState(() {
      task = job;
      status = null;
      failed = false;
      selected.clear();
    });
    try {
      final transfer = RemoteTransfer(source, phone!, job);
      final Batch result;
      if (local && remote != null) {
        result = await transfer.download(
          remote,
          widget.library,
          widget.destination,
        );
      } else if (remote != null) {
        result = await transfer.within(remote, path);
      } else {
        result = await transfer.upload(b.clipSource!, b.clip, path.lastOrNull);
        if (b.moving && b.clipSource?.root == b.root) {
          b.rewriteBatch({for (final old in result.done.keys) old: null});
        }
      }
      b.finishPaste(result);
      failed = result.failure != null;
      status =
          result.failure ??
          '${job.move ? "Moved" : "Copied"} ${amount(result.done.length, "item")}${local ? " to ${p.basename(widget.destination)}" : ""}';
    } catch (e) {
      failed = true;
      status = explain(e);
    } finally {
      job.dispose();
      if (mounted) {
        final message = status;
        final old = phone;
        setState(() => task = null);
        changed();
        if (old == phone && ready) {
          await load(path);
          if (mounted && old == phone) setState(() => status = message);
        }
      }
    }
  }

  Widget clipboardBar(List<Entry> rows, bool compact) {
    final b = model!;
    final incoming = b.remote;
    final selecting = selected.isNotEmpty;
    final compatible =
        incoming == null ||
        (incoming.source == hub.source(mode) && incoming.device == phone);
    return Container(
      color: context.wash,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Row(
        children: [
          tool(
            LucideIcons.x,
            selecting ? 'Clear selection' : 'Cancel transfer',
            busy
                ? null
                : () => setState(() {
                    if (selecting) {
                      selected.clear();
                    } else {
                      b.cancelClip();
                    }
                  }),
          ),
          Expanded(
            child: Text(
              selecting
                  ? '${selected.length} selected'
                  : compatible
                  ? '${b.moving ? "Move" : "Copy"} ${amount(b.clipCount, "item")}'
                  : 'Return to the original connection',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: face(13, weight: FontWeight.w600),
            ),
          ),
          if (selecting) ...[
            tool(
              LucideIcons.listChecks,
              'Select all',
              () => setState(() => selected.addAll(rows.map((e) => e.id))),
            ),
            tool(LucideIcons.copy, 'Copy', () => remember(false)),
            if (!readOnly && !copyOnly)
              tool(LucideIcons.scissors, 'Cut', () => remember(true)),
          ] else if (compatible) ...[
            if (incoming != null)
              if (compact)
                tool(
                  LucideIcons.download,
                  'Paste on $localName',
                  () => paste(local: true),
                )
              else
                TextButton(
                  onPressed: () => paste(local: true),
                  child: Text('Paste on $localName'),
                ),
            if (!readOnly)
              TextButton(
                onPressed: volumeList || copyOnly && b.moving
                    ? null
                    : () => paste(),
                child: const Text('Paste here'),
              ),
          ],
        ],
      ),
    );
  }

  Widget shortcuts(Widget child, List<Entry> rows) {
    SingleActivator key(LogicalKeyboardKey code) => SingleActivator(
      code,
      meta: Platform.isMacOS,
      control: !Platform.isMacOS,
    );
    return CallbackShortcuts(
      bindings: {
        if (!busy && !loading && !searchFocus.hasFocus && model != null) ...{
          key(LogicalKeyboardKey.keyC): () => remember(false),
          key(LogicalKeyboardKey.keyX): () => remember(true),
          key(LogicalKeyboardKey.keyV): () => paste(local: readOnly),
          key(LogicalKeyboardKey.keyA): () {
            if (!volumeList) {
              setState(() => selected.addAll(rows.map((e) => e.id)));
            }
          },
        },
      },
      child: Focus(autofocus: true, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = filter.text.trim().toLowerCase();
    final rows = query.isEmpty
        ? items
        : items.where((e) => e.name.toLowerCase().contains(query)).toList();
    return shortcuts(
      PopScope(
        canPop: !busy,
        child: Dialog(
          insetPadding: const EdgeInsets.all(16),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 904, maxHeight: 670),
            child: LayoutBuilder(
              builder: (context, box) {
                final compact = box.maxWidth < 590;
                final inset = compact ? 14.0 : 24.0;
                final contents = Column(
                  children: [
                    Container(
                      color: context.side,
                      padding: EdgeInsets.fromLTRB(inset, 16, inset, 14),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  color: jade.withValues(alpha: .13),
                                  borderRadius: BorderRadius.circular(13),
                                ),
                                padding: const EdgeInsets.all(10),
                                child: Icon(
                                  network
                                      ? LucideIcons.network
                                      : LucideIcons.smartphone,
                                  color: jade,
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      network
                                          ? (readOnly
                                                ? 'Shared files'
                                                : 'Network files')
                                          : 'Android files',
                                      style: face(20, weight: FontWeight.w700),
                                    ),
                                    deviceMenu(),
                                  ],
                                ),
                              ),
                              if (!compact && !network && !hub.adbOnly) tabs(),
                              const SizedBox(width: 6),
                              tool(
                                LucideIcons.refreshCw,
                                'Refresh devices',
                                busy || loading ? null : refresh,
                              ),
                              tool(
                                LucideIcons.x,
                                'Close',
                                busy ? null : () => Navigator.pop(context),
                              ),
                            ],
                          ),
                          if (compact && !network && !hub.adbOnly)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: tabs(),
                            ),
                        ],
                      ),
                    ),
                    if (busy || loading)
                      const LinearProgressIndicator(minHeight: 2)
                    else
                      Divider(height: 2, color: context.line),
                    if (ready)
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: inset,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            tool(
                              LucideIcons.arrowUp,
                              'Parent folder',
                              busy || loading || path.isEmpty
                                  ? null
                                  : () =>
                                        load(path.sublist(0, path.length - 1)),
                            ),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  reverse: true,
                                  child: Row(
                                    children: [
                                      for (
                                        int i = 0;
                                        i <= path.length;
                                        i++
                                      ) ...[
                                        if (i > 0)
                                          Icon(
                                            LucideIcons.chevronRight,
                                            size: 14,
                                            color: context.muted,
                                          ),
                                        Tap(
                                          busy || loading || i == path.length
                                              ? null
                                              : () => load(path.sublist(0, i)),
                                          Padding(
                                            padding: const EdgeInsets.all(8),
                                            child: Text(
                                              i == 0
                                                  ? (mtp
                                                        ? 'Storage'
                                                        : network
                                                        ? 'Root'
                                                        : 'Shared storage')
                                                  : path[i - 1].name,
                                              style: face(
                                                13,
                                                color: i == path.length
                                                    ? context.ink
                                                    : context.muted,
                                                weight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: compact ? 110 : 205,
                              height: 38,
                              child: TextField(
                                controller: filter,
                                focusNode: searchFocus,
                                onChanged: (_) =>
                                    setState(() => selected.clear()),
                                style: face(13),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: compact
                                      ? 'Filter'
                                      : 'Filter this folder',
                                  prefixIcon: const Icon(
                                    LucideIcons.search,
                                    size: 16,
                                  ),
                                  prefixIconConstraints: const BoxConstraints(
                                    minWidth: 34,
                                  ),
                                  filled: true,
                                  fillColor: context.side,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (model != null &&
                        ready &&
                        !loading &&
                        !busy &&
                        (selected.isNotEmpty ||
                            (model!.clipCount > 0 &&
                                (!readOnly ||
                                    model!.remote?.source ==
                                        hub.source(mode)))))
                      clipboardBar(rows, compact),
                    Expanded(
                      child: !ready || error != null
                          ? guidance()
                          : loading
                          ? const Center(child: CircularProgressIndicator())
                          : rows.isEmpty
                          ? Center(
                              child: Text(
                                query.isEmpty
                                    ? 'This folder is empty'
                                    : 'No matching items',
                                style: face(14, color: context.muted),
                              ),
                            )
                          : Scrollbar(
                              controller: scroll,
                              child: ListView.builder(
                                key: ValueKey(ticket),
                                controller: scroll,
                                padding: EdgeInsets.symmetric(
                                  horizontal: inset - 6,
                                ),
                                itemCount: rows.length,
                                itemBuilder: (_, i) => row(rows[i], compact),
                              ),
                            ),
                    ),
                    Divider(height: 1, color: context.line),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: inset,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            busy
                                ? LucideIcons.download
                                : status != null
                                ? (failed
                                      ? LucideIcons.circleAlert
                                      : LucideIcons.circleCheck)
                                : LucideIcons.hardDrive,
                            size: 16,
                            color: status == null
                                ? context.primary
                                : (failed ? danger : jade),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Tooltip(
                              message: widget.destination,
                              child: Text(
                                busy
                                    ? 'Copying $copying…'
                                    : status ??
                                          'Copy to ${p.basename(widget.destination)} on this $localName',
                                style: face(12.5, color: context.muted),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          if (!compact && ready && !loading && error == null)
                            Text(
                              amount(rows.length, 'item'),
                              style: face(12, color: context.muted),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
                if (task == null) return contents;
                return Stack(
                  children: [
                    contents,
                    Positioned.fill(
                      child: ColoredBox(
                        color: const Color(0x44000000),
                        child: Center(child: TransferCard(task!)),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
      rows,
    );
  }

  Widget deviceMenu() {
    final devices = hub.devices(mode);
    final selectable = devices.length > 1;
    final label = Text(
      phone?.name ??
          (hub.attached
              ? 'Android device detected'
              : 'Watching for Android devices'),
      style: face(12.5, color: context.muted),
      overflow: TextOverflow.ellipsis,
      maxLines: 1,
    );
    if (!selectable) return label;
    return PopupMenuButton<Device>(
      tooltip: 'Choose a device',
      enabled: !busy,
      onSelected: (d) => select(mode, d),
      itemBuilder: (_) => [
        for (final d in devices)
          PopupMenuItem(value: d, child: Text('${d.name} · ${d.id}')),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: label),
          const SizedBox(width: 5),
          Icon(LucideIcons.chevronDown, size: 14, color: context.muted),
        ],
      ),
    );
  }

  Widget tabs() => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: context.page,
      borderRadius: BorderRadius.circular(13),
      border: Border.all(color: context.line),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final tab in const [Connection.mtp, Connection.adb])
          Tap(
            busy
                ? null
                : () {
                    manual = true;
                    if (mode == tab) return;
                    final options = hub.devices(tab);
                    select(
                      tab,
                      options
                              .where((d) => d.state == DeviceState.ready)
                              .firstOrNull ??
                          options.firstOrNull,
                    );
                  },
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color:
                          hub
                              .devices(tab)
                              .any((d) => d.state == DeviceState.ready)
                          ? jade
                          : context.muted.withValues(alpha: .45),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    tab.name.toUpperCase(),
                    style: face(
                      13,
                      weight: FontWeight.w700,
                      color: tab == mode ? context.primary : context.muted,
                    ),
                  ),
                ],
              ),
            ),
            fill: tab == mode ? context.wash : null,
            radius: 9,
          ),
      ],
    ),
  );

  Widget guidance() {
    final (title, detail) = switch ((mode, phone?.state)) {
      (Connection.adb, DeviceState.unauthorized) => (
        hub.adbOnly ? 'Approve this computer' : 'Approve this Mac',
        'Unlock your phone and accept the USB debugging prompt. Your folders will appear automatically.',
      ),
      (Connection.adb, DeviceState.offline) => (
        'ADB is offline',
        'Unlock your phone and reconnect the USB cable.',
      ),
      (Connection.adb, _) => (
        'Connect with ADB',
        'Authorize this computer with Android USB debugging or use Android Wireless debugging with a paired, connected Platform Tools session.',
      ),
      _ => (
        'Connect with MTP',
        'Unlock your Android phone, connect a USB data cable and choose File transfer in the USB notification. USB debugging can stay off.',
      ),
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: context.wash,
                ),
                child: Icon(
                  network ? LucideIcons.network : LucideIcons.cable,
                  size: 33,
                  color: context.primary,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                error == null ? title : 'Can’t open this folder',
                style: face(21, weight: FontWeight.w700),
              ),
              const SizedBox(height: 9),
              Text(
                error ?? [detail, ?hub.error(mode)].join('\n\n'),
                textAlign: TextAlign.center,
                style: face(14, color: context.muted),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: FilledButton(
                    onPressed: refresh,
                    child: const Text('Try again'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget row(Entry entry, bool compact) {
    final modified = entry.modified > 0 && entry.modified < 8640000000000
        ? DateTime.fromMillisecondsSinceEpoch(entry.modified * 1000)
        : null;
    final art = Item(
      entry.name,
      modified ?? DateTime.fromMillisecondsSinceEpoch(0),
      entry.size,
      entry.folder,
    );
    return Tap(
      busy
          ? null
          : entry.folder && selected.isEmpty
          ? () => load([...path, entry])
          : () => toggle(entry),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: Row(
          children: [
            if (model != null && !volumeList)
              tool(
                selected.contains(entry.id)
                    ? LucideIcons.circleCheck
                    : LucideIcons.circle,
                'Select ${entry.name}',
                busy ? null : () => toggle(entry),
                color: selected.contains(entry.id)
                    ? context.primary
                    : context.muted,
                width: 32,
                size: 16,
              ),
            FileArt(art, size: 34, thumbnail: false),
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                entry.name,
                style: face(14, weight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (!compact)
              SizedBox(
                width: 140,
                child: Text(
                  modified == null ? '' : dateLabel(modified),
                  style: face(12, color: context.muted),
                ),
              ),
            if (!compact || !entry.folder || mtp && path.isEmpty)
              SizedBox(
                width: 85,
                child: Text(
                  entry.size < 0 || (entry.folder && !(mtp && path.isEmpty))
                      ? ''
                      : bytes(entry.size),
                  textAlign: TextAlign.right,
                  style: face(12.5, color: context.muted),
                ),
              ),
            const SizedBox(width: 8),
            if (entry.folder)
              SizedBox.square(
                dimension: 38,
                child: Icon(
                  LucideIcons.chevronRight,
                  size: 16,
                  color: context.muted,
                ),
              )
            else
              tool(
                LucideIcons.download,
                'Copy ${entry.name} to $localName',
                busy ? null : () => copy(entry),
                color: context.primary,
              ),
          ],
        ),
      ),
    );
  }
}
