part of 'main.dart';

extension _DeskActions on _WorkspaceState {
  Future<void> desk() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _Desk(b, devices),
    );
    if (mounted) b.refresh();
  }
}

class _Pane {
  final List<Endpoint> tabs;
  int current = 0;
  Endpoint get here => tabs[current];
  _Pane(Endpoint first) : tabs = [first];
}

class _Desk extends StatefulWidget {
  final Browser model;
  final DeviceHub? hub;
  const _Desk(this.model, this.hub);
  @override
  State<_Desk> createState() => _DeskState();
}

class _DeskState extends State<_Desk> {
  late final panes = [
    _Pane(Endpoint.local(widget.model.fs, widget.model.destination)),
    _Pane(Endpoint.local(widget.model.fs)),
  ];
  final queue = CopyQueue();
  final sources = <PhoneFiles>{};
  bool history = false;
  int revision = 0;
  int active = 0;
  bool get locked =>
      queue.tasks.any((t) => t.running || !t.complete && t.failure == null);
  @override
  void initState() {
    super.initState();
    queue.addListener(changed);
  }

  void changed() {
    if (mounted) {
      setState(() {
        if (queue.active == null) revision++;
      });
    }
  }

  @override
  void dispose() {
    queue.removeListener(changed);
    for (final source in sources) {
      unawaited(source.release());
    }
    queue.dispose();
    super.dispose();
  }

  void add(_Pane pane, Endpoint endpoint) {
    setState(() {
      pane.current = pane.tabs.length;
      pane.tabs.add(endpoint);
    });
  }

