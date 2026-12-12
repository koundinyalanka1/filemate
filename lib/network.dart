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
    if (choice == 'mounted') {
      await switchFolder();
      return;
    }
    final dav = choice as WebDav;
    final hub = DeviceHub.network(dav, dav.device);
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
      await dav.release();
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
  @override
  void dispose() {
    url.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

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
    title: Text('Network locations', style: face(21, weight: FontWeight.w700)),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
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
                onTap: () {
                  url.text = address;
                  user.clear();
                  password.clear();
                  setState(() => error = null);
                },
                trailing: tool(LucideIcons.x, 'Forget address', () {
                  setState(() => saved.remove(address));
                  widget.prefs.setStringList(keyName, saved);
                }),
              ),
            if (!mobile || saved.isNotEmpty)
              Divider(height: 24, color: context.line),
            Text(
              'Connect with WebDAV',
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
