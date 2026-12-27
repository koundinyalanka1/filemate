import 'dart:async';
import 'dart:convert';

import 'package:local_auth/local_auth.dart';

import 'secure_storage.dart';
import 'vault.dart';

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:qr/qr.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'access.dart';
import 'browser.dart';
import 'organize.dart';
import 'sync.dart';
import 'preview.dart';
import 'archives.dart';

import 'package:archive/archive_io.dart' show ArchivePasswordException;

import 'design.dart';
import 'desk.dart';
import 'servers.dart';
import 'identity.dart';

import 'package:mobile_scanner/mobile_scanner.dart' show MobileScanner;

import 'cloud.dart';
import 'discovery.dart';
import 'peer.dart';
import 'storage_view.dart';
import 'storage.dart';
import 'library.dart';
import 'usb/adb.dart';
import 'usb/android_browser.dart';
import 'usb/devices.dart';
import 'usb/mtp.dart';
import 'usb/transfer.dart';
import 'webdav.dart';
import 'nearby.dart';

part 'access_view.dart';
part 'actions.dart';
part 'privacy.dart';
part 'desk_view.dart';
part 'forms.dart';
part 'tools.dart';
part 'sync_view.dart';
part 'views.dart';
part 'network.dart';
part 'sharing.dart';

bool get mobile => Platform.isIOS || Platform.isAndroid;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final home =
      Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  final private = mobile || Platform.isMacOS;
  final dir = private || home == null || !Directory(home).existsSync()
      ? await getApplicationDocumentsDirectory()
      : Directory(home);
  await dir.create(recursive: true);
  final own = Library(dir.path);
  if (private && !(prefs.getBool('initialized') ?? false)) {
    for (final name in ['Documents', 'Downloads', 'Music', 'Pictures']) {
      try {
        own.create(own.root, name, isFolder: true);
      } on Problem {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    await prefs.setBool('initialized', true);
  }
  final allowed = private ? await allowedLibrary(prefs) : null;
  runApp(
    Filemate(
      Browser(allowed ?? own, prefs, own: own.root),
      desktopAndroid: !mobile,
      askAccess: private,
    ),
  );
}

class Filemate extends StatelessWidget {
  final Browser model;
  final bool desktopAndroid;

  /// The system hides the user's files until they allow access.
  final bool askAccess;
  const Filemate(
    this.model, {
    super.key,
    this.desktopAndroid = false,
    this.askAccess = false,
  });

  ThemeData theme(Brightness mode) {
    final dark = mode == Brightness.dark;
    final brand = Color(model.preferences.getInt('brand') ?? accent.toARGB32());
    final palette = ColorScheme.fromSeed(seedColor: brand, brightness: mode)
        .copyWith(
          primary: dark ? Color.lerp(brand, Colors.white, .5)! : brand,
          onPrimary: dark ? const Color(0xff242243) : Colors.white,
          surface: dark ? const Color(0xff181a25) : Colors.white,
          onSurface: dark ? const Color(0xfff6f6ff) : const Color(0xff202338),
        );
    return ThemeData(
      colorScheme: palette,
      fontFamily: 'Inter',
      scaffoldBackgroundColor: palette.surface,
      dividerColor: dark ? const Color(0xff303444) : const Color(0xffe9ebf3),
      splashFactory: InkSparkle.splashFactory,
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: brand,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: Colors.black26,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 450),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, child) => MaterialApp(
      title: 'Filemate',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      themeMode: model.dark ? ThemeMode.dark : ThemeMode.light,
      builder: (ctx, child) => _Gate(model.preferences, child!),
      home: Workspace(
        model,
        desktopAndroid: desktopAndroid,
        askAccess: askAccess,
      ),
    ),
  );
}

class Workspace extends StatefulWidget {
  final Browser model;
  final DeviceHub? usb;
  final bool desktopAndroid;
  final bool askAccess;
  const Workspace(
    this.model, {
    this.usb,
    this.desktopAndroid = false,
    this.askAccess = false,
    super.key,
  });
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  Browser get b => widget.model;
  final scaffold = GlobalKey<ScaffoldState>();
  final search = TextEditingController();
  final focus = FocusNode();
  final workspaceFocus = FocusNode(debugLabel: "File list");
  Timer? timer;
  TransferProgress? transferring;
  late final devices =
      widget.usb ??
      (widget.desktopAndroid
          ? DeviceHub(
              Mtp(),
              const Adb(wireless: true, stable: true),
              adbOnly: !Platform.isMacOS,
            )
          : null);
  bool backingUp = false;
  String? lastCamera;
  bool connected = false;
  bool showingPhone = false;

  void deviceChanged() {
    final attached = devices!.attached;
    checkCamera();
    final clip = b.remote;
    if (clip != null &&
        clip.mode != Connection.webdav &&
        !devices!.devices(clip.mode).contains(clip.device)) {
      b.cancelClip();
    }
    if (attached == connected || !mounted) return;
    setState(() => connected = attached);
    if (showingPhone || ModalRoute.of(context)?.isCurrent != true) return;
    if (attached) {
      toast('Android device detected', action: 'Browse', undo: openPhone);
    } else {
      toast('Android device disconnected');
    }
  }

