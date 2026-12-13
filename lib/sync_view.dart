part of 'main.dart';

extension _CompareFolders on _DeskState {
  Future<void> compareFolders() async {
    final mode = await pick(context, 'Compare both folders', {
      1: 'Two-way sync',
      2: 'Find matching files',
    });
    if (mode == null || !mounted) return;
    final comparison = FolderComparison(panes.first.here, panes.last.here);
    final sync = mode == 1;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ComparisonDialog(comparison, sync),
    );
    if (accepted == true && mounted) {
      for (final task in comparison.tasks) {
        queue.enqueue(task);
      }
    }
  }
}

class _ComparisonDialog extends StatefulWidget {
  final FolderComparison plan;
  final bool sync;
  const _ComparisonDialog(this.plan, this.sync);
  @override
  State<_ComparisonDialog> createState() => _ComparisonDialogState();
}

class _ComparisonDialogState extends State<_ComparisonDialog> {
  bool working = false, ready = false;
  String? error;
  FolderComparison get plan => widget.plan;
  Future<void> scan() async {
    setState(() => working = true);
    try {
      if (widget.sync) {
        await plan.sync();
      } else {
        await plan.duplicates();
      }
      ready = true;
    } catch (e) {
      error = explain(e);
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = [
      ...plan.matches,
      ...plan.copies,
      for (final path in plan.conflicts) 'Conflict · $path',
    ];
    return PopScope(
      canPop: !working,
      child: AlertDialog(
        scrollable: true,
        title: Text(widget.sync ? 'Two-way sync' : 'Matching files'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Left · ${plan.left.label}\nRight · ${plan.right.label}',
                style: face(13, color: context.primary),
              ),
              const SizedBox(height: 14),
              if (!ready)
                Text(
                  '${widget.sync ? 'Copy missing items both ways, including hidden files. Existing conflicts are skipped. No deletions.' : 'Find exact matches across both folders by size and SHA-256.'} Remote comparisons may download files temporarily.',
                ),
              if (working)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 18),
                  child: LinearProgressIndicator(),
                ),
              if (error != null) Text(error!, style: face(14, color: danger)),
              if (ready) ...[
                Text(
                  widget.sync
                      ? '${plan.copies.length} files or folders to copy · ${plan.conflicts.length} conflicts skipped'
                      : '${plan.matches.length} matching files',
                ),
                const SizedBox(height: 8),
                if (rows.isNotEmpty)
                  SizedBox(
                    height: 260,
                    child: ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, i) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: SelectableText(rows[i]),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (working) {
                plan.cancelled = true;
              } else {
                Navigator.pop(context);
              }
            },
            child: Text(working ? 'Stop' : 'Close'),
          ),
          if (!working && error == null && (!ready || plan.tasks.isNotEmpty))
            FilledButton(
              onPressed: ready ? () => Navigator.pop(context, true) : scan,
              child: Text(ready ? 'Queue copies' : 'Compare'),
            ),
        ],
      ),
    );
  }
}

extension _Camera on _WorkspaceState {
  Future<void> configureCamera() async {
    final prefs = b.preferences;
    final available = devices!
        .devices(Connection.adb)
        .where(
          (d) => d.state == DeviceState.ready && d.id.startsWith('transport:'),
        );
    final selected = await pick(context, 'Android camera backup', {
      if (prefs.containsKey('camera.id')) 'off': 'Disable automatic backup',
      for (final d in available) d.id: '${d.name} · ${d.id.substring(10)}',
      'help': 'Connect a phone using USB debugging',
    });
    if (!mounted || selected == null) return;
    if (selected == 'off') {
      await prefs.remove('camera.id');
      await prefs.remove('camera.folder');
      lastCamera = null;
      if (mounted) toast('Camera backup disabled');
      return;
    }
    if (selected == 'help') {
      await openPhone();
      return;
    }
    final dest = b.destination;
    if (Platform.isMacOS && b.root != b.initialRoot) {
      toast(
        'Choose a folder inside Filemate’s home library so it remains accessible on reconnect.',
      );
      return;
    }
    if (!await confirm(
      'Back up camera files?',
      'On each USB connection while Filemate is running, copy new pictures and videos from DCIM to $dest. Existing names will be skipped.',
      'Enable',
    )) {
      return;
    }
    await prefs.setString('camera.folder', dest);
    await prefs.setString('camera.id', selected);
    lastCamera = null;
    if (mounted) checkCamera();
  }

  Future<void> checkCamera() async {
    if (backingUp) return;
    final id = b.preferences.getString('camera.id');
    final dest = b.preferences.getString('camera.folder');
    if (id == null || dest == null) return;
    final device = devices!
        .devices(Connection.adb)
        .where((d) => d.id == id && d.state == DeviceState.ready)
        .firstOrNull;
    if (device == null) {
      lastCamera = null;
      return;
    }
    if (lastCamera == id) return;
    lastCamera = id;
    backingUp = true;
    try {
      final disk = Library(dest);
      if (!p.equals(disk.root, dest)) {
        throw const Problem('Backup folder changed. Choose it again.');
      }
      final count = await backupCamera(devices!.adb, device, disk, disk.root);
      if (mounted) {
        b.refresh();
        toast('Camera backup · $count new files');
      }
    } catch (e) {
      if (mounted) toast('Camera backup · ${explain(e)}');
    } finally {
      backingUp = false;
    }
  }
}
