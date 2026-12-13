part of 'main.dart';

const _bluetooth = MethodChannel('filemate/bluetooth');

String? get _bluetoothTool {
  if (Platform.isLinux) {
    for (final name in [
      'blueman-sendto',
      'bluetooth-sendto',
      'bluedevil-sendfile',
    ]) {
      final path = '/usr/bin/$name';
      if (File(path).existsSync()) return path;
    }
  }
  if (Platform.isWindows) {
    final path = p.join(
      Platform.environment['SystemRoot'] ?? r'C:\Windows',
      'System32',
      'fsquirt.exe',
    );
    if (File(path).existsSync()) return path;
  }
  return null;
}

Future<bool> _supportsBluetooth(List<String> paths) async {
  if (Platform.isAndroid || Platform.isMacOS) {
    try {
      return await _bluetooth.invokeMethod<bool>('available', {
            'paths': paths,
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }
  return _bluetoothTool != null;
}

Future<void> _sendBluetooth(List<String> paths) async {
  if (Platform.isLinux || Platform.isWindows) {
    final program = _bluetoothTool;
    if (program == null) {
      throw const Problem('Bluetooth file transfer is unavailable.');
    }
    await Process.start(
      program,
      Platform.isWindows ? ['-send'] : paths,
      mode: ProcessStartMode.detached,
    );
    return;
  }
  if (Platform.isAndroid) {
    // Android grants read access only to files explicitly staged for the
    // system's Bluetooth activity. The provider cannot expose other folders.
    final cache = await getTemporaryDirectory();
    final outgoing = await Directory(p.join(cache.path, 'filemate-bluetooth'))
        .create();
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    await for (final entry in outgoing.list(followLinks: false)) {
      if (entry is Directory &&
          (await entry.stat()).modified.isBefore(yesterday)) {
        await entry.delete(recursive: true);
      }
    }
    final session = await outgoing.createTemp('send-');
    final staged = <String>[];
    for (final path in paths) {
      final file = await File(path)
          .copy(uniquePath(p.join(session.path, p.basename(path))));
      staged.add(file.path);
    }
    paths = staged;
  }
  try {
    await _bluetooth.invokeMethod<bool>('send', {'paths': paths});
  } on PlatformException catch (e) {
    throw Problem(e.message ?? 'Bluetooth transfer failed.');
  }
}

extension _Sharing on _WorkspaceState {
  Future<void> share(List<Item> items) async {
    if (items.isEmpty || b.busy) return;
    final paths = items.map((e) => e.path).toList();
    final bluetooth = await _supportsBluetooth(paths);
    if (!mounted) return;
    final option = await showDialog<String>(
      context: context,
      builder: (ctx) {
        Widget choice(
          String key,
          IconData icon,
          Color color,
          String title,
          String subtitle,
        ) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Tap(
            () => Navigator.pop(ctx, key),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(13),
                      color: color.withValues(alpha: .12),
                    ),
                    child: Icon(icon, size: 21, color: color),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: face(15, weight: FontWeight.w700)),
                        const SizedBox(height: 3),
                        Text(subtitle, style: face(12.5, color: ctx.muted)),
                      ],
                    ),
                  ),
                  Icon(LucideIcons.chevronRight, size: 15, color: ctx.muted),
                ],
              ),
            ),
          ),
        );
        return AlertDialog(
          title: Row(
            children: [
              Expanded(
                child: Text(
                  'Quick share',
                  style: face(22, weight: FontWeight.w700),
                ),
              ),
              tool(LucideIcons.x, 'Close', () => Navigator.pop(ctx)),
            ],
          ),
          contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
          content: SizedBox(
            width: 405,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      '${items.length == 1 ? items.first.name : amount(items.length)}  ·  ${bytes(items.fold(0, (n, e) => n + e.size))}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: face(13, color: ctx.muted),
                    ),
                  ),
                  Divider(height: 24, color: ctx.line),
                  if (!Platform.isLinux)
                    choice(
                      'native',
                      LucideIcons.share2,
                      accent,
                      Platform.isAndroid
                          ? 'Quick Share and apps'
                          : Platform.isWindows
                          ? 'Nearby sharing and apps'
                          : 'AirDrop and apps',
                      Platform.isAndroid
                          ? 'Choose Quick Share or another target in Android’s share sheet.'
                          : 'Choose a recipient or app in the system share sheet.',
                    ),
                  if (bluetooth)
                    choice(
                      'bluetooth',
                      LucideIcons.bluetooth,
                      ocean,
                      'Bluetooth transfer',
                      Platform.isWindows
                          ? 'Open the Windows wizard, select the device and choose the file there.'
                          : 'Choose a nearby Bluetooth device in the system transfer window.',
                    ),
                  choice(
                    'nearby',
                    LucideIcons.radio,
                    accent,
                    'Nearby devices',
                    'Appear in Filemate on the same Wi-Fi for up to 10 minutes. Pair with a QR code or an eight-digit code for an encrypted transfer.',
                  ),
                  choice(
                    'link',
                    LucideIcons.qrCode,
                    jade,
                    'Share by QR code',
                    'Anyone with the link on your network can download for 10 minutes. Use trusted Wi-Fi only. Transfers use unencrypted HTTP.',
                  ),
                  if (Platform.isLinux && !bluetooth)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        'Install Blueman to enable Bluetooth transfers.',
                        style: face(12, color: ctx.muted),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (option == null || !mounted) return;
    final box = context.findRenderObject()! as RenderBox;
    final origin = box.localToGlobal(Offset.zero) & box.size;
    await perform(() async {
      for (final path in paths) {
        if (b.fs.entity(path) is! File) {
          throw const Problem('Choose files to share.');
        }
      }
      switch (option) {
        case 'native':
          final result = await SharePlus.instance.share(
            ShareParams(
              files: paths.map((path) => XFile(path)).toList(),
              sharePositionOrigin: origin,
            ),
          );
          if (result.status == ShareResultStatus.unavailable) {
            throw const Problem(
              'System sharing is unavailable. Try a QR code instead.',
            );
          }
        case 'bluetooth':
          await _sendBluetooth(paths);
        case 'nearby':
        case 'link':
          await nearbySend(paths, option);
      }
    }, refresh: false);
  }

  Future<void> shareFolder(Item folder) async {
    if (!await confirm(
          'Share this folder?',
          'Allow one paired device to browse and download visible files in “${folder.name}” and its subfolders for ten minutes?',
          'Share',
        ) ||
        !mounted) {
      return;
    }
    await perform(() async {
      final source = folder.path;
      final scan = await worker(
        b.fs,
        (fs) => fs.list(source, recursive: true, filesOnly: true, limit: 10000),
      );
      if (scan.more || scan.skipped > 0) {
        throw const Problem('Choose a smaller, fully readable folder.');
      }
      await nearbySend(
        scan.items.map((f) => f.path).toList(),
        'nearby',
        folder: source,
      );
    }, refresh: false);
  }

  Future<void> sendText() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    if (text == null || text.isEmpty || text.length > 64000) {
      toast('Copy some text first (up to 64,000 characters).');
      return;
    }
    if (await confirm(
          'Share clipboard text?',
          'Send the current ${text.length} characters to one paired device? Avoid sharing passwords or private codes.',
          'Share',
        ) &&
        mounted) {
      await perform(
        () => nearbySend([], 'nearby', clipboard: text),
        refresh: false,
      );
    }
  }

  Future<void> nearbySend(
    List<String> paths,
    String option, {
    String? folder,
    String? clipboard,
  }) async {
    final addresses = await localAddresses();
    if (addresses.isEmpty) {
      throw const Problem('Connect to a private Wi-Fi network first.');
    }
    if (!mounted) return;
    final selected = addresses.length == 1
        ? addresses.single
        : await showDialog<InternetAddress>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('Choose a local address'),
              children: [
                for (final address in addresses)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx, address),
                    child: Text(address.address),
                  ),
              ],
            ),
          );
    if (selected == null || !mounted) return;
    final identity = option == 'nearby' ? await Identity.load() : null;
    final session = await NearbyShare.start(
      b.fs,
      paths,
      selected,
      identity: identity,
      folder: folder,
      clipboard: clipboard,
    );
    final presence = option == 'nearby' ? ShareAnnouncement() : null;
    try {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (_) => _ShareCode(session, paths.length, presence),
        );
      }
    } finally {
      await session.close();
      await presence?.stop();
    }
  }
}