  Future<void> openPhone() async {
    if (!mounted || devices == null || showingPhone || b.busy) return;
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    showingPhone = true;
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => AndroidBrowser(
          hub: devices!,
          model: b,
          library: b.fs,
          destination: b.destination,
          showHidden: b.hidden,
        ),
      );
    } finally {
      showingPhone = false;
      if (mounted) b.refresh();
    }
  }

  Future<void> maintenance() async {
    final fs = b.fs;
    try {
      final days = b.preferences.getInt('retention.${fs.root}') ?? 0;
      if (days > 0) {
        final count = await expireTrash(fs, days);
        if (mounted && b.fs == fs && count > 0) {
          b.refresh();
          toast('Removed $count expired items from Trash');
        }
      }
      final free = await lowSpace(fs.root);
      if (mounted && b.fs == fs && free != null) {
        toast(
          'Low space • ${bytes(free)} free',
          action: 'Review',
          undo: storage,
        );
      }
    } catch (e) {
      if (mounted) toast(explain(e));
    }
  }

  bool searching = false;
  bool get wide => MediaQuery.sizeOf(context).width >= 930;
  bool get phone => MediaQuery.sizeOf(context).width < 630;
  bool get smallBody =>
      MediaQuery.sizeOf(context).width - (wide ? 238 : 0) < 740;
  double get margin => phone
      ? 18
      : MediaQuery.sizeOf(context).width >= 1150
      ? 38
      : 26;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    devices
      ?..addListener(deviceChanged)
      ..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        b.refresh();
        maintenance();
        // Ask once on opening. Afterwards Home keeps a button for it.
        if (ownFolder && b.preferences.getBool('access.asked') != true) {
          b.preferences.setBool('access.asked', true);
          allow(introduce: true);
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      devices?.refresh();
      if (!b.busy && !showingPhone) b.wake();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    devices?.dispose();
    timer?.cancel();
    search.dispose();
    focus.dispose();
    workspaceFocus.dispose();
    super.dispose();
  }

  void startSearch() {
    setState(() => searching = true);
    focus.requestFocus();
  }

  void stopSearch() {
    timer?.cancel();
    workspaceFocus.requestFocus();
    search.clear();
    if (searching) setState(() => searching = false);
  }

  void go(Place view, [String? path]) {
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    stopSearch();
    b.go(view, path);
  }

  void back() {
    if (searching || b.query.isNotEmpty || focus.hasFocus) {
      stopSearch();
      b.search('');
      return;
    }
    b.back();
  }

  void toast(String message, {String? action, VoidCallback? undo}) {
    if (!mounted) return;
    final queue = ScaffoldMessenger.of(context)..clearSnackBars();
    queue.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 4, overflow: TextOverflow.ellipsis),
        width: phone ? null : 400,
        action: undo == null
            ? null
            : SnackBarAction(label: action!, onPressed: undo),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mac = Platform.isMacOS;
    SingleActivator cmd(LogicalKeyboardKey key, {bool shift = false}) =>
        SingleActivator(key, control: !mac, meta: mac, shift: shift);
    void key(VoidCallback act) {
      if (!focus.hasFocus && !b.busy) act();
    }

    final shortcuts = <ShortcutActivator, VoidCallback>{
      cmd(LogicalKeyboardKey.keyZ): () => key(() => history(false)),
      cmd(LogicalKeyboardKey.keyZ, shift: true): () => key(() => history(true)),
      cmd(LogicalKeyboardKey.keyK): startSearch,
      cmd(LogicalKeyboardKey.keyF): startSearch,
      cmd(LogicalKeyboardKey.keyA): () => key(b.selectAll),
      cmd(LogicalKeyboardKey.keyC): () => key(() => copy(false)),
      cmd(LogicalKeyboardKey.keyX): () => key(() => copy(true)),
      cmd(LogicalKeyboardKey.keyV): () => key(paste),
      cmd(LogicalKeyboardKey.keyN, shift: true): () => key(() => create(true)),
      const SingleActivator(LogicalKeyboardKey.delete): () =>
          key(() => remove(b.picked)),
      const SingleActivator(LogicalKeyboardKey.f2): () => key(
        () => b.picked.length == 1 && !b.inBin ? rename(b.picked.single) : null,
      ),
      const SingleActivator(LogicalKeyboardKey.f5): () => key(b.refresh),
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (b.busy) {
          transferring?.stop();
        } else if (b.selected.isNotEmpty) {
          b.clear();
        } else if (focus.hasFocus || searching || b.query.isNotEmpty) {
          back();
        } else {
          b.cancelClip();
        }
      },
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): back,
      const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
          b.forward,
    };
    for (final (i, action) in [advancedSearch, desk, storage, tools].indexed) {
      final letter = bindings[i];
      final trigger = LogicalKeyboardKey.findKeyByKeyId(letter.codeUnitAt(0));
      if (trigger != null) {
        shortcuts[cmd(trigger, shift: true)] = () => key(action);
      }
    }
    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(
        focusNode: workspaceFocus,
        autofocus: true,
        child: PopScope(
          canPop: !b.hasBack && !searching && !b.busy,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && !b.busy) back();
          },
          child: Scaffold(
            key: scaffold,
            drawer: wide
                ? null
                : Drawer(width: 270, child: SafeArea(child: sidebar())),
            bottomNavigationBar:
                wide || searching || MediaQuery.viewInsetsOf(context).bottom > 0
                ? null
                : bottomNav(),
            body: SafeArea(
              child: Stack(
                children: [
                  Row(
                    children: [
                      if (wide) SizedBox(width: 238, child: sidebar()),
                      Expanded(
                        child: Column(
                          children: [
                            topbar(),
                            if (b.selected.isNotEmpty)
                              selectionBar()
                            else if (b.clipCount > 0)
                              pasteBar(),
                            Expanded(
                              child: Stack(
                                children: [
                                  Positioned.fill(child: contents()),
                                  if (b.reading)
                                    const LinearProgressIndicator(minHeight: 2),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (b.busy)
                    Positioned.fill(
                      child: ColoredBox(
                        color: const Color(0x44000000),
                        child: Center(
                          child: transferring == null
                              ? const CircularProgressIndicator()
                              : TransferCard(transferring!),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
