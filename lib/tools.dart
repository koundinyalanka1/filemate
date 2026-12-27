part of 'main.dart';

extension _Tools on _WorkspaceState {
  String get bindings => b.preferences.getString('bindings') ?? 'fdst';
  Future<void> tools() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final choice = await pick(context, 'File tools', {
      1: 'Advanced search',
      if (devices != null) 6: 'Android camera backup',
      if (b.undoNames.isNotEmpty) 2: 'Undo rename',
      if (b.redoNames.isNotEmpty) 3: 'Redo rename',
      4: 'Accent color',
      if (!mobile) 5: 'Keyboard shortcuts',
    });
    if (!mounted) return;
    switch (choice) {
      case 1:
        await advancedSearch();
      case 6:
        await configureCamera();
      case 2:
        await history(false);
      case 3:
        await history(true);
      case 4:
        final color = await pick(context, 'Accent color', _colors);
        if (color != null && mounted) {
          await b.preferences.setInt('brand', color);
          if (mounted) b.redraw();
        }
      case 5:
        final value = await formDialog<String>(
          context,
          'Keyboard shortcuts',
          ['Advanced search', 'Split view', 'Storage', 'File tools'],
          (f) {
            final keys = f.join().toLowerCase();
            if (f.any((x) => x.length != 1) ||
                !RegExp(r'^[a-z]{4}$').hasMatch(keys) ||
                keys.split('').toSet().length != 4 ||
                keys.contains(RegExp('[nz]'))) {
              throw const Problem(
                'Choose four different letters. N and Z are reserved.',
              );
            }
            return keys;
          },
          initial: bindings.split(''),
          hint:
              'Use ${Platform.isMacOS ? 'Command' : 'Ctrl'} + Shift and a letter to open each tool.',
        );
        if (value != null && mounted) {
          await b.preferences.setString('bindings', value);
          if (mounted) b.redraw();
        }
    }
  }

  Map<int, String> get _colors => {
    0xff5755e7: 'Iris',
    0xff006c62: 'Teal',
    0xff2663c1: 'Ocean',
    0xff9e4376: 'Berry',
    0xffb1462b: 'Terracotta',
    0xff465267: 'Graphite',
  };
  Color? labelColor(Item file) {
    final color = b.labels.color(file.path);
    return color == 0 ? null : Color(color);
  }

  String labelName(Item file) {
    final tags = b.labels.tags(file.path);
    return tags.isEmpty ? file.name : '${file.name}  ·  $tags';
  }

  Future<void> labels(List<Item> files) async {
    final tags = await formDialog<String>(
      context,
      'Tags & color',
      ['Tags, separated by commas'],
      (f) => f.first.trim(),
      initial: [b.labels.tags(files.first.path)],
      hint: 'Clear the field to remove tags. Find tagged items in Advanced search.',
    );
    if (tags == null || !mounted) return;
    final color = files.any((f) => f.folder)
        ? await pick(context, 'Folder color', {0: 'Automatic', ..._colors})
        : 0;
    if (color == null || !mounted) return;
    b.labels.assign(files, tags, color);
    b.clear();
    b.redraw();
  }

  Future<void> verify(Item item) async {
    final hash = await perform(() => checksum(b.fs, item.path), refresh: false);
    if (hash == null || !mounted) return;
    final expected = await formDialog<String>(
      context,
      'SHA-256',
      ['Expected checksum (optional)'],
      (f) => f.first.trim().toLowerCase(),
      extra: Padding(
        padding: const EdgeInsets.only(top: 15),
        child: SelectableText(hash),
      ),
      button: 'Done',
    );
    if (expected != null && expected.isNotEmpty && mounted) {
      toast(expected == hash ? 'Checksums match' : 'Checksums differ');
    }
  }

  Future<void> renamePlan(
    RenamePlan plan, {
    bool undo = false,
    bool redo = false,
  }) async {
    if (plan.isEmpty) return;
    final inverse = await perform(() => renameAll(b.fs, plan), refresh: false);
    if (!mounted) return;
    if (inverse == null) {
      b.refresh();
      return;
    }
    if (undo) b.undoNames.removeLast();
    if (redo) b.redoNames.removeLast();
    if (!undo && !redo) b.redoNames.clear();
    final stack = undo ? b.redoNames : b.undoNames;
    stack.add(inverse);
    if (stack.length > 40) stack.removeAt(0);
    b.rewriteBatch({for (final step in plan.entries) step.key: step.value.to});
    b.clear();
    b.refresh(plan.values.map((step) => step.to));
    toast(
      'Renamed ${amount(inverse.length, 'item')}',
      action: undo ? 'Redo' : 'Undo',
      undo: () => history(!undo),
    );
  }

  Future<void> history(bool redo) async {
    final stack = redo ? b.redoNames : b.undoNames;
    if (stack.isEmpty) {
      toast('No more renames');
      return;
    }
    await renamePlan(stack.last, redo: redo, undo: !redo);
  }

  Future<void> bulk(List<Item> files) async {
    final paths = topLevel(files).toSet();
    final items = files.where((f) => paths.contains(f.path)).toList();
    String template = '{name}-{n}{ext}', find = '', replacement = '';
    final plan = await showDialog<RenamePlan>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, draw) {
          Map<String, String> names = {};
          String? error;
          try {
            names = renderNames(items, template, find, replacement);
          } on Problem catch (e) {
            error = e.message;
          }
          return AlertDialog(
            scrollable: true,
            title: const Text('Bulk rename'),
            content: SizedBox(
              width: 460,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Use {name} for the stem, {n} for numbering and {ext} for the extension with its dot.',
                  ),
                  TextFormField(
                    initialValue: template,
                    decoration: const InputDecoration(labelText: 'Template'),
                    onChanged: (s) => draw(() => template = s),
                  ),
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'Find in name',
                    ),
                    onChanged: (s) => draw(() => find = s),
                  ),
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'Replace with',
                    ),
                    onChanged: (s) => draw(() => replacement = s),
                  ),
                  const SizedBox(height: 16),
                  if (error != null)
                    Text(error, style: face(13, color: danger))
                  else
                    SizedBox(
                      height: 180,
                      child: ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (_, i) {
                          final file = items[i];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              p.basename(names[file.path] ?? file.path),
                            ),
                            subtitle: Text(file.name),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: names.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, makePlan(items, names)),
                child: Text('Rename ${names.length}'),
              ),
            ],
          );
        },
      ),
    );
    if (plan != null && mounted) await renamePlan(plan);
  }

  Future<void> advancedSearch() async {
    final filter = await formDialog<SearchFilter>(
      context,
      'Advanced search',
      [
        'Name contains',
        'Extension',
        'Minimum KB',
        'Maximum KB',
        'Modified from · YYYY-MM-DD',
        'Through · YYYY-MM-DD',
        'Text contains',
        'Tag',
      ],
      SearchFilter.new,
      hint: 'Search this folder and subfolders. Content search covers UTF-8 text files up to 1 MB.',
      button: 'Search',
    );
    if (filter == null || !mounted) return;
    final root = b.destination;
    final result = await perform(
      () => filter.run(b.fs, root, b.hidden, {
        for (final row in b.labels.values.entries) row.key: row.value.tags,
      }),
      refresh: false,
    );
    if (result == null || !mounted) return;
    final chosen = await showDialog<Item>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          '${result.items.length} matches${result.more ? ' · partial' : ''}${result.skipped == 0 ? '' : ' · ${result.skipped} skipped'}',
        ),
        content: SizedBox(
          width: 530,
          height: 430,
          child: ListView.builder(
            itemCount: result.items.length,
            itemBuilder: (_, i) {
              final file = result.items[i];
              return ListTile(
                leading: FileArt(file, tint: labelColor(file)),
                title: Text(labelName(file)),
                subtitle: Text(p.relative(file.path, from: root)),
                onTap: () => Navigator.pop(ctx, file),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      go(Place.files, chosen.folder ? chosen.path : p.dirname(chosen.path));
      if (!chosen.folder) b.select(chosen.path);
    }
  }
}
