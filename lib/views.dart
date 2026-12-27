part of 'main.dart';

const mainViews = [
  Place.home,
  Place.files,
  Place.recent,
  Place.starred,
  Place.trash,
];
const icons = [
  LucideIcons.house,
  LucideIcons.folderClosed,
  LucideIcons.clock3,
  LucideIcons.star,
  LucideIcons.trash2,
  LucideIcons.image,
  LucideIcons.fileText,
  LucideIcons.video,
  LucideIcons.music2,
];

extension _Views on _WorkspaceState {
  Future<void> storage() async {
    if (b.busy) return;
    if (scaffold.currentState?.isDrawerOpen ?? false) Navigator.pop(context);
    final trash = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => StorageDashboard(b),
    );
    if (!mounted) return;
    if (trash == true) {
      go(Place.trash);
    } else {
      await b.refresh();
    }
  }

  Widget sidebar() {
    Widget item(
      IconData icon,
      String text,
      VoidCallback onTap, {
      bool active = false,
      Color? color,
    }) {
      final fg = active ? context.primary : context.ink;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Tap(
          onTap,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18.5,
                  color: color ?? (active ? fg : context.muted),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    text,
                    overflow: TextOverflow.ellipsis,
                    style: face(
                      14,
                      color: fg,
                      weight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (active)
                  Container(
                    height: 6,
                    width: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: fg,
                    ),
                  ),
              ],
            ),
          ),
          fill: active ? context.wash : null,
        ),
      );
    }

    Widget caption(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(15, 22, 0, 12),
      child: Text(
        label,
        style: face(
          10.5,
          color: context.muted,
          weight: FontWeight.w700,
          spacing: 1.3,
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: context.side,
        border: Border(right: BorderSide(color: context.line)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 15),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 26, 0, 14),
            child: Row(
              children: [
                const FolderArt(width: 38, color: accent, logo: true),
                const SizedBox(width: 10),
                Text('Filemate', style: face(23, weight: FontWeight.w800)),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                caption('WORKSPACE'),
                for (final view in mainViews)
                  item(
                    icons[view.index],
                    view.title,
                    () => go(view),
                    active: b.place == view,
                  ),
                item(LucideIcons.chartPie, 'Storage & cleanup', storage),
                item(LucideIcons.columns2, 'Split view', desk),
                item(LucideIcons.shield, 'Private vault', privacy),
                item(LucideIcons.wrench, 'File tools', tools),
                item(LucideIcons.clipboard, 'Send clipboard', sendText),
                if (devices != null)
                  item(
                    LucideIcons.smartphone,
                    connected ? 'Android connected' : 'Android USB',
                    openPhone,
                    color: connected ? jade : null,
                  ),
                item(
                  LucideIcons.network,
                  'Network locations',
                  networkLocations,
                ),
                caption('CATEGORIES'),
                for (final view in categories)
                  item(
                    icons[view.index],
                    view.title,
                    () => go(view),
                    active: b.place == view,
                    color: colors[categories.indexOf(view)],
                  ),
                const SizedBox(height: 24),
                locationCard(),
              ],
            ),
          ),
          Divider(height: 20, color: context.line),
          item(LucideIcons.settings2, 'Settings', settings),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget locationCard() {
    final chunks = [for (final place in categories) b.count(place).bytes];
    final (files: files, bytes: total) = b.count();
    chunks.add(total - chunks.fold(0, (a, x) => a + x));
    return Container(
      decoration: BoxDecoration(
        color: context.page,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.line),
      ),
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                mobile ? LucideIcons.smartphone : LucideIcons.hardDrive,
                size: 18,
                color: context.primary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Tooltip(
                  message: b.root,
                  child: Text(
                    libraryName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: face(14, weight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 6,
              child: total == 0
                  ? ColoredBox(color: context.line)
                  : Row(
                      children: [
                        for (var i = 0; i < chunks.length; i++)
                          if (chunks[i] > 0)
                            Expanded(
                              flex: chunks[i],
                              child: ColoredBox(
                                color: [...colors, context.muted][i],
                                child: const SizedBox.expand(),
                              ),
                            ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${bytes(total)} in ${amount(files)}${b.index.whole ? '' : ' so far'}',
            style: face(12, color: context.muted),
          ),
          const SizedBox(height: 16),
          Tap(
            switchFolder,
            Row(
              children: [
                Icon(LucideIcons.folderOpen, size: 15, color: context.primary),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    Platform.isAndroid ? 'Switch storage' : 'Open folder',
                    style: face(
                      12.5,
                      color: context.primary,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget bottomNav() => Container(
    decoration: BoxDecoration(
      color: context.page,
      border: Border(top: BorderSide(color: context.line)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        child: Row(
          children: [
            for (final view in mainViews)
              Expanded(
                child: Tap(
                  () => go(view),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icons[view.index],
                          size: 21,
                          color: b.place == view
                              ? context.primary
                              : context.muted,
                        ),
                        const SizedBox(height: 5),
                        FittedBox(
                          child: Text(
                            view == Place.files ? 'Files' : view.title,
                            style: face(
                              11,
                              color: b.place == view
                                  ? context.primary
                                  : context.muted,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  fill: b.place == view ? context.wash : null,
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget crumbs() {
    final sub = b.place == Place.files && b.directory != b.root;
    return Row(
      children: [
        Icon(icons[b.place.index], size: 16, color: context.muted),
        const SizedBox(width: 9),
        Tap(
          () => go(b.place),
          Text(
            b.place.title,
            style: face(
              13,
              color: sub ? context.muted : context.ink,
              weight: FontWeight.w600,
            ),
          ),
        ),
        if (sub) ...[
          if (p.dirname(b.directory) != b.root) ...[
            Icon(LucideIcons.chevronRight, size: 14, color: context.muted),
            tool(
              LucideIcons.ellipsis,
              'Parent folder',
              () => go(Place.files, p.dirname(b.directory)),
              width: 28,
            ),
          ],
          Icon(LucideIcons.chevronRight, size: 14, color: context.muted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              p.basename(b.directory),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: face(13, weight: FontWeight.w600),
            ),
          ),
        ],
      ],
    );
  }

  Widget searchBox() => Container(
    height: 42,
    decoration: BoxDecoration(
      color: context.side,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.line),
    ),
    child: Row(
      children: [
        const SizedBox(width: 13),
        Icon(LucideIcons.search, size: 17, color: context.muted),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: search,
            focusNode: focus,
            style: face(13),
            textInputAction: TextInputAction.search,
            onChanged: (text) {
              timer?.cancel();
              timer = Timer(
                const Duration(milliseconds: 230),
                () => b.search(text),
              );
            },
            onSubmitted: (text) {
              workspaceFocus.requestFocus();
              timer?.cancel();
              b.search(text);
            },
            decoration: InputDecoration.collapsed(
              hintText: b.place == Place.home
                  ? 'Search files and folders'
                  : 'Search in ${b.place.title}',
              hintStyle: face(13, color: context.muted),
            ),
          ),
        ),
        if (search.text.isNotEmpty || phone)
          tool(LucideIcons.x, 'Clear search', back, size: 16)
        else
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Container(
              decoration: BoxDecoration(
                color: context.page,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: context.line),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Text(
                Platform.isMacOS ? '⌘ K' : 'Ctrl K',
                style: face(11, color: context.muted),
              ),
            ),
          ),
      ],
    ),
  );

  Widget topbar() {
    return Container(
      height: phone ? 64 : 76,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      padding: EdgeInsets.symmetric(horizontal: margin - 6),
      child: Row(
        children: [
          if (!wide && !searching)
            tool(
              LucideIcons.menu,
              'Open sidebar',
              () => scaffold.currentState?.openDrawer(),
            ),
          if (phone && searching)
            Expanded(child: searchBox())
          else if (phone) ...[
            const SizedBox(width: 6),
            const FolderArt(width: 30, color: accent, logo: true),
            const SizedBox(width: 7),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  child: Text(
                    'Filemate',
                    style: face(19, weight: FontWeight.w800),
                  ),
                ),
              ),
            ),
            tool(LucideIcons.search, 'Search', startSearch, size: 20),
          ] else ...[
            tool(
              LucideIcons.arrowLeft,
              'Back',
              b.hasBack ? back : null,
              width: 34,
            ),
            tool(
              LucideIcons.arrowRight,
              'Forward',
              b.forwardStack.isEmpty
                  ? null
                  : () {
                      stopSearch();
                      b.forward();
                    },
              width: 34,
            ),
            VerticalDivider(
              width: 28,
              indent: 27,
              endIndent: 27,
              color: context.line,
            ),
            Expanded(child: crumbs()),
            SizedBox(width: smallBody ? 225 : 310, child: searchBox()),
            const SizedBox(width: 14),
          ],
          if (!phone || !searching) ...[
            tool(
              LucideIcons.refreshCw,
              'Refresh',
              b.refresh,
              color: context.muted,
            ),
            tool(
              b.dark ? LucideIcons.sun : LucideIcons.moon,
              'Switch theme',
              b.theme,
              color: context.muted,
            ),
          ],
        ],
      ),
    );
  }

  Widget section(String title, Place dest) => Padding(
    padding: const EdgeInsets.only(bottom: 14, top: 26),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: face(18, weight: FontWeight.w700, spacing: -.45),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Tap(
          () => go(dest),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                Text(
                  'View all',
                  style: face(
                    13,
                    color: context.primary,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  LucideIcons.chevronRight,
                  size: 15,
                  color: context.primary,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget categoriesRow() => LayoutBuilder(
    builder: (context, c) {
      final cols = c.maxWidth < 690 ? 2 : 4;
      final gap = phone ? 10.0 : 16.0;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final view in categories)
            SizedBox(
              width: (c.maxWidth - gap * (cols - 1)) / cols,
              height: phone ? 84 : 100,
              child: CategoryCard(view, b.count(view), () => go(view)),
            ),
        ],
      );
    },
  );

  Widget heading() {
    return Padding(
      padding: EdgeInsets.only(top: phone ? 20 : 28, bottom: 20),
      child: Row(
        children: [
          if (b.place == Place.files && b.directory != b.root)
            tool(
              LucideIcons.arrowUp,
              'Parent folder',
              () => go(Place.files, p.dirname(b.directory)),
            ),
          Expanded(
            child: Text(
              b.title,
              style: face(phone ? 26 : 30, weight: FontWeight.w700),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (b.home && !wide)
            tool(
              LucideIcons.chartPie,
              'Storage & cleanup',
              storage,
              color: context.primary,
            ),
          if (b.canWrite)
            PopupMenuButton<String>(
              tooltip: 'New item',
              position: PopupMenuPosition.under,
              onSelected: (value) {
                if (value == 'import') {
                  importFiles();
                } else {
                  create(value == 'folder');
                }
              },
              itemBuilder: (_) => [
                option('folder', 'New folder', LucideIcons.folderPlus),
                option('file', 'New text file', LucideIcons.filePlus2),
                option('import', 'Import files', LucideIcons.fileUp),
              ],
              child: Container(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: [
                    BoxShadow(
                      color: accent.withValues(alpha: .19),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: phone ? 13 : 17,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.plus, color: Colors.white, size: 17),
                    const SizedBox(width: 8),
                    Text(
                      'New',
                      style: face(
                        14,
                        color: Colors.white,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Icon(
                      LucideIcons.chevronDown,
                      size: 14,
                      color: Colors.white,
                    ),
                  ],
                ),
              ),
            ),
          if (b.inBin && b.items.isNotEmpty && b.query.isEmpty)
            TextButton(
              onPressed: () => remove(b.items),
              child: const Text('Empty trash', style: TextStyle(color: danger)),
            ),
        ],
      ),
    );
  }

  Widget controls() => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      children: [
        Expanded(
          child: Text(
            '${amount(b.listing.total, 'item')}${b.partial ? ' so far' : ''}',
            style: face(13, color: context.muted),
          ),
        ),
        tool(
          LucideIcons.listChecks,
          'Select all',
          b.items.isEmpty ? null : b.selectAll,
          color: context.muted,
        ),
        PopupMenuButton<Order>(
          tooltip: 'Sort',
          onSelected: b.changeOrder,
          position: PopupMenuPosition.under,
          itemBuilder: (_) => [
            for (final order in Order.values)
              PopupMenuItem(
                value: order,
                child: Row(
                  children: [
                    Text(order.name),
                    const Spacer(),
                    if (order == b.sort)
                      Icon(
                        b.ascending
                            ? LucideIcons.arrowUp
                            : LucideIcons.arrowDown,
                        size: 15,
                      ),
                  ],
                ),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Icon(
                  b.ascending
                      ? LucideIcons.arrowUpNarrowWide
                      : LucideIcons.arrowDownWideNarrow,
                  size: 17,
                  color: context.muted,
                ),
                const SizedBox(width: 6),
                Text(
                  '${b.sort.name[0].toUpperCase()}${b.sort.name.substring(1)}',
                  style: face(13),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          decoration: BoxDecoration(
            color: context.side,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              for (final grid in [false, true])
                Tooltip(
                  message: grid ? "Grid" : "List",
                  child: Tap(
                    () => b.layout(grid),
                    Padding(
                      padding: const EdgeInsets.all(9),
                      child: Icon(
                        grid ? LucideIcons.layoutGrid : LucideIcons.list,
                        size: 17,
                        color: grid == b.grid ? context.primary : context.muted,
                      ),
                    ),
                    fill: grid == b.grid ? context.wash : null,
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget selectionBar() => Container(
    color: context.wash,
    padding: EdgeInsets.symmetric(horizontal: margin - 8, vertical: 5),
    child: Row(
      children: [
        tool(LucideIcons.x, 'Clear selection', b.clear),
        Expanded(
          child: Text(
            '${b.selected.length} selected',
            style: face(13, weight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (!phone)
          TextButton(onPressed: b.selectAll, child: const Text('Select all')),
        if (b.inBin)
          tool(LucideIcons.undo2, 'Restore', () => restore(b.picked))
        else ...[
          tool(LucideIcons.copy, 'Copy', () => copy(false)),
          tool(LucideIcons.scissors, 'Cut', () => copy(true)),
          if (b.picked.every((e) => !e.folder) &&
              MediaQuery.sizeOf(context).width >= 380)
            tool(LucideIcons.share2, 'Quick share', () => share(b.picked)),
          if (!phone)
            tool(LucideIcons.star, 'Toggle star', () => b.toggleStar(b.picked)),
        ],
        tool(
          LucideIcons.trash2,
          'Delete',
          () => remove(b.picked),
          color: danger,
        ),
        if (!b.inBin) menu(b.picked),
      ],
    ),
  );

  Widget pasteBar() => Container(
    color: context.wash,
    padding: EdgeInsets.symmetric(horizontal: margin - 6, vertical: 4),
    child: Row(
      children: [
        tool(LucideIcons.x, 'Cancel transfer', b.cancelClip),
        Expanded(
          child: Text(
            '${b.moving ? 'Move' : 'Copy'} ${amount(b.clipCount, 'item')}',
            style: face(13),
          ),
        ),
        TextButton.icon(
          onPressed: b.canWrite ? paste : () => go(Place.files),
          icon: const Icon(LucideIcons.clipboardPaste, size: 16),
          label: Text(
            b.canWrite
                ? (b.home ? 'Paste in All files' : 'Paste here')
                : 'Choose folder',
          ),
        ),
      ],
    ),
  );

  Widget contents() {
    final displayGrid = b.grid && !b.home;
    final closed = b.listing.refused.where(closedToApps).length;
    final refused = [
      for (final folder in b.listing.refused)
        if (!closedToApps(folder)) folder,
    ];
    final unavailable = b.listing.skipped - b.listing.refused.length;
    final scroll = CustomScrollView(
      key: ValueKey((b.current, b.query)),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: margin),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading(),
                if (b.home && ownFolder) accessCard(),
                if (b.home) ...[
                  categoriesRow(),
                  if (b.folders.isNotEmpty) ...[
                    section('Folders', Place.files),
                    folderStrip(),
                  ],
                  section('Recent files', Place.recent),
                ] else
                  controls(),
                if (b.error == null &&
                    b.items.isNotEmpty &&
                    !displayGrid &&
                    !smallBody)
                  tableHeader(),
                if (!b.loading &&
                    !b.partial &&
                    (b.error != null || b.items.isEmpty))
                  emptyState(),
              ],
            ),
          ),
        ),
        if (b.error == null)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: margin),
            sliver: displayGrid
                ? SliverGrid.builder(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 200,
                          mainAxisExtent: 155,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                        ),
                    itemCount: b.items.length,
                    itemBuilder: (_, index) => tile(b.items[index], false),
                  )
                : SliverList.builder(
                    itemCount: b.items.length,
                    itemBuilder: (_, index) => fileRow(b.items[index]),
                  ),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(margin, 14, margin, 30),
          sliver: SliverToBoxAdapter(
            child: Column(
              children: [
                if (b.partial)
                  Text(
                    'Still looking · ${amount(b.listing.scanned, 'item')} checked',
                    style: face(12, color: context.muted),
                  )
                else if (b.listing.more)
                  TextButton(
                    onPressed: b.more,
                    child: Text(
                      'Showing ${digits(b.items.length)} of ${digits(b.listing.total)} · Show more',
                    ),
                  ),
                if (refused.isNotEmpty)
                  TextButton(
                    onPressed: () => unlockOne(refused),
                    child: Text(
                      '${amount(refused.length, 'locked folder')} · Allow access',
                    ),
                  ),
                for (final note in [
                  if (closed > 0)
                    'Android keeps ${amount(closed, 'folder')} private to other apps',
                  if (unavailable > 0)
                    '${amount(unavailable, 'location')} unavailable',
                ])
                  Text(note, style: face(12, color: context.muted)),
              ],
            ),
          ),
        ),
      ],
    );
    return RefreshIndicator(onRefresh: b.refresh, child: scroll);
  }

  Widget folderStrip() => LayoutBuilder(
    builder: (context, c) {
      final count = c.maxWidth >= 910
          ? 5
          : c.maxWidth >= 680
          ? 4
          : c.maxWidth >= 490
          ? 3
          : 2;
      final gap = phone ? 10.0 : 16.0;
      return Row(
        children: [
          for (final file in b.folders.take(count)) ...[
            if (file != b.folders.first) SizedBox(width: gap),
            SizedBox(
              width: (c.maxWidth - gap * (count - 1)) / count,
              height: 115,
              child: tile(file, true),
            ),
          ],
        ],
      );
    },
  );

  Widget emptyState() {
    final emptyHome = b.home && b.error == null;
    final denied = b.denied;
    final closed = denied != null && closedToApps(denied);
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(vertical: 44, horizontal: 12),
      child: Column(
        children: [
          Icon(
            denied != null
                ? LucideIcons.folderLock
                : b.error != null
                ? LucideIcons.circleAlert
                : b.query.isNotEmpty
                ? LucideIcons.search
                : b.inBin
                ? LucideIcons.trash2
                : b.place == Place.starred
                ? LucideIcons.star
                : LucideIcons.folderOpen,
            color: context.primary,
            size: 36,
          ),
          const SizedBox(height: 16),
          Text(
            denied != null
                ? closed
                      ? 'Android lets no other app open this folder'
                      : 'Filemate isn’t allowed to open this folder'
                : b.error ??
                      (b.query.isNotEmpty
                          ? 'No matching files'
                          : b.inBin
                          ? 'Trash is empty'
                          : b.place == Place.starred
                          ? 'Star files and folders to find them here'
                          : emptyHome
                          ? 'No recent files'
                          : 'No items here yet'),
            textAlign: TextAlign.center,
            style: face(15, color: context.muted),
          ),
          if (b.canWrite && b.error == null)
            TextButton.icon(
              onPressed: importFiles,
              icon: const Icon(LucideIcons.fileUp, size: 16),
              label: const Text('Import files'),
            ),
          if (denied != null && !closed)
            Padding(
              padding: const EdgeInsets.only(top: 18, bottom: 6),
              child: FilledButton(
                onPressed: () => unlock(denied),
                child: const Text('Allow access'),
              ),
            ),
          if (b.error != null)
            TextButton(onPressed: b.refresh, child: const Text('Try again')),
        ],
      ),
    );
  }

  Widget tableHeader() {
    Widget label(String name, Order? order) => Tap(
      order == null || b.home ? null : () => b.changeOrder(order),
      Row(
        children: [
          Text(
            name,
            style: face(12.5, color: context.muted, weight: FontWeight.w600),
          ),
          if (!b.home && b.sort == order)
            Icon(
              b.ascending ? LucideIcons.arrowUp : LucideIcons.arrowDown,
              size: 14,
              color: context.muted,
            ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: context.side,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(flex: 5, child: label('Name', Order.name)),
          Expanded(flex: 3, child: label('Location', null)),
          SizedBox(
            width: 155,
            child: label(b.inBin ? 'Deleted' : 'Modified', Order.modified),
          ),
          SizedBox(width: 92, child: label('Size', Order.size)),
          const SizedBox(width: 62),
        ],
      ),
    );
  }

  Widget selectable(Item file, Widget child, {double radius = 11}) {
    final chosen = b.selected.contains(file.path);
    return Tap(
      () {
        final keys = HardwareKeyboard.instance;
        if (b.selected.isNotEmpty ||
            keys.isControlPressed ||
            keys.isMetaPressed) {
          b.select(file.path);
        } else {
          openItem(file);
        }
      },
      child,
      hold: () => b.select(file.path),
      secondary: (d) => contextMenu(file, d.globalPosition),
      fill: chosen ? context.wash : null,
      radius: radius,
    );
  }

  Widget selectButton(Item file) => tool(
    b.selected.contains(file.path)
        ? LucideIcons.circleCheck
        : LucideIcons.circle,
    'Select ${file.name}',
    () => b.select(file.path),
    color: context.primary,
    width: 32,
  );

  Widget tile(Item file, bool compact) {
    final selected = b.selected.contains(file.path);
    return Container(
      key: ValueKey('tile-${file.path}'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: selected ? context.primary : context.line,
          width: 1.2,
        ),
      ),
      child: selectable(
        file,
        Stack(
          children: [
            Positioned(right: 4, top: 4, child: menu([file])),
            if (b.selected.isNotEmpty)
              Positioned(top: 4, left: 4, child: selectButton(file))
            else if (b.stars.contains(file.path))
              const Positioned(
                left: 12,
                top: 12,
                child: Icon(
                  Icons.star_rounded,
                  color: Color(0xffffb735),
                  size: 17,
                ),
              ),
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      FileArt(
                        file,
                        tint: labelColor(file),
                        size: compact ? 48 : 56,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        labelName(file),
                        style: face(13.5, weight: FontWeight.w600),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (!compact) ...[
                        const SizedBox(height: 5),
                        Text(
                          file.folder ? 'Folder' : bytes(file.size),
                          style: face(12, color: context.muted),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        radius: 15,
      ),
    );
  }

  Widget fileRow(Item file) {
    final location = p.dirname(file.original ?? file.path);
    final starred = b.stars.contains(file.path);
    final info = face(13, color: context.muted);
    final path = location == b.root
        ? 'All files'
        : p.relative(location, from: b.root);
    final name = Row(
      children: [
        if (b.selected.isNotEmpty)
          selectButton(file)
        else
          FileArt(file, tint: labelColor(file), size: 36),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                labelName(file),
                style: face(13.7, weight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
              if (smallBody) ...[
                const SizedBox(height: 4),
                Text(
                  '${file.folder ? 'Folder' : bytes(file.size)}  ·  ${dateLabel(file.modified)}',
                  overflow: TextOverflow.ellipsis,
                  style: face(12, color: context.muted),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      child: selectable(
        file,
        Padding(
          padding: EdgeInsets.fromLTRB(
            smallBody ? 2 : 14,
            13,
            smallBody ? 0 : 12,
            13,
          ),
          child: Row(
            children: [
              Expanded(flex: 5, child: name),
              if (!smallBody) ...[
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Icon(LucideIcons.folder, size: 15, color: context.muted),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 14),
                          child: Text(
                            path,
                            overflow: TextOverflow.ellipsis,
                            style: info,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 155,
                  child: Text(dateLabel(file.modified), style: info),
                ),
                SizedBox(
                  width: 92,
                  child: Text(
                    file.folder ? '—' : bytes(file.size),
                    style: info,
                  ),
                ),
              ],
              if (!file.trashed && (!smallBody || starred))
                tool(
                  starred ? Icons.star_rounded : LucideIcons.star,
                  starred ? 'Unstar' : 'Star',
                  () => b.toggleStar([file]),
                  size: starred ? 20 : 16,
                  width: 30,
                  color: starred
                      ? const Color(0xffffb735)
                      : context.muted.withValues(alpha: .62),
                )
              else if (!smallBody)
                const SizedBox(width: 30),
              menu([file]),
            ],
          ),
        ),
      ),
    );
  }
}
