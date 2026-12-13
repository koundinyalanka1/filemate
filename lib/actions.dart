part of 'main.dart';

extension _Actions on _WorkspaceState {
  Future<T?> perform<T>(
    Future<T> Function() action, {
    bool refresh = true,
  }) async {
    if (b.busy) return null;
    b.setBusy(true);
    try {
      return await action();
    } catch (e) {
      toast(explain(e));
      return null;
    } finally {
      if (mounted) {
        b.setBusy(false);
        if (refresh) await b.refresh();
      }
    }
  }

  Future<bool> confirm(
    String title,
    String body,
    String action, {
    bool destructive = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title, style: face(20, weight: FontWeight.bold)),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Text(body),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(backgroundColor: danger)
                  : null,
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<String?> askName(
    String title,
    String value, {
    String button = 'Create',
  }) {
    final controller = TextEditingController(text: value);
    final key = GlobalKey<FormState>();
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: p.withoutExtension(value).length,
    );
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        void submit() {
          if (key.currentState!.validate()) Navigator.pop(ctx, controller.text);
        }

        return AlertDialog(
          title: Text(title, style: face(20, weight: FontWeight.bold)),
          content: SizedBox(
            width: 380,
            child: Form(
              key: key,
              child: TextFormField(
                controller: controller,
                autofocus: true,
                onFieldSubmitted: (_) => submit(),
                decoration: const InputDecoration(
                  labelText: 'Name',
                  border: OutlineInputBorder(),
                  errorMaxLines: 3,
                ),
                validator: (text) {
                  try {
                    validateName(text!);
                    return null;
                  } on Problem catch (e) {
                    return e.message;
                  }
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: Text(button)),
          ],
        );
      },
    );
  }

  Future<void> create(bool folder) async {
    if (!b.canWrite) return;
    final dest = b.destination;
    final name = await askName(
      folder ? 'New folder' : 'New text file',
      folder ? 'New folder' : 'Untitled.txt',
    );
    if (name == null || !mounted) return;
    final file = await perform(() => b.fs.newItem(dest, name, folder));
    if (file == null || !mounted) return;
    if (!folder) {
      await edit(file);
    } else {
      toast('Created $name', action: 'Open', undo: () => go(Place.files, file));
    }
  }

  Future<void> rename(Item item) async {
    final name = await askName('Rename', item.name, button: 'Rename');
    if (name == null || !mounted) return;
    final path = item.path;
    if (name != item.name) {
      await renamePlan(makePlan([item], {path: p.join(p.dirname(path), name)}));
    }
  }

  Future<void> importFiles() async {
    final dest = b.destination;
    await perform(() async {
      final files = await openFiles();
      if (files.isEmpty) return;
      for (final file in files) {
        final path = file.path;
        if (Platform.isAndroid) {
          // Android's Files picker can return an in-memory content URI.
          final name = p.basename(file.name.replaceAll('\\', '/'));
          validateName(name);
          b.fs.folder(dest);
          final out = uniquePath(p.join(dest, name));
          await File(out).create(exclusive: true);
          try {
            await file.saveTo(out);
          } catch (_) {
            await File(out).delete();
            rethrow;
          }
        } else {
          await b.fs.importItem(path, dest);
        }
      }
      toast('Imported ${amount(files.length)}');
    });
  }

