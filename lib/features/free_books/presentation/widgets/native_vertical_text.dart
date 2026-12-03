import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Displays Japanese text in right-to-left, top-to-bottom columns using
/// Flutter text widgets. It does not load or embed the source website.
class NativeVerticalText extends StatelessWidget {
  const NativeVerticalText({
    super.key,
    required this.text,
    required this.fontSize,
    required this.style,
  });

  final String text;
  final double fontSize;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cellHeight = fontSize * 1.55;
          final cellsPerColumn = math.max(
            1,
            (constraints.maxHeight / cellHeight).floor(),
          );
          final columns = _makeColumns(text, cellsPerColumn);
          final columnWidth = fontSize * 1.65;

          return ListView.builder(
            scrollDirection: Axis.horizontal,
            reverse: true,
            itemCount: columns.length,
            itemBuilder: (context, index) {
              final column = columns[index];
              if (column.isEmpty) {
                return SizedBox(width: columnWidth * 0.55);
              }
              return SizedBox(
                width: columnWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final glyph in column)
                      SizedBox(
                        width: columnWidth,
                        height: cellHeight,
                        child: Text(
                          _verticalGlyph(glyph),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          style: style.copyWith(
                            fontSize: fontSize,
                            height: 1,
                            fontFeatures: const [
                              FontFeature.enable('vert'),
                              FontFeature.enable('vrt2'),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  static List<List<String>> _makeColumns(String text, int cellsPerColumn) {
    final columns = <List<String>>[];
    final paragraphs = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split(RegExp(r'\n{2,}'));

    for (
      var paragraphIndex = 0;
      paragraphIndex < paragraphs.length;
      paragraphIndex++
    ) {
      final paragraph = paragraphs[paragraphIndex];
      final normalized = paragraph.replaceAll('\n', '　');
      final glyphs = normalized.characters;
      if (glyphs.isEmpty) continue;
      var column = <String>[];
      for (final glyph in glyphs) {
        if (column.length == cellsPerColumn) {
          columns.add(column);
          column = <String>[];
        }
        column.add(glyph);
      }
      if (column.isNotEmpty) columns.add(column);
      if (paragraphIndex + 1 < paragraphs.length) columns.add(const []);
    }
    return columns;
  }

  static String _verticalGlyph(String glyph) => switch (glyph) {
    '、' => '︑',
    '。' => '︒',
    '「' => '﹁',
    '」' => '﹂',
    '『' => '﹃',
    '』' => '﹄',
    '（' => '︵',
    '）' => '︶',
    '【' => '︻',
    '】' => '︼',
    '…' => '︙',
    '―' => '︱',
    _ => glyph,
  };
}
