import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path/path.dart' as p;

import 'browser.dart';
import 'library.dart';

const accent = Color(0xff5755e7);
const lavender = Color(0xff9861f5);
const ocean = Color(0xff3887f8);
const coral = Color(0xfff87951);
const jade = Color(0xff1eb597);
const danger = Color(0xffe24f5b);
const categories = [Place.images, Place.documents, Place.videos, Place.audio];
const colors = [lavender, ocean, coral, jade];

extension Palette on BuildContext {
  bool get night => Theme.of(this).brightness == Brightness.dark;
  Color get page => night ? const Color(0xff181a25) : Colors.white;
  Color get side => night ? const Color(0xff1e202e) : const Color(0xfff7f8fc);
  Color get ink => night ? const Color(0xfff6f6ff) : const Color(0xff202338);
  Color get muted => night ? const Color(0xffa9afc8) : const Color(0xff71798f);
  Color get line => night ? const Color(0xff303444) : const Color(0xffe9ebf3);
  Color get primary => Theme.of(this).colorScheme.primary;
  Color get wash =>
      Color.alphaBlend(primary.withValues(alpha: night ? .17 : .11), page);
}

TextStyle face(
  double size, {
  Color? color,
  FontWeight weight = FontWeight.w500,
  double? spacing,
}) => TextStyle(
  fontSize: size,
  fontWeight: weight,
  color: color,
  letterSpacing: spacing ?? (size >= 20 ? -.85 : -.2),
  height: 1.3,
);

String digits(int count) =>
    '$count'.replaceAll(RegExp(r'\B(?=(\d{3})+$)'), ',');
String amount(int count, [String noun = 'file']) =>
    '${digits(count)} $noun${count == 1 ? '' : 's'}';
String bytes(int n) {
  var number = n.toDouble();
  var i = 0;
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  while (number >= 1024 && i < units.length - 1) {
    number /= 1024;
    i++;
  }
  return '${number.toStringAsFixed(number < 10 && i > 0 ? 1 : 0)} ${units[i]}';
}

String dateLabel(DateTime stamp) {
  final today = DateUtils.dateOnly(DateTime.now());
  final day = DateUtils.dateOnly(stamp);
  final time =
      '${stamp.hour.toString().padLeft(2, '0')}:${stamp.minute.toString().padLeft(2, '0')}';
  if (day == today) return 'Today, $time';
  if (day == DateTime(today.year, today.month, today.day - 1)) {
    return 'Yesterday, $time';
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[stamp.month - 1]} ${day.day}, ${day.year}';
}

class Tap extends StatelessWidget {
  final VoidCallback? action;
  final Widget child;
  final Color? fill;
  final double radius;
  final VoidCallback? hold;
  final ValueChanged<TapDownDetails>? secondary;
  const Tap(
    this.action,
    this.child, {
    this.fill,
    this.radius = 10,
    this.hold,
    this.secondary,
    super.key,
  });
  @override
  Widget build(BuildContext context) => Material(
    color: fill ?? Colors.transparent,
    borderRadius: BorderRadius.circular(radius),
    child: InkWell(
      onTap: action,
      onLongPress: hold,
      onSecondaryTapDown: secondary,
      hoverColor: context.primary.withValues(alpha: .06),
      borderRadius: BorderRadius.circular(radius),
      child: child,
    ),
  );
}

Widget tool(
  IconData icon,
  String label,
  VoidCallback? action, {
  Color? color,
  double size = 18,
  double width = 38,
}) => SizedBox.square(
  dimension: width,
  child: IconButton(
    onPressed: action,
    tooltip: label,
    iconSize: size,
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    ),
    icon: Icon(icon, color: action == null ? null : color),
  ),
);

class FolderArt extends StatelessWidget {
  final Color color;
  final double width;
  final bool logo;
  const FolderArt({
    this.width = 46,
    this.color = ocean,
    this.logo = false,
    super.key,
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: width * .85,
    child: CustomPaint(painter: _FolderPainter(color, logo)),
  );
}

class _FolderPainter extends CustomPainter {
  final Color color;
  final bool logo;
  _FolderPainter(this.color, this.logo);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100);
    final back = Path()
      ..moveTo(2, 68)
      ..lineTo(2, 15)
      ..quadraticBezierTo(2, 3, 14, 3)
      ..lineTo(37, 3)
      ..cubicTo(46, 3, 46, 16, 56, 16)
      ..lineTo(83, 16)
      ..quadraticBezierTo(95, 16, 95, 27)
      ..lineTo(95, 69)
      ..quadraticBezierTo(95, 81, 83, 81)
      ..lineTo(15, 81)
      ..quadraticBezierTo(2, 81, 2, 68);
    final shade = Color.lerp(color, Colors.black, .18)!;
    canvas.drawPath(back, Paint()..color = shade);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(10, 23, 78, 45),
        const Radius.circular(6),
      ),
      Paint()..color = Colors.white.withValues(alpha: .9),
    );
    final front = Path()
      ..moveTo(4, 69)
      ..lineTo(9, 42)
      ..quadraticBezierTo(11, 32, 21, 32)
      ..lineTo(90, 32)
      ..quadraticBezierTo(101, 32, 99, 44)
      ..lineTo(94, 71)
      ..quadraticBezierTo(92, 82, 80, 82)
      ..lineTo(15, 82)
      ..quadraticBezierTo(2, 82, 4, 69);
    canvas.drawPath(
      front,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(color, Colors.white, .31)!, color],
        ).createShader(const Rect.fromLTWH(0, 32, 100, 50)),
    );
    if (logo) {
      final check = Path()
        ..moveTo(37, 56)
        ..lineTo(46, 65)
        ..lineTo(65, 48);
      canvas.drawPath(
        check,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 7,
      );
    }
  }

  @override
  bool shouldRepaint(_FolderPainter old) =>
      old.color != color || old.logo != logo;
}

