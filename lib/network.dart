part of 'main.dart';

extension _Network on _WorkspaceState {
  Future<void> networkLocations() async {
    if (b.busy) return;
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final choice = await showDialog<Object>(
      context: context,
      builder: (_) => _Locations(b.preferences),
    );
    if (!mounted || choice == null) return;
    if (choice == 'icloud') {
      await importFiles();
      return;
    }
    if (choice == 'mounted') {
      await switchFolder();
      return;
    }
    final files = choice as PhoneFiles;
    final location = (await files.discover()).single;
    if (!mounted) {
      await files.release();
      return;
    }
    final hub = DeviceHub.network(files, location);
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => AndroidBrowser(
          hub: hub,
          model: b,
          library: b.fs,
          destination: b.destination,
          showHidden: b.hidden,
        ),
      );
    } finally {
      await files.release();
      hub.dispose();
      if (mounted) b.refresh();
    }
  }
}

class _Locations extends StatefulWidget {
  final SharedPreferences prefs;
  const _Locations(this.prefs);
  @override
  State<_Locations> createState() => _LocationsState();
}

class _LocationsState extends State<_Locations> {
  static const keyName = 'webdav.locations';
  final url = TextEditingController();
  final user = TextEditingController();
  final password = TextEditingController();
  late final saved = widget.prefs.getStringList(keyName) ?? <String>[];
  String? error;
  bool save = true;
  final discovery = WifiDiscovery();
  final form = GlobalKey();

  @override
  void initState() {
    super.initState();
    discovery.refresh();
  }

  @override
  void dispose() {
    discovery.dispose();
    url.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  void fillAddress(String address) {
    url.text = address;
    user.clear();
    password.clear();
    setState(() {
      save = false;
      error = null;
    });
    Scrollable.ensureVisible(
      form.currentContext!,
      duration: const Duration(milliseconds: 200),
    );
  }

  Future<void> choose(NearbyHost host) async {
    switch (host.kind) {
      case ServiceKind.filemate:
        final peer = await showDialog<PeerFiles>(
          context: context,
          builder: (_) => _PairDialog(host),
        );
        if (mounted && peer != null) await receive(peer);
      case ServiceKind.dav:
      case ServiceKind.davs:
        fillAddress(host.uri.toString());
      case ServiceKind.smb:
        final native = await showDialog<bool>(
          context: context,
          builder: (_) => _OpenSmb(host),
        );
        if (mounted && native == true) await server('SMB', host.uri.toString());
    }
  }

  Widget nearby() => ListenableBuilder(
    listenable: discovery,
    builder: (context, _) {
      final hosts = discovery.hosts;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(LucideIcons.wifi, color: context.primary, size: 19),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Nearby on Wi-Fi',
                  style: face(15, weight: FontWeight.w700),
                ),
              ),
              tool(
                LucideIcons.refreshCw,
                'Refresh nearby devices',
                discovery.refresh,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (hosts.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.side,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                discovery.unavailable
                    ? 'Discovery unavailable. Check local network access or enter a WebDAV address below.'
                    : 'Looking for shared folders. To send from Filemate, choose Quick share → Nearby devices on the same Wi-Fi.',
                style: face(13, color: context.muted),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 218),
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  children: [
                    for (final host in hosts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: Tap(
                          () => choose(host),
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                Icon(
                                  switch (host.kind) {
                                    ServiceKind.filemate => LucideIcons.radio,
                                    ServiceKind.smb => LucideIcons.hardDrive,
                                    _ => LucideIcons.server,
                                  },
                                  size: 21,
                                  color: host.kind == ServiceKind.filemate
                                      ? context.primary
                                      : ocean,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        host.pin != null &&
                                                (widget.prefs.getStringList(
                                                          trustedKey,
                                                        ) ??
                                                        [])
                                                    .any(
                                                      (s) => s.startsWith(
                                                        host.pin!,
                                                      ),
                                                    )
                                            ? '${host.name} · Verified'
                                            : host.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: face(
                                          14,
                                          weight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        '${host.kind.label}  ·  ${host.address}',
                                        style: face(12, color: context.muted),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  LucideIcons.chevronRight,
                                  size: 16,
                                  color: context.muted,
                                ),
                              ],
                            ),
                          ),
                          fill: host.kind == ServiceKind.filemate
                              ? context.wash
                              : context.side,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
      );
    },
  );

  void connect() {
    FocusScope.of(context).unfocus();
    try {
      final dav = WebDav(
        url.text,
        user: user.text.trim(),
        password: password.text,
      );
      if (save && !saved.contains(dav.root.toString())) {
        saved.add(dav.root.toString());
        widget.prefs.setStringList(keyName, saved);
      }
      Navigator.pop(context, dav);
    } on Problem catch (e) {
      setState(() => error = e.message);
    }
  }

