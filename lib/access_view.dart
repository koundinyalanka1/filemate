part of 'main.dart';

/// Ask for access to one file or folder the system refused. True once it
/// opens, null if the user declined or has to answer in another app.
Future<bool?> _unlock(BuildContext context, String path) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(text)));
  final name = p.basename(path);
  final lock = lockOn(path);
  final question = switch (lock) {
    Lock.owner => (
      'Unlock “$name”?',
      'You own this item, but its permission to open is switched off. Filemate can switch it back on for your account.',
      'Unlock',
    ),
    Lock.admin => (
      'Ask an administrator?',
      '“$name” belongs to another account. If an administrator approves, your account can read it until that permission is removed.',
      'Continue',
    ),
    Lock.system when Platform.isWindows => (
      'Ask Windows for access?',
      'File Explorer opens “$name” and asks for permission. Choose Continue there, then come back to Filemate.',
      'Open File Explorer',
    ),
    // The Mac and iPhone folder windows explain themselves.
    _ => null,
  };
  if (question case (final title, final body, final action)
      when !await ask(context, title, body, action)) {
    return null;
  }
  try {
    final open = await openLock(lock, path);
    if (open == false) {
      say(
        lock == Lock.never && Platform.isAndroid
            ? 'Android lets no other app open “$name”.'
            : 'Filemate can’t open “$name”. It may belong to another account.',
      );
    }
    return open;
  } catch (e) {
    say(explain(e));
    return false;
  }
}

extension _Access on _WorkspaceState {
  /// Phones and Macs start in a folder of their own, which is empty until the
  /// user puts something there.
  bool get ownFolder => widget.askAccess && b.root == b.initialRoot;

  String get libraryName => ownFolder
      ? 'Filemate folder'
      : Platform.isAndroid && b.root == b.allowed
      ? 'Device storage'
      : switch (p.basename(b.root)) {
          // Apple's folder names behind On My iPhone and iCloud Drive.
          'File Provider Storage' => 'On this device',
          'com~apple~CloudDocs' => 'iCloud Drive',
          final name => name,
        };

  /// Ask the system for the user's files and switch to them. Access allowed
  /// earlier is used straight away unless [another] folder is wanted.
  Future<void> allow({bool introduce = false, bool another = false}) async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final earlier = another ? null : await allowedLibrary(b.preferences);
    if (!mounted) return;
    // Android leaves for its settings, so say what to do there every time.
    if (earlier == null && (introduce || Platform.isAndroid)) {
      final agreed = await ask(
        context,
        'Show your files in Filemate?',
        Platform.isAndroid
            ? 'Android hides shared files from Filemate until you turn on All files access. Turn it on for Filemate on the next screen, then come back. Without it you can still use Filemate’s own folder and the system picker.'
            : Platform.isIOS
            ? 'iPhone and iPad let apps open only the folders you choose. Pick one on this device or in iCloud Drive, and Filemate will remember it.'
            : 'macOS lets Filemate open only its own folder until you allow another one. The next window starts in your home folder, so choose Allow there. macOS may then ask about Desktop, Documents and Downloads.',
        Platform.isIOS ? 'Choose folder' : 'Continue',
        dismiss: 'Not now',
      );
      if (!agreed || !mounted) return;
    }
    final next =
        earlier ??
        await perform<Library?>(() async {
          final folder = await requestAccess();
          return folder == null ? null : Library(folder);
        }, refresh: false);
    if (next == null || !mounted) return;
    b.allowed = next.root;
    b.preferences.setBool('access.granted', true);
    show(next);
  }

  Future<void> unlock(String path) async {
    if (await _unlock(context, path) == true && mounted) await b.refresh();
  }

  /// Folders a scan had to leave out because the system refused them.
  Future<void> unlockOne(List<String> folders) async {
    final path = folders.length == 1
        ? folders.single
        : await pick(context, 'Allow access to', {
            // Unlocking one scans again, which brings up any others.
            for (final folder in folders.take(50))
              folder: p.relative(folder, from: b.root),
          });
    if (path != null && mounted) await unlock(path);
  }

  Widget accessCard() => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 26),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: context.wash,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 18,
      runSpacing: 14,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Your own files aren’t shown yet',
                style: face(15, weight: FontWeight.w600),
              ),
              const SizedBox(height: 5),
              Text(
                Platform.isIOS
                    ? 'This is Filemate’s own folder. Choose a folder on this device to see its files here.'
                    : 'This is Filemate’s own folder. Allow access to see the files on this ${mobile ? 'device' : 'Mac'}.',
                style: face(13, color: context.muted),
              ),
            ],
          ),
        ),
        FilledButton(
          onPressed: b.busy ? null : allow,
          child: Text(
            b.allowed != null
                ? 'Show my files'
                : Platform.isIOS
                ? 'Choose folder'
                : 'Allow access',
          ),
        ),
      ],
    ),
  );
}
