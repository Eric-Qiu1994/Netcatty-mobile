import 'package:xterm2/xterm.dart';

/// Returns true when [line] fills the entire terminal width [cols] with
/// non-whitespace content, indicating an unmarked visual soft wrap.
bool isFullWidthTerminalRow(BufferLine? line, int cols) {
  if (line == null || cols <= 0) return false;
  if (line.getTrimmedLength(cols) != cols) return false;
  final fullText = line.getText(0, cols);
  return RegExp(r'\S$').hasMatch(fullText);
}

/// Extracts [range] from [buffer], joining both xterm-marked soft wraps
/// (`line.isWrapped`) and unmarked full-width visual wraps (#4609) while
/// preserving hard line breaks after short or whitespace-padded rows.
String extractNormalizedTerminalSelection(
  Buffer buffer,
  BufferRange range,
) {
  final normalized = range.normalized;
  final isBlock = normalized is BufferRangeBlock;
  final chunks = <String>[];

  for (final segment in normalized.toSegments()) {
    if (segment.line < 0 || segment.line >= buffer.height) {
      continue;
    }
    final line = buffer.lines[segment.line];
    final isFirstLine = segment.line == normalized.begin.y || segment.line == 0;
    final prevLine = segment.line > 0 ? buffer.lines[segment.line - 1] : null;
    final joinWrapped = !isBlock &&
        (line.isWrapped || isFullWidthTerminalRow(prevLine, buffer.viewWidth));

    if (!isFirstLine && !joinWrapped) {
      _trimTrailingSpaces(chunks);
      chunks.add('\n');
    }
    chunks.add(line.getText(segment.start, segment.end));
  }

  _trimTrailingSpaces(chunks);
  return chunks.join();
}

void _trimTrailingSpaces(List<String> chunks) {
  while (chunks.isNotEmpty) {
    final chunk = chunks.last;
    var end = chunk.length;
    while (end > 0) {
      final unit = chunk.codeUnitAt(end - 1);
      if (unit != 0x20 && unit != 0x09) break;
      end--;
    }
    if (end == chunk.length) return;
    if (end > 0) {
      chunks[chunks.length - 1] = chunk.substring(0, end);
      return;
    }
    chunks.removeLast();
  }
}