  Future<void> connect(_Pane pane, String value) async {
    try {
      if (value == 'tab') {
        add(pane, pane.here);
        return;
      }
      if (value == 'library') {
        add(pane, Endpoint.local(widget.model.fs));
        return;
      }
      if (value == 'folder') {
        final folder = await getDirectoryPath();
        if (mounted && folder != null) {
          add(pane, Endpoint.local(Library(folder)));
        }
        return;
      }
      if (value == 'network') {
        final result = await showDialog<Object>(
          context: context,
          builder: (_) => _Locations(widget.model.preferences),
        );
        if (result == 'icloud' && mounted) {
          final files = await openFiles();
          for (final file in files) {
            await widget.model.fs.importItem(
              file.path,
              widget.model.destination,
            );
          }
          changed();
          return;
        }
        if (result == 'mounted' && mounted) {
          await connect(pane, 'folder');
          return;
        }
        if (result is! PhoneFiles) return;
        final location = (await result.discover()).single;
        if (!mounted) {
          await result.release();
          return;
        }
        sources.add(result);
        add(pane, Endpoint.server(result, location));
        return;
      }
      final mode = Connection.values.byName(value);
      final hub = widget.hub!;
      final devices = hub
          .devices(mode)
          .where((e) => e.state == DeviceState.ready);
      final device = await showDialog<Device>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('Choose ${mode.name.toUpperCase()} device'),
          children: [
            if (devices.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Connect and unlock your Android device first.'),
              ),
            for (final d in devices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, d),
                child: Text(d.name),
              ),
          ],
        ),
      );
      if (mounted && device != null) {
        final files = hub.source(mode);
        sources.add(files);
        add(pane, Endpoint.server(files, device, mode: mode));
      }
    } catch (e) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(explain(e)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      }
    }
  }

  void submit(int side, List<Entry> files) {
    queue.enqueue(CopyTask(panes[side].here, panes[1 - side].here, files));
  }

  Widget panel(int side) {
    final pane = panes[side];
    final here = pane.here;
    final other = panes[1 - side].here;
    final canSend =
        other.writable &&
        (here.disk != null || other.disk != null) &&
        !(here.root && here.mode == Connection.mtp);
    return DragTarget<(int, List<Entry>)>(
      onWillAcceptWithDetails: (d) =>
          d.data.$1 != side &&
          here.writable &&
          (here.disk != null || other.disk != null),
      onAcceptWithDetails: (d) => submit(d.data.$1, d.data.$2),
      builder: (context, incoming, _) => Container(
        decoration: BoxDecoration(
          color: context.page,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: incoming.isEmpty ? context.line : context.primary,
            width: 2,
          ),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (i, tab) in pane.tabs.indexed)
                          Padding(
                            padding: const EdgeInsets.all(4),
                            child: Tap(
                              () => setState(() => pane.current = i),
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 12,
                                  right: 6,
                                ),
                                child: Row(
                                  children: [
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 130,
                                        minHeight: 36,
                                      ),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          tab.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: face(
                                            13,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (pane.tabs.length > 1)
                                      tool(
                                        LucideIcons.x,
                                        'Close tab',
                                        () => setState(() {
                                          pane.tabs.removeAt(i);
                                          if (i < pane.current ||
                                              pane.current ==
                                                  pane.tabs.length) {
                                            pane.current--;
                                          }
                                        }),
                                        size: 14,
                                        width: 30,
                                      ),
                                  ],
                                ),
                              ),
                              fill: i == pane.current ? context.wash : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Add location',
                  icon: const Icon(LucideIcons.plus, size: 19),
                  onSelected: (v) => connect(pane, v),
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'tab', child: Text('New tab')),
                    const PopupMenuItem(
                      value: 'library',
                      child: Text('Current library'),
                    ),
                    if (!mobile)
                      const PopupMenuItem(
                        value: 'folder',
                        child: Text('Open folder'),
                      ),
                    const PopupMenuItem(
                      value: 'network',
                      child: Text('Network or cloud'),
                    ),
                    if (widget.hub != null) ...[
                      if (!widget.hub!.adbOnly)
                        const PopupMenuItem(
                          value: 'mtp',
                          child: Text('Android · MTP'),
                        ),
                      const PopupMenuItem(
                        value: 'adb',
                        child: Text('Android · ADB'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            Expanded(
              child: _PaneFiles(
                key: ValueKey((here, revision, side)),
                here: here,
                hidden: widget.model.hidden,
                side: side,
                send: canSend ? (files) => submit(side, files) : null,
                open: (next) => setState(() => pane.tabs[pane.current] = next),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget task(CopyTask t) {
    final rate = t.rate;
    final size = t.size;
    final eta = rate > 0 && size != null && size > t.bytes
        ? ' · ${((size - t.bytes) / rate).ceil()}s left'
        : '';
    final job = t.progress;
    final count = t.finished + (job?.done ?? 0);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Icon(
            t.complete ? LucideIcons.circleCheck : LucideIcons.copy,
            color: t.complete ? jade : context.primary,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${t.from.title} → ${t.to.title}',
                  style: face(14, weight: FontWeight.w700),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  '${t.status} · $count/${t.total}${t.running && !t.held ? " · ${bytes(rate)}/s$eta" : ""}',
                  style: face(
                    12,
                    color: t.failure != null ? danger : context.muted,
                  ),
                ),
                if (t.running) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: size != null && size > 0
                        ? (t.bytes / size).clamp(0.0, 1.0)
                        : count / t.total,
                  ),
                ],
              ],
            ),
          ),
          if (!t.complete && t.failure == null)
            tool(
              t.held ? LucideIcons.play : LucideIcons.pause,
              t.held ? 'Resume' : 'Pause',
              () => queue.pause(t),
            ),
          if (t.failure != null)
            tool(
              LucideIcons.rotateCw,
              'Retry unfinished items',
              () => queue.retry(t),
            ),
          tool(
            LucideIcons.x,
            t.running ? 'Stop' : 'Remove',
            () => queue.cancel(t),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 730;
    return Dialog.fullscreen(
      backgroundColor: context.side,
      child: SafeArea(
        child: PopScope(
          canPop: !locked,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        history ? 'Transfers' : 'Split view',
                        style: face(21, weight: FontWeight.w700),
                      ),
                    ),
                    if (!history)
                      tool(
                        LucideIcons.gitCompareArrows,
                        'Compare and sync',
                        locked ? null : compareFolders,
                      ),
                    TextButton.icon(
                      onPressed: () => setState(() => history = !history),
                      icon: Icon(
                        history
                            ? LucideIcons.columns2
                            : LucideIcons.arrowRightLeft,
                        size: 17,
                      ),
                      label: Text(
                        history ? 'Files' : 'Queue (${queue.tasks.length})',
                      ),
                    ),
                    tool(
                      LucideIcons.x,
                      locked
                          ? 'Finish or cancel transfers to close'
                          : 'Close split view',
                      locked ? null : () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              if (narrow && !history)
                Row(
                  children: [
                    for (final i in [0, 1])
                      Expanded(
                        child: TextButton(
                          onPressed: () => setState(() => active = i),
                          child: Text(
                            'Pane ${i + 1} · ${panes[i].here.title}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: face(
                              14,
                              color: i == active
                                  ? context.primary
                                  : context.muted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: history
                      ? queue.tasks.isEmpty
                            ? const Center(
                                child: Text('No transfers in this session'),
                              )
                            : ListView(
                                children: queue.tasks.reversed
                                    .map(task)
                                    .toList(),
                              )
                      : narrow
                      ? panel(active)
                      : Row(
                          children: [
                            Expanded(child: panel(0)),
                            const SizedBox(width: 10),
                            Expanded(child: panel(1)),
                          ],
                        ),
                ),
              ),
              if (!history && queue.tasks.isNotEmpty)
                task(queue.active ?? queue.tasks.last)
              else
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    history
                        ? 'Pauses take effect at the next local chunk or remote file.'
                        : 'Choose folders on both sides. Drag or select items to copy.',
                    style: face(12, color: context.muted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaneFiles extends StatefulWidget {
  final Endpoint here;
  final int side;
  final bool hidden;
  final ValueChanged<List<Entry>>? send;
  final ValueChanged<Endpoint> open;
  const _PaneFiles({
    super.key,
    required this.here,
    required this.side,
    required this.hidden,
    required this.send,
    required this.open,
  });
  @override
  State<_PaneFiles> createState() => _PaneFilesState();
}

class _PaneFilesState extends State<_PaneFiles> {
  late Future<List<Entry>> result = widget.here.list(widget.hidden);
  final selected = <Entry>{};
  @override
  Widget build(BuildContext context) {
    final here = widget.here;
    return Column(
      children: [
        Divider(height: 1, color: context.line),
        Row(
          children: [
            tool(
              LucideIcons.arrowUp,
              'Up',
              here.root ? null : () => widget.open(here.up),
            ),
            Expanded(
              child: Tooltip(
                message: here.label,
                child: Text(
                  here.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: face(12, color: context.muted),
                ),
              ),
            ),
            tool(
              LucideIcons.refreshCw,
              'Reload',
              () => setState(() {
                selected.clear();
                result = here.list(widget.hidden);
              }),
            ),
          ],
        ),
        Expanded(
          child: FutureBuilder<List<Entry>>(
            future: result,
            builder: (context, snapshot) {
              if (snapshot.error case final error?) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(explain(error)),
                      if (error is PathAccessException && here.disk != null)
                        TextButton(
                          onPressed: () async {
                            if (await _unlock(context, here.path) == true &&
                                mounted) {
                              setState(() => result = here.list(widget.hidden));
                            }
                          },
                          child: const Text('Allow access'),
                        ),
                    ],
                  ),
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final rows = snapshot.data!;
              if (rows.isEmpty) {
                return const Center(child: Text('Empty folder'));
              }
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (ctx, i) {
                  final file = rows[i];
                  final marked = selected.contains(file);
                  void toggle() => setState(() {
                    if (!selected.add(file)) selected.remove(file);
                  });
                  final row = Tap(
                    file.folder ? () => widget.open(here.enter(file)) : toggle,
                    Row(
                      children: [
                        Checkbox(value: marked, onChanged: (_) => toggle()),
                        Icon(
                          file.folder ? LucideIcons.folder : LucideIcons.file,
                          size: 17,
                          color: file.folder ? ocean : context.muted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            file.name,
                            style: face(13),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (!file.folder)
                          Text(
                            bytes(file.size),
                            style: face(11, color: context.muted),
                          ),
                        const SizedBox(width: 10),
                      ],
                    ),
                    fill: marked ? context.wash : null,
                  );
                  if (widget.send == null) return row;
                  final data = (
                    widget.side,
                    marked ? selected.toList() : [file],
                  );
                  final ghost = Material(
                    elevation: 4,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(amount(data.$2.length, 'item')),
                    ),
                  );
                  return mobile
                      ? LongPressDraggable(
                          data: data,
                          feedback: ghost,
                          child: row,
                        )
                      : Draggable(data: data, feedback: ghost, child: row);
                },
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${selected.length} selected',
                  style: face(12, color: context.muted),
                ),
              ),
              FilledButton(
                onPressed: selected.isEmpty || widget.send == null
                    ? null
                    : () {
                        widget.send!(selected.toList());
                        setState(selected.clear);
                      },
                child: Text('Copy to pane ${2 - widget.side}'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