class _ShareCode extends StatefulWidget {
  final NearbyShare session;
  final int count;
  final ShareAnnouncement? presence;
  const _ShareCode(this.session, this.count, this.presence);
  @override
  State<_ShareCode> createState() => _ShareCodeState();
}

class _ShareCodeState extends State<_ShareCode> {
  late final Timer timer;
  late final url = widget.session.url.toString();
  late final matrix = QrImage(
    QrCode.fromData(data: url, errorCorrectLevel: QrErrorCorrectLevel.M),
  );
  bool copied = false;
  late final ticket = invitation(
    widget.session.url,
    widget.session.pin!,
    code!,
  );
  late final pairingMatrix = QrImage(
    QrCode.fromData(data: ticket, errorCorrectLevel: QrErrorCorrectLevel.M),
  );
  String? code, name;

  Future<void> advertise(ShareAnnouncement presence) async {
    code = widget.session.beginPairing();
    final result = await presence
        .publish(widget.session.url, widget.session.pin)
        .timeout(const Duration(seconds: 12), onTimeout: () => null);
    if (!mounted) return;
    if (result == null) {
      unawaited(presence.stop());
    }
    setState(() {
      name = result ?? 'Pair by QR code';
    });
  }

  @override
  void initState() {
    super.initState();
    final presence = widget.presence;
    if (presence != null) unawaited(advertise(presence));
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final session = widget.session;
      if (code != null &&
          (session.paired || session.closed || session.locked)) {
        code = null;
        unawaited(presence?.stop());
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.session.expires
        .difference(DateTime.now())
        .inSeconds;
    final running = remaining > 0 && !widget.session.closed;
    final nearby = widget.presence != null;
    return AlertDialog(
      title: Text(
        !running
            ? 'Sharing ended'
            : nearby
            ? 'Nearby devices'
            : 'Scan to download',
        textAlign: TextAlign.center,
        style: face(21, weight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (running) ...[
                Text(
                  '${widget.count == 0 ? 'Clipboard text' : amount(widget.count)}  ·  ${remaining ~/ 60}:${(remaining % 60).toString().padLeft(2, '0')} left',
                  style: face(13, color: context.muted),
                ),
                const SizedBox(height: 16),
                if (nearby) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.wash,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      widget.session.paired
                          ? LucideIcons.check
                          : LucideIcons.radio,
                      color: context.primary,
                      size: 30,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (widget.session.paired)
                    Text(
                      'Connected. Keep this window open until the download finishes.',
                      style: face(15),
                      textAlign: TextAlign.center,
                    )
                  else if (widget.session.locked)
                    Text(
                      'Too many incorrect codes. Stop sharing and try again.',
                      style: face(15, color: danger),
                      textAlign: TextAlign.center,
                    )
                  else if (name == null)
                    Text('Starting local discovery…', style: face(14))
                  else ...[
                    CustomPaint(
                      size: const Size.square(196),
                      painter: _QrPainter(pairingMatrix),
                    ),
                    Text(name!, style: face(17, weight: FontWeight.w700)),
                    Text(
                      '${widget.session.url.host} · ${shortKey(widget.session.pin!)}',
                      style: face(13, color: context.muted),
                    ),
                    const SizedBox(height: 12),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${code!.substring(0, 4)} ${code!.substring(4)}',
                        style: face(
                          32,
                          weight: FontWeight.w700,
                          color: context.primary,
                          spacing: 3,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'In Network locations, scan this QR code or compare the key above and enter your one-time code.',
                      style: face(14),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ] else ...[
                  CustomPaint(
                    size: const Size.square(222),
                    painter: _QrPainter(matrix),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Keep this window open. Scan from a device on the same trusted Wi-Fi network.',
                    style: face(13, color: context.muted),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    url,
                    style: face(12, color: context.primary),
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (running && (!nearby || code != null && name != null))
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: nearby ? ticket : url),
              );
              if (mounted) setState(() => copied = true);
            },
            icon: Icon(copied ? LucideIcons.check : LucideIcons.copy, size: 16),
            label: Text(
              copied
                  ? 'Copied'
                  : nearby
                  ? 'Copy pairing link'
                  : 'Copy link',
            ),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(running ? 'Stop sharing' : 'Close'),
        ),
      ],
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage matrix;
  _QrPainter(this.matrix);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    paint.color = Colors.black;
    final count = matrix.moduleCount;
    final cell = size.shortestSide / (count + 8);
    for (int row = 0; row < count; row++) {
      for (int col = 0; col < count; col++) {
        if (matrix.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH((col + 4) * cell, (row + 4) * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter previous) => previous.matrix != matrix;
}
