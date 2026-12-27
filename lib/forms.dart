part of 'main.dart';

Future<T?> formDialog<T>(
  BuildContext context,
  String title,
  List<String> labels,
  T Function(List<String>) accept, {
  String? hint,
  String button = 'Continue',
  List<String> initial = const [],
  Set<int> secret = const {},
  Widget? extra,
}) async {
  final fields = [
    for (final (i, _) in labels.indexed)
      TextEditingController(text: i < initial.length ? initial[i] : ''),
  ];
  String? error;
  final result = await showDialog<T>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, draw) {
        void apply() {
          try {
            final answer = accept(fields.map((f) => f.text).toList());
            Navigator.pop(ctx, answer);
          } on Problem catch (e) {
            draw(() => error = e.message);
          } on FormatException {
            draw(() => error = 'Check the values and try again.');
          }
        }

        return AlertDialog(
          insetPadding: const EdgeInsets.all(18),
          scrollable: true,
          title: Text(title, style: face(21, weight: FontWeight.w700)),
          content: SizedBox(
            width: 405,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (hint != null) Text(hint, style: face(13, color: ctx.muted)),
                for (final (i, input) in fields.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: TextField(
                      controller: input,
                      obscureText: secret.contains(i),
                      autocorrect: false,
                      enableSuggestions: false,
                      style: face(14),
                      decoration: InputDecoration(
                        labelText: labels[i],
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      textInputAction: i == fields.length - 1
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onSubmitted: i == fields.length - 1
                          ? (_) => apply()
                          : null,
                    ),
                  ),
                ?extra,
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(error!, style: face(13, color: danger)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: apply, child: Text(button)),
          ],
        );
      },
    ),
  );
  // The dialog route can still be animating out.
  Future<void>.delayed(const Duration(milliseconds: 500), () {
    for (final f in fields) {
      f.dispose();
    }
  });
  return result;
}

Future<bool> ask(
  BuildContext context,
  String title,
  String body,
  String action, {
  String dismiss = 'Cancel',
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
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(dismiss)),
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

Future<T?> pick<T extends Object>(
  BuildContext context,
  String title,
  Map<T, String> items,
) => showDialog<T>(
  context: context,
  builder: (ctx) => SimpleDialog(
    title: Text(title, style: face(20, weight: FontWeight.w700)),
    children: [
      for (final item in items.entries)
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, item.key),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(item.value, style: face(15)),
          ),
        ),
    ],
  ),
);

extension _Connectors on _LocationsState {
  Future<void> server(String type, [String? address]) async {
    final smb = type == 'SMB';
    bool encrypt = true;
    final result = await formDialog<FileServer>(
      context,
      'Connect with $type',
      [
        smb ? 'smb://host/share' : 'sftp://host/path',
        'Username',
        'Password',
        if (!smb) 'SHA256 host fingerprint',
      ],
      (f) {
        final files = FileServer(
          f[0].trim(),
          f[1],
          f[2],
          pin: smb ? '' : f[3].trim(),
          encrypt: encrypt,
        );
        if (files.smb != smb) throw Problem('Enter a $type address.');
        return files;
      },
      secret: {2},
      initial: [address ?? (smb ? 'smb://' : 'sftp://')],
      button: 'Connect',
      hint: smb ? 'Only connect to a trusted server. Signing is required.' : 'Confirm the host key fingerprint with the server owner before signing in.',
      extra: smb
          ? StatefulBuilder(
              builder: (ctx, draw) => SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Require SMB 3 encryption', style: face(14)),
                value: encrypt,
                onChanged: (v) => draw(() => encrypt = v),
              ),
            )
          : null,
    );
    if (mounted && result != null) Navigator.pop(context, result);
  }

  Future<void> cloud() async {
    final choice = await pick<Object>(context, 'Cloud storage', {
      for (final service in Provider.values) service: service.label,
      if (Platform.isIOS || Platform.isMacOS)
        'icloud': Platform.isIOS
            ? 'Import from iCloud Drive'
            : 'Open iCloud Drive folder',
    });
    if (!mounted || choice == null) return;
    if (choice == 'icloud') {
      Navigator.pop(context, Platform.isIOS ? 'icloud' : 'mounted');
      return;
    }
    final provider = choice as Provider;
    final files = await formDialog<CloudFiles>(
      context,
      provider.label,
      ['OAuth access token'],
      (f) => CloudFiles(provider, f.first),
      secret: {0},
      button: 'Connect',
      hint:
          'Use a short-lived token issued by ${provider.label} with file access. It stays in memory. Use Copy to transfer files.',
    );
    if (mounted && files != null) Navigator.pop(context, files);
  }
}