  Future<void> switchFolder() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    if (Platform.isIOS) return;
    if (Platform.isAndroid && b.root == b.initialRoot) {
      final allow = await confirm(
        'Browse device storage?',
        'Android requires All files access to manage shared folders. You can keep using Filemate’s private files and the system picker without granting this access.',
        'Continue',
      );
      if (!allow || !mounted) return;
    }
    final next = await perform(() async {
      final path = Platform.isAndroid
          ? (b.root == b.initialRoot
                ? await const MethodChannel('filemate/storage')
                      .invokeMethod<String>('sharedStorage')
                : b.initialRoot)
          : await getDirectoryPath(confirmButtonText: 'Open folder');
      if (path == null) return null;
      return Library(path);
    }, refresh: false);
    if (next != null && mounted) {
      stopSearch();
      b.switchTo(next);
      maintenance();
    }
  }

  void copy(bool cut) {
    if (b.inBin || b.selected.isEmpty) return;
    b.clipboard(b.picked, cut);
  }

  Future<void> paste() async {
    if (b.busy || !b.canWrite || b.clipCount == 0) return;
    final dest = b.destination;
    final move = b.moving;
    final remote = b.remote;
    final progress = TransferProgress(b.clipCount, move);
    transferring = progress;
    final batch = await perform(() async {
      if (remote == null) {
        return b.fs.pasteItems(
          b.clip,
          dest,
          move,
          from: b.clipSource,
          progress: progress,
        );
      }
      try {
        return await RemoteTransfer(
          remote.source,
          remote.device,
          progress,
        ).download(remote, b.fs, dest, reopen: true);
      } finally {
        await remote.source.release();
      }
    });
    transferring = null;
    progress.dispose();
    if (batch == null || !mounted) return;
    if (move && remote == null && b.clipSource?.root == b.root) {
      b.rewriteBatch(batch.done);
    }
    b.finishPaste(batch);
    toast(
      batch.failure ??
          '${move ? 'Moved' : 'Copied'} ${amount(batch.done.length, 'item')}',
    );
  }

  Future<void> remove(List<Item> targets) async {
    if (targets.isEmpty) return;
    final permanent = b.inBin;
    final title = targets.length == 1
        ? '“${targets.first.name}”'
        : amount(targets.length, 'item');
    final ok = await confirm(
      permanent ? 'Delete permanently?' : 'Move to Trash?',
      permanent
          ? '$title will be permanently deleted. This cannot be undone.'
          : 'You can restore $title from Trash in this library.',
      permanent ? 'Delete forever' : 'Move to Trash',
      destructive: true,
    );
    if (!mounted || !ok) return;
    final paths = topLevel(targets);
    final batch = await perform(() => b.fs.removeItems(paths, permanent));
    if (batch == null || !mounted) return;
    final root = b.root;
    if (!permanent) {
      for (final src in batch.done.keys) {
        b.rewrite(src, null);
      }
    }
    b.clear();
    toast(
      batch.failure ??
          '${permanent ? 'Deleted' : 'Moved to Trash'} · ${amount(batch.done.length, 'item')}',
      action: 'Undo',
      undo: permanent || batch.done.isEmpty
          ? null
          : () {
              if (b.root != root) {
                toast('Return to the original library to restore these items.');
                return;
              }
              restorePaths(batch.done.values.whereType<String>().toList());
            },
    );
  }

  Future<void> restore(List<Item> items) =>
      restorePaths(items.map((e) => e.path).toList());
  Future<void> restorePaths(List<String> paths) async {
    final batch = await perform(() => b.fs.restoreItems(paths));
    if (batch == null || !mounted) return;
    b.clear();
    toast(batch.failure ?? 'Restored ${amount(batch.done.length, 'item')}');
  }

  Future<void> archive(List<Item> items, {bool encrypted = false}) async {
    String? password;
    if (encrypted) {
      password = await formDialog<String>(
        context,
        'Password ZIP',
        ['Password', 'Confirm password'],
        (fields) {
          if (fields[0].length < 10 || fields[1] != fields[0]) {
            throw const Problem(
              'Enter at least 10 characters and match both passwords.',
            );
          }
          return fields[0];
        },
        secret: {0, 1},
        hint: 'Encrypt a copy with AES-256. Names remain visible. The originals stay in place.',
      );
      if (password == null || !mounted) return;
    }
    final base = items.length == 1
        ? p.withoutExtension(items.first.name)
        : 'Archive';
    final name = await askName(
      'Compress to ZIP',
      '$base.zip',
      button: 'Compress',
    );
    if (name == null || !mounted) return;
    final filename = name.toLowerCase().endsWith('.zip') ? name : '$name.zip';
    final paths = topLevel(items);
    final dest = p.dirname(paths.first);
    final out = await perform(
      () => b.fs.zipItems(dest, paths, filename, password: password),
    );
    if (out != null && mounted) {
      b.clear();
      toast(
        'Created ${p.basename(out)}',
        action: 'Show',
        undo: () => go(Place.files, dest),
      );
    }
  }

  Future<void> extract(Item item) async {
    final path = item.path;
    final out = await perform(() async {
      try {
        return await b.fs.unzipItem(path);
      } on ArchivePasswordException {
        if (!mounted) return null;
        final password = await formDialog<String>(
          context,
          'Unlock ZIP',
          ['Password'],
          (fields) => fields.first,
          secret: {0},
        );
        if (password == null) return null;
        return b.fs.unzipItem(path, password: password);
      }
    });
    if (out != null && mounted) {
      go(Place.files, out);
    }
  }

  Future<void> launch(Item item) async {
    if (!mobile &&
        [
          '.exe',
          '.bat',
          '.cmd',
          '.msi',
          '.com',
          '.desktop',
          '.appimage',
          '.lnk',
          '.url',
          '.ps1',
          '.vbs',
          '.command',
          '.run',
          '.sh',
          '.scr',
          '.jar',
        ].contains(p.extension(item.path).toLowerCase())) {
      if (!await confirm(
            'Open external program?',
            'Only open “${item.name}” if you trust its source.',
            'Open',
          ) ||
          !mounted) {
        return;
      }
    }
    await perform(() async {
      b.fs.entity(item.path);
      if (mobile) {
        final result = await OpenFilex.open(item.path);
        if (result.type != ResultType.done) throw Problem(result.message);
      } else if (!await launchUrl(
        Uri.file(item.path),
        mode: LaunchMode.externalApplication,
      )) {
        throw const Problem('No app could open this file.');
      }
    }, refresh: false);
  }

  Future<void> export(Item file) async {
    await perform(() async {
      final dest = await getSaveLocation(suggestedName: file.name);
      if (dest == null) return;
      b.fs.entity(file.path);
      b.fs.vacant(dest.path);
      await File(file.path).copy(dest.path);
      toast('Saved a copy of ${file.name}');
    }, refresh: false);
  }

  Future<void> edit(String path) async {
    final text = await perform(() => b.fs.loadText(path), refresh: false);
    if (text == null || !mounted) return;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => Editor(b.fs, path, text)),
    );
    if (mounted && saved == true) {
      b.refresh();
      toast('Changes saved');
    }
  }

  Future<void> openItem(Item item) async {
    if (item.trashed) {
      details(item);
      return;
    }
    try {
      b.fs.entity(item.path);
    } catch (e) {
      toast(explain(e));
      return;
    }
    if (item.folder) {
      go(Place.files, item.path);
      return;
    }
    if (isText(item.path) && item.size <= maxText) {
      await edit(item.path);
      return;
    }
    if (hasPreview(item)) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => Preview(item)),
      );
      return;
    }
    if (item.kind == Kind.image) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog.fullscreen(
          backgroundColor: const Color(0xff11121b),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      tool(
                        LucideIcons.x,
                        'Close',
                        () => Navigator.pop(ctx),
                        color: Colors.white,
                      ),
                      Expanded(
                        child: Text(
                          item.name,
                          style: face(15, color: Colors.white),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      tool(
                        LucideIcons.externalLink,
                        'Open externally',
                        () => launch(item),
                        color: Colors.white,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: InteractiveViewer(
                    maxScale: 8,
                    child: Center(
                      child: Image.file(
                        File(item.path),
                        cacheWidth: 2400,
                        errorBuilder: (_, _, _) => FilledButton(
                          onPressed: () => launch(item),
                          child: const Text('Open in another app'),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    if (canExtract(item.path)) {
      details(item);
      return;
    }
    await launch(item);
  }

  void details(Item it) {
    final zip = !it.trashed && canExtract(it.name);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(it.name, style: face(19, weight: FontWeight.w700)),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FileArt(it, size: 64),
                const SizedBox(height: 20),
                Text(
                  '${it.kind.name.toUpperCase()}  ${it.folder ? '' : '·  ${bytes(it.size)}'}',
                ),
                const SizedBox(height: 8),
                Text(
                  '${it.trashed ? 'Deleted' : 'Modified'} ${dateLabel(it.modified)}',
                ),
                const SizedBox(height: 15),
                SelectableText(
                  it.original ?? it.path,
                  style: face(13, color: ctx.muted),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          if (it.trashed)
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                restore([it]);
              },
              child: const Text('Restore'),
            ),
          if (zip)
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                extract(it);
              },
              child: const Text('Extract here'),
            ),
        ],
      ),
    );
  }

  PopupMenuItem<String> option(
    String value,
    String name,
    IconData icon, {
    bool red = false,
  }) => PopupMenuItem(
    value: value,
    height: 43,
    child: Row(
      children: [
        Icon(icon, size: 17, color: red ? danger : context.muted),
        const SizedBox(width: 13),
        Flexible(
          child: Text(
            name,
            style: face(13.5, color: red ? danger : context.ink),
          ),
        ),
      ],
    ),
  );
  List<PopupMenuEntry<String>> options(List<Item> items) {
    if (items.isEmpty) return [];
    final single = items.length == 1;
    final it = items.first;
    final starred = items.every((e) => b.stars.contains(e.path));
    return [
      if (single)
        option(
          'select',
          b.selected.contains(it.path) ? 'Deselect' : 'Select',
          LucideIcons.circleCheck,
        ),
      if (!it.trashed) ...[
        if (single && it.folder)
          option('sharefolder', 'Share folder nearby', LucideIcons.radio),
        if (single && !it.folder)
          option('open', 'Open externally', LucideIcons.externalLink),
        if (single && canExtract(it.name) && !it.folder)
          option('extract', 'Extract here', LucideIcons.archiveRestore),
        if (single && !mobile) option('path', 'Copy path', LucideIcons.link),
        if (single && (!b.canWrite || b.home && !it.folder))
          option('locate', 'Show in folder', LucideIcons.folderOpen),
        option('star', starred ? 'Unstar' : 'Add to Starred', LucideIcons.star),
        if (single)
          option('rename', 'Rename', LucideIcons.pencil)
        else
          option('bulk', 'Bulk rename', LucideIcons.pencil),
        option('labels', 'Tags & color', LucideIcons.tag),
        if (single && !it.folder)
          option('checksum', 'Verify SHA-256', LucideIcons.fingerprint),
        option('copy', 'Copy', LucideIcons.copy),
        option('cut', 'Cut', LucideIcons.scissors),
        option('zip', 'Compress to ZIP', LucideIcons.fileArchive),
        if (items.every((it) => !it.folder))
          option('vault', 'Copy to vault', LucideIcons.shield),
        option('protect', 'Password ZIP', LucideIcons.lock),
        if (items.every((e) => !e.folder))
          option('share', 'Quick share', LucideIcons.share2),
        if (!mobile && single && !it.folder)
          option('export', 'Save a copy', LucideIcons.download),
      ] else
        option('restore', 'Restore', LucideIcons.undo2),
      if (single) option('info', 'Details', LucideIcons.info),
      const PopupMenuDivider(),
      option(
        'delete',
        it.trashed ? 'Delete forever' : 'Move to Trash',
        LucideIcons.trash2,
        red: true,
      ),
    ];
  }

  Widget menu(List<Item> targets) => SizedBox.square(
    dimension: 32,
    child: PopupMenuButton<String>(
      tooltip: 'More actions',
      padding: EdgeInsets.zero,
      icon: Icon(LucideIcons.ellipsis, size: 19, color: context.muted),
      onSelected: (value) => act(value, targets),
      itemBuilder: (_) => options(targets),
    ),
  );
  Future<void> contextMenu(Item item, Offset point) async {
    final box = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final targets = b.selected.contains(item.path) ? b.picked : [item];
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        point & Size.zero,
        Offset.zero & box.size,
      ),
      items: options(targets),
    );
    if (choice != null && mounted) act(choice, targets);
  }

  void act(String value, List<Item> items) {
    final item = items.first;
    switch (value) {
      case 'sharefolder':
        shareFolder(item);
      case 'select':
        b.select(item.path);
      case 'path':
        Clipboard.setData(ClipboardData(text: item.path));
        toast('Path copied');
      case 'locate':
        go(Place.files, p.dirname(item.path));
      case 'star':
        b.toggleStar(items);
      case 'labels':
        labels(items);
      case 'bulk':
        bulk(items);
      case 'checksum':
        verify(item);
      case 'rename':
        rename(item);
      case 'copy':
        b.clipboard(items, false);
      case 'cut':
        b.clipboard(items, true);
      case 'delete':
        remove(items);
      case 'restore':
        restore(items);
      case 'open':
        launch(item);
      case 'info':
        details(item);
      case 'vault':
        privacy(items);
      case 'protect':
        archive(items, encrypted: true);
      case 'zip':
        archive(items);
      case 'extract':
        extract(item);
      case 'share':
        share(items);
      case 'export':
        export(item);
    }
  }

  Future<void> retention() async {
    final key = 'retention.${b.root}';
    final days = await pick(context, 'Automatic Trash cleanup', {
      0: 'Keep until emptied',
      7: 'After 7 days',
      30: 'After 30 days',
      90: 'After 90 days',
    });
    if (days == null || !mounted) return;
    if (days > 0 &&
        !await confirm(
          'Enable automatic deletion?',
          'When you open this library, items trashed more than $days days ago will be permanently deleted. This also applies to existing Trash.',
          'Enable',
          destructive: true,
        )) {
      return;
    }
    await b.preferences.setInt(key, days);
    if (mounted) {
      toast(
        days == 0 ? 'Automatic deletion off' : 'Trash expires after $days days',
      );
    }
  }

  void settings() {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: b,
        builder: (context, _) => AlertDialog(
          title: Text('Settings', style: face(21, weight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Dark appearance'),
                    value: b.dark,
                    onChanged: (_) => b.theme(),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show hidden files'),
                    value: b.hidden,
                    onChanged: (_) => b.visibility(),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Automatic Trash cleanup'),
                    subtitle: Text(
                      (b.preferences.getInt('retention.${b.root}') ?? 0) == 0
                          ? 'Off'
                          : 'After ${b.preferences.getInt('retention.${b.root}')} days',
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      retention();
                    },
                  ),
                  const Divider(),
                  const SizedBox(height: 12),
                  Text(
                    'Current library',
                    style: face(14, weight: FontWeight.bold),
                  ),
                  const SizedBox(height: 5),
                  SelectableText(b.root, style: face(12, color: context.muted)),
                  if (!Platform.isIOS)
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        switchFolder();
                      },
                      child: Text(
                        Platform.isAndroid
                            ? (b.root == b.initialRoot
                                  ? 'Browse device storage'
                                  : 'Use private storage')
                            : 'Open another folder',
                      ),
                    ),
                  if (b.root != b.initialRoot && !mobile)
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        stopSearch();
                        b.switchTo(Library(b.initialRoot));
                        maintenance();
                      },
                      child: const Text('Return to home folder'),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    'Recent files are sorted by modification date.',
                    style: face(13, color: context.muted),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => showLicensePage(
                context: context,
                applicationName: 'Filemate',
              ),
              child: const Text('Licenses'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }
}