class CategoryCard extends StatelessWidget {
  final Place place;
  final Tally files;
  final VoidCallback open;
  const CategoryCard(this.place, this.files, this.open, {super.key});
  @override
  Widget build(BuildContext context) {
    final i = categories.indexOf(place);
    final color = colors[i];
    final size = bytes(files.bytes);
    final bg = Color.alphaBlend(
      color.withValues(alpha: context.night ? .16 : .095),
      context.page,
    );
    final fg = Color.lerp(color, context.ink, context.night ? .3 : .34)!;
    return Tap(
      open,
      LayoutBuilder(
        builder: (context, c) {
          final compact = c.maxWidth < 190;
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 18,
              vertical: 14,
            ),
            child: Row(
              children: [
                _TileArt(i, compact ? 38 : 51),
                SizedBox(width: compact ? 10 : 16),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          place.title,
                          style: face(
                            compact ? 14 : 16,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          compact ? size : '${amount(files.files)} · $size',
                          style: face(12.5, color: fg),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
      fill: bg,
      radius: 16,
    );
  }
}

class _TileArt extends StatelessWidget {
  final int index;
  final double size;
  const _TileArt(this.index, this.size);
  @override
  Widget build(BuildContext context) {
    final color = colors[index];
    final light = Color.lerp(color, Colors.white, .32)!;
    final deep = Color.lerp(color, Colors.black, .09)!;
    final symbol = [
      LucideIcons.image,
      LucideIcons.fileText,
      LucideIcons.video,
      LucideIcons.music2,
    ][index];
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          Transform.translate(
            offset: Offset(size * .08, -size * .09),
            child: Transform.rotate(
              angle: .18,
              child: Container(
                width: size * .8,
                height: size * .86,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .4),
                  borderRadius: BorderRadius.circular(size * .21),
                ),
              ),
            ),
          ),
          Transform.rotate(
            angle: -.105,
            child: Container(
              width: size * .88,
              height: size * .9,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(size * .22),
                border: Border.all(color: Colors.white.withValues(alpha: .58)),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [light, color, deep],
                ),
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: .26),
                    blurRadius: 10,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Icon(symbol, color: Colors.white, size: size * .51),
            ),
          ),
        ],
      ),
    );
  }
}

class FileArt extends StatelessWidget {
  final Item file;
  final double size;
  final bool thumbnail;
  final Color? tint;
  const FileArt(
    this.file, {
    this.tint,
    this.size = 38,
    this.thumbnail = true,
    super.key,
  });
  @override
  Widget build(BuildContext context) {
    if (file.folder) {
      return FolderArt(width: size, color: tint ?? folderColor(file.name));
    }
    final (color, icon) = switch (file.kind) {
      Kind.pdf => (danger, LucideIcons.fileText),
      Kind.document => (ocean, LucideIcons.fileText),
      Kind.image => (lavender, LucideIcons.image),
      Kind.video => (coral, LucideIcons.video),
      Kind.audio => (jade, LucideIcons.music2),
      Kind.sheet => (jade, LucideIcons.fileSpreadsheet),
      Kind.archive => (const Color(0xffe59a25), LucideIcons.fileArchive),
      _ => (context.muted, LucideIcons.file),
    };
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(size * .24),
      ),
      child: Icon(icon, color: color, size: size * .56),
    );
    if (!thumbnail ||
        file.kind != Kind.image ||
        file.trashed ||
        file.size > 32 * 1024 * 1024) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .21),
      child: Image.file(
        File(file.path),
        key: ValueKey((file.path, file.modified)),
        fit: BoxFit.cover,
        width: size,
        height: size,
        cacheWidth: (size * 2).ceil(),
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

Color folderColor(String name) {
  final key = p.basename(name).toLowerCase();
  return switch (key) {
    'documents' => ocean,
    'downloads' || 'download' => jade,
    'pictures' || 'photos' || 'dcim' => lavender,
    'music' => const Color(0xfff9ad36),
    'videos' || 'movies' => coral,
    _ => [
      ocean,
      jade,
      lavender,
      const Color(0xfff9ad36),
      coral,
    ][key.codeUnits.fold<int>(0, (n, i) => n + i) % 5],
  };
}

class TransferCard extends StatelessWidget {
  final TransferProgress job;
  const TransferCard(this.job, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: job,
    builder: (context, _) => Container(
      margin: const EdgeInsets.all(18),
      padding: const EdgeInsets.all(22),
      constraints: const BoxConstraints(maxWidth: 410),
      decoration: BoxDecoration(
        color: context.page,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                job.move ? LucideIcons.scissors : LucideIcons.copy,
                color: context.primary,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  job.stopping
                      ? 'Stopping…'
                      : '${job.move ? "Moving" : "Copying"} ${amount(job.total, "item")}',
                  style: face(16, weight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            job.name,
            style: face(13, color: context.muted),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: job.done == 0 ? null : job.done / job.total,
            borderRadius: BorderRadius.circular(5),
            minHeight: 6,
            color: context.primary,
            backgroundColor: context.wash,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${job.done} of ${job.total}${job.bytes > 0 ? " · ${bytes(job.bytes)}" : ""}',
                  style: face(12, color: context.muted),
                ),
              ),
              TextButton(
                onPressed: job.stopping ? null : () => job.pause(!job.paused),
                child: Text(job.paused ? 'Resume' : 'Pause'),
              ),
              TextButton(
                onPressed: job.stopping ? null : job.stop,
                child: const Text('Stop'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
