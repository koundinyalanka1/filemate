part of 'main.dart';

const _vaultKey = 'filemate.vault.v1';
Future<Vault> _vault() async => Vault(
  Directory(
    p.join((await getApplicationSupportDirectory()).path, '.filemate-vault'),
  ),
);

Future<bool> _auth() => LocalAuthentication().authenticate(
  localizedReason: 'Unlock Filemate on this device',
  biometricOnly: !Platform.isWindows,
);
Future<VaultSession> _biometric(Vault vault) async {
  if (!await _auth()) throw const Problem('Authentication cancelled.');
  final secure = await openSecureStorage();
  final key = await secure.read(key: _vaultKey);
  if (key == null) throw const Problem('Use your password to unlock.');
  return vault.withKey(base64Decode(key));
}

extension _Privacy on _WorkspaceState {
  Future<VaultSession?> unlockVault({bool requirePassword = false}) async {
    final vault = await _vault();
    final exists = await vault.header.exists();
    if (!mounted) return null;
    if (exists &&
        !requirePassword &&
        b.preferences.getBool('biometrics') == true) {
      final mode = await pick(context, 'Unlock Filemate', {
        1: 'Use device authentication',
        2: 'Use password',
      });
      if (mode == null || !mounted) return null;
      if (mode == 1) return perform(() => _biometric(vault), refresh: false);
    }
    final password = await formDialog<String>(
      context,
      exists ? 'Unlock Filemate' : 'Create private vault',
      ['Password', if (!exists) 'Confirm password'],
      (f) {
        if (!exists && (f.first.length < 12 || f.first != f.last)) {
          throw const Problem(
            'Use at least 12 characters and match both passwords.',
          );
        }
        return f.first;
      },
      secret: {0, 1},
      hint: exists ? null : 'This password also protects app lock. Keep a safe copy. There is no password recovery.',
    );
    if (password == null || !mounted) return null;
    return perform(
      () => vault.unlock(password, create: !exists),
      refresh: false,
    );
  }

  Future<void> privacy([List<Item>? files]) async {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final session = await unlockVault();
    if (session == null || !mounted) return;
    if (files != null) {
      await perform(() async {
        for (final file in files) {
          await session.store(b.fs, file.path);
        }
        if (mounted) {
          b.clear();
          toast('Encrypted ${amount(files.length)} • Originals kept');
        }
      });
      return;
    }
    final prefs = b.preferences;
    final lock = prefs.getBool('appLock') == true;
    final bio = prefs.getBool('biometrics') == true;
    final mode = await pick(context, 'Private vault', {
      1: 'Browse encrypted files',
      2: lock ? 'Disable app lock' : 'Lock on startup and in background',
      if (!Platform.isLinux)
        3: bio
            ? 'Disable device authentication'
            : Platform.isWindows
            ? 'Enable Windows Hello'
            : 'Enable biometric unlock',
      if (lock) 4: 'Lock now',
    });
    if (mode == null || !mounted) return;
    if (mode == 4) {
      _Gate.of(context)?.lock();
      return;
    }
    if (mode == 2) {
      if (lock && await unlockVault(requirePassword: true) == null) return;
      await prefs.setBool('appLock', !lock);
      if (mounted) toast(lock ? 'App lock off' : 'App lock on');
      return;
    }
    if (mode == 3) {
      await perform(() async {
        final secure = await openSecureStorage();
        if (bio) {
          await secure.delete(key: _vaultKey);
        } else {
          if (!await _auth()) return;
          final value = base64Encode(session.wrappingKey);
          await secure.write(key: _vaultKey, value: value);
          if (await secure.read(key: _vaultKey) != value) {
            throw const Problem('Secure storage unavailable.');
          }
        }
        await prefs.setBool('biometrics', !bio);
        if (mounted) {
          toast(bio ? 'Device authentication off' : 'Device authentication on');
        }
      }, refresh: false);
      return;
    }
    final entries = await perform(session.entries, refresh: false);
    if (entries == null || !mounted) return;
    if (entries.isEmpty) {
      toast('Select files and choose Copy to vault to get started.');
      return;
    }
    final entry = await pick(context, 'Encrypted files', {
      for (final item in entries) item: '${item.name}  ·  ${bytes(item.size)}',
    });
    if (entry == null || !mounted) return;
    final option = await pick(context, entry.name, {
      1: 'Decrypt a copy to ${b.destination}',
      2: 'Delete encrypted copy',
    });
    if (!mounted) return;
    if (option == 1) {
      final path = await perform(
        () => session.export(entry.id, b.fs, b.destination),
      );
      if (mounted && path != null) toast('Exported ${p.basename(path)}');
    } else if (option == 2 &&
        await confirm(
          'Permanently delete?',
          'This encrypted copy cannot be recovered.',
          'Delete',
          destructive: true,
        )) {
      await perform(() => session.remove(entry.id));
    }
  }
}

/// Keep open routes and in-progress editors mounted behind the lock screen.
class _Gate extends StatefulWidget {
  final Widget child;
  final SharedPreferences prefs;
  const _Gate(this.prefs, this.child);
  static _GateState? of(BuildContext ctx) =>
      ctx.findAncestorStateOfType<_GateState>();
  @override
  State<_Gate> createState() => _GateState();
}

class _GateState extends State<_Gate> with WidgetsBindingObserver {
  late bool locked = widget.prefs.getBool('appLock') == true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    super.dispose();
  }

  void lock() {
    if (!mounted || locked) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => locked = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        widget.prefs.getBool('appLock') == true) {
      lock();
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ExcludeFocus(
        excluding: locked,
        child: Offstage(offstage: locked, child: widget.child),
      ),
      if (locked)
        HeroControllerScope.none(
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => _UnlockPanel(widget.prefs, () {
                if (mounted) setState(() => locked = false);
              }),
            ),
          ),
        ),
    ],
  );
}

class _UnlockPanel extends StatefulWidget {
  final SharedPreferences prefs;
  final VoidCallback onUnlocked;
  const _UnlockPanel(this.prefs, this.onUnlocked);
  @override
  State<_UnlockPanel> createState() => _UnlockPanelState();
}

class _UnlockPanelState extends State<_UnlockPanel> {
  @override
  void dispose() {
    secret.dispose();
    super.dispose();
  }

  final secret = TextEditingController();
  bool busy = false;
  String? error;
  Future<void> unlock(bool bio) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final vault = await _vault();
      if (bio) {
        await _biometric(vault);
      } else {
        await vault.unlock(secret.text);
      }
      if (mounted) {
        secret.clear();
        widget.onUnlocked();
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Could not unlock. Try your vault password.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Material(
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 350),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(LucideIcons.lock, size: 36, color: context.primary),
              const SizedBox(height: 18),
              Text(
                'Filemate is locked',
                textAlign: TextAlign.center,
                style: face(24, weight: FontWeight.bold),
              ),
              const SizedBox(height: 24),
              TextField(
                controller: secret,
                obscureText: true,
                enableInteractiveSelection: false,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Vault password',
                  errorText: error,
                ),
                onSubmitted: (_) => unlock(false),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: busy ? null : () => unlock(false),
                child: Text(busy ? 'Checking…' : 'Unlock'),
              ),
              if (widget.prefs.getBool('biometrics') == true)
                TextButton(
                  onPressed: busy ? null : () => unlock(true),
                  child: const Text('Use device authentication'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