  Widget field(
    TextEditingController input,
    String label, {
    bool secret = false,
    String? hint,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: TextField(
        controller: input,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        style: face(14),
        textInputAction: secret ? TextInputAction.done : TextInputAction.next,
        onSubmitted: secret ? (_) => connect() : null,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
    title: Text('Network locations', style: face(21, weight: FontWeight.w700)),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            nearby(),
            Wrap(
              children: [
                if (mobile || Platform.isMacOS)
                  TextButton.icon(
                    onPressed: () => pairLink(true),
                    icon: const Icon(LucideIcons.scanLine, size: 16),
                    label: const Text('Scan QR'),
                  ),
                TextButton(
                  onPressed: () => pairLink(false),
                  child: const Text('Pair with link'),
                ),
                TextButton(
                  onPressed: trusted,
                  child: const Text('Trusted devices'),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final kind in ['SMB', 'SFTP'])
                  OutlinedButton(
                    onPressed: () => server(kind),
                    child: Text(kind),
                  ),
                OutlinedButton(
                  onPressed: cloud,
                  child: const Text('Cloud storage'),
                ),
              ],
            ),
            if (!mobile)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(LucideIcons.hardDrive, color: context.primary),
                title: Text(
                  'Open a mounted drive',
                  style: face(14, weight: FontWeight.w600),
                ),
                subtitle: Text(
                  'Choose a connected SMB share or NAS folder',
                  style: face(12, color: context.muted),
                ),
                trailing: const Icon(LucideIcons.chevronRight, size: 16),
                onTap: () => Navigator.pop(context, 'mounted'),
              ),
            for (final address in saved.toList())
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(LucideIcons.server, color: context.primary),
                title: Text(
                  Uri.parse(address).host,
                  style: face(14, weight: FontWeight.w600),
                ),
                subtitle: Text(
                  address,
                  style: face(12, color: context.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => fillAddress(address),
                trailing: tool(LucideIcons.x, 'Forget address', () {
                  setState(() => saved.remove(address));
                  widget.prefs.setStringList(keyName, saved);
                }),
              ),
            if (!mobile || saved.isNotEmpty)
              Divider(height: 24, color: context.line),
            Text(
              'Connect with WebDAV',
              key: form,
              style: face(15, weight: FontWeight.w700),
            ),
            field(url, 'Folder URL', hint: 'https://cloud.example.com/dav/'),
            field(user, 'Username (optional)'),
            field(password, 'Password or app password', secret: true),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text('Remember this address', style: face(13)),
              subtitle: Text(
                'Passwords stay in memory only.',
                style: face(12, color: context.muted),
              ),
              value: save,
              onChanged: (v) => setState(() => save = v ?? false),
            ),
            if (error != null) Text(error!, style: face(13, color: danger)),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: connect, child: const Text('Connect')),
    ],
  );
}

class _PairDialog extends StatefulWidget {
  final NearbyHost host;
  const _PairDialog(this.host);

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  bool remember = false;
  final code = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  Future<void> pair() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final peer = await PeerFiles.connect(
        widget.host.uri,
        widget.host.name,
        code.text,
        pin: widget.host.pin,
      );
      if (remember && peer.pin != null) await trustSender(peer);
      if (mounted) Navigator.pop(context, peer);
    } on Problem catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.host.name, style: face(20, weight: FontWeight.w700)),
    scrollable: true,
    content: SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.host.address, style: face(14, color: context.primary)),
          const SizedBox(height: 14),
          Text(
            widget.host.pin == null
                ? 'This sender needs to update Filemate for encrypted transfers.'
                : 'Match this key on the sender before entering the code.\n${shortKey(widget.host.pin!)}',
            style: face(14),
          ),
          const SizedBox(height: 18),
          if (widget.host.pin != null)
            TextField(
              controller: code,
              autofocus: true,
              enabled: !busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              style: face(20, spacing: 2),
              decoration: const InputDecoration(
                labelText: '8-digit code',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => pair(),
            ),
          if (widget.host.pin != null)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: remember,
              onChanged: (v) => setState(() => remember = v == true),
              title: const Text('Remember verified sender'),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: face(13, color: danger)),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy || widget.host.pin == null ? null : pair,
        child: Text(busy ? 'Connecting…' : 'Pair'),
      ),
    ],
  );
}

class _OpenSmb extends StatefulWidget {
  final NearbyHost host;
  const _OpenSmb(this.host);

  @override
  State<_OpenSmb> createState() => _OpenSmbState();
}