class Editor extends StatefulWidget {
  final Library disk;
  final String path;
  final String text;
  const Editor(this.disk, this.path, this.text, {super.key});
  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  late final controller = TextEditingController(text: widget.text);
  final history = UndoHistoryController();
  Future<void> find() async {
    final query = await formDialog<String>(
      context,
      'Find in file',
      ['Text'],
      (fields) => fields.first,
      button: 'Find next',
    );
    if (!mounted || query == null || query.isEmpty) return;
    final value = controller.text;
    var index = value.indexOf(
      query,
      controller.selection.isValid ? controller.selection.end : 0,
    );
    if (index < 0) index = value.indexOf(query);
    if (index < 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('No matches')));
      return;
    }
    controller.selection = TextSelection(
      baseOffset: index,
      extentOffset: index + query.length,
    );
  }

  bool saving = false;
  bool get dirty => controller.text != widget.text;
  @override
  void dispose() {
    history.dispose();
    controller.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    setState(() => saving = true);
    final path = widget.path;
    final original = widget.text;
    final content = controller.text;
    try {
      await widget.disk.writeText(path, original, content);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(explain(e))));
      }
    }
  }

  Future<void> close() async {
    if (saving) return;
    final ok =
        !dirty ||
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Discard changes?'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Keep editing'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Discard'),
                  ),
                ],
              ),
            ) ==
            true;
    if (ok && mounted) Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !dirty && !saving,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) close();
    },
    child: Scaffold(
      appBar: AppBar(
        leading: tool(LucideIcons.arrowLeft, 'Back', close),
        title: Text(
          p.basename(widget.path),
          style: face(17, weight: FontWeight.w600),
        ),
        actions: [
          tool(LucideIcons.search, 'Find', find),
          tool(LucideIcons.undo2, 'Undo', history.undo),
          tool(LucideIcons.redo2, 'Redo', history.redo),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton(
              onPressed: dirty && !saving ? save : null,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: TextField(
            controller: controller,
            undoController: history,
            autocorrect: false,
            enableSuggestions: false,
            expands: true,
            maxLines: null,
            minLines: null,
            readOnly: saving,
            onChanged: (_) => setState(() {}),
            textAlignVertical: TextAlignVertical.top,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              height: 1.55,
            ),
            decoration: const InputDecoration.collapsed(
              hintText: 'Start writing…',
            ),
          ),
        ),
      ),
    ),
  );
}
