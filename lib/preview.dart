import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:xml/xml.dart';

import 'library.dart';

bool hasPreview(Item file) =>
    [Kind.pdf, Kind.video, Kind.audio].contains(file.kind) ||
    {
      '.docx',
      '.odt',
      '.pptx',
      '.xlsx',
      '.ods',
      '.odp',
    }.contains(p.extension(file.name).toLowerCase());

String documentText(String path) {
  final input = InputFileStream(path);
  try {
    final zip = ZipDecoder().decodeStream(input);
    var remaining = 8 * 1024 * 1024;
    final text = StringBuffer();
    final strings = <String>[];
    final entries =
        zip
            .where(
              (e) => RegExp(
                r'^(word/document|content|ppt/slides/slide\d+|xl/(sharedStrings|worksheets/sheet\d+))\.xml$',
              ).hasMatch(e.name),
            )
            .toList()
          ..sort(
            (a, b) => a.name.length.compareTo(b.name.length) == 0
                ? a.name.compareTo(b.name)
                : a.name.length.compareTo(b.name.length),
          );
    for (final part in entries) {
      remaining -= part.size;
      if (remaining < 0 || part.size < 0) {
        throw const Problem('Document too large for a text preview.');
      }
      final xml = XmlDocument.parse(utf8.decode(part.content));
      for (final node in xml.descendants.whereType<XmlElement>()) {
        switch (node.name.local) {
          case 'si':
            strings.add(node.innerText);
          case 'p' || 'h':
            text.writeln(node.innerText);
          case 'row':
            text.writeln(
              node.childElements
                  .map((c) {
                    final value = c.innerText;
                    final index = int.tryParse(value);
                    return c.getAttribute('t') == 's' &&
                            index != null &&
                            index >= 0 &&
                            index < strings.length
                        ? strings[index]
                        : value;
                  })
                  .join('\t'),
            );
        }
        if (text.length > maxText) {
          return '${text.toString().substring(0, maxText)}\n…';
        }
      }
    }
    if (text.isEmpty) throw const Problem('No readable text.');
    return text.toString();
  } finally {
    input.closeSync();
  }
}

Future<String> _read(String path) => Isolate.run(() => documentText(path));

class Preview extends StatefulWidget {
  final Item file;
  const Preview(this.file, {super.key});
  @override
  State<Preview> createState() => _PreviewState();
}

class _PreviewState extends State<Preview> {
  Player? player;
  late final Widget viewer;
  @override
  void initState() {
    super.initState();
    final file = widget.file;
    switch (file.kind) {
      case Kind.audio || Kind.video:
        MediaKit.ensureInitialized();
        final media = player = Player();
        viewer = Video(
          controller: VideoController(media),
          controls: AdaptiveVideoControls,
        );
        media.open(Media(File(file.path).uri.toString()));
      case Kind.pdf:
        viewer = PdfViewer.file(file.path);
      default:
        viewer = FutureBuilder<String>(
          future: _read(file.path),
          builder: (_, snapshot) {
            if (snapshot.hasError) {
              return const Center(
                child: Text('Preview unavailable. Try Open externally.'),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: SelectableText(snapshot.requireData),
            );
          },
        );
    }
  }

  @override
  void dispose() {
    player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.file.name)),
    body: SafeArea(child: viewer),
  );
}