class _OpenSmbState extends State<_OpenSmb> {
  bool failed = false;
  String get address => Platform.isWindows
      ? r'\\' + widget.host.address
      : widget.host.uri.toString();

  Future<void> open() async {
    var opened = false;
    try {
      if (Platform.isWindows) {
        final explorer = p.join(
          Platform.environment['SystemRoot'] ?? r'C:\Windows',
          'explorer.exe',
        );
        await Process.start(explorer, [
          address,
        ], mode: ProcessStartMode.detached);
        opened = true;
      } else {
        opened = await launchUrl(
          widget.host.uri,
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (_) {
      // Platforms without an SMB handler can still use the displayed address.
    }
    if (!mounted) return;
    if (opened) {
      Navigator.pop(context);
    } else {
      setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.host.name, style: face(20, weight: FontWeight.w700)),
    scrollable: true,
    content: SizedBox(
      width: 330,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(address, style: face(15, color: context.primary)),
          const SizedBox(height: 12),
          Text(
            'Open this SMB server in your system file manager? Only open servers you trust. Your system may send saved credentials.',
            style: face(14),
          ),
          if (failed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'No SMB handler found. Copy the address into a file manager that supports SMB.',
                style: face(13, color: danger),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () {
          Clipboard.setData(ClipboardData(text: address));
          Navigator.pop(context);
        },
        child: const Text('Copy address'),
      ),
      FilledButton(onPressed: open, child: const Text('Open')),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Use Filemate'),
      ),
    ],
  );
}

const trustedKey = 'trustedSenders';
Future<void> trustSender(PeerFiles peer) async {
  final prefs = await SharedPreferences.getInstance();
  final entries = prefs.getStringList(trustedKey) ?? [];
  await prefs.setStringList(trustedKey, [
    ...entries.where((e) => !e.startsWith(peer.pin!)),
    '${peer.pin} ${peer.device.name}',
  ]);
}

extension _Invites on _LocationsState {
  Future<void> trusted() async {
    final list = widget.prefs.getStringList(trustedKey) ?? [];
    final selected = await pick<String>(
      context,
      list.isEmpty ? 'No trusted devices' : 'Choose a sender to forget',
      {
        for (final item in list.where((s) => s.length >= 65))
          item: '${item.substring(65)} · ${shortKey(item)}',
        '': 'Close',
      },
    );
    if (selected != null && selected.isNotEmpty) {
      await widget.prefs.setStringList(
        trustedKey,
        list.where((s) => s != selected).toList(),
      );
      if (mounted) discovery.refresh();
    }
  }

  Future<void> receive(PeerFiles peer) async {
    final text = peer.clipboard;
    if (text == null) {
      Navigator.pop(context, peer);
      return;
    }
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Receive clipboard text?'),
        content: Text(text, maxLines: 6, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Copy text'),
          ),
        ],
      ),
    );
    if (accept == true) await Clipboard.setData(ClipboardData(text: text));
    if (mounted) Navigator.pop(context);
  }

  Future<void> pairLink(bool scan) async {
    String? raw;
    if (scan) {
      bool found = false;
      raw = await showDialog<String>(
        context: context,
        builder: (ctx) => Dialog(
          child: SizedBox(
            width: 400,
            height: 480,
            child: Column(
              children: [
                ListTile(
                  title: const Text('Scan the sender’s code'),
                  trailing: tool(
                    LucideIcons.x,
                    'Close',
                    () => Navigator.pop(ctx),
                  ),
                ),
                Expanded(
                  child: MobileScanner(
                    onDetect: (capture) {
                      final text = capture.barcodes.firstOrNull?.rawValue;
                      if (!found && text != null && ctx.mounted) {
                        found = true;
                        Navigator.pop(ctx, text);
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      raw = await formDialog<String>(
        context,
        'Pair with link',
        ['Paste pairing link'],
        (f) => f.first,
        secret: {0},
      );
    }
    if (raw == null || !mounted) return;
    try {
      final ticket = parseInvitation(raw);
      final choice = await pick<String>(
        context,
        'Pair with ${ticket.origin.host}?',
        {
          'pair': 'Connect once · ${shortKey(ticket.pin)}',
          'save': 'Connect and remember sender',
          'cancel': 'Cancel',
        },
      );
      if (choice == null || choice == 'cancel' || !mounted) return;
      final peer = await PeerFiles.connect(
        ticket.origin,
        'Filemate ${ticket.origin.host}',
        ticket.code,
        pin: ticket.pin,
      );
      if (choice == 'save') await trustSender(peer);
      if (mounted) await receive(peer);
    } catch (e) {
      if (mounted) await pick(context, explain(e), {'ok': 'Close'});
    }
  }
}
