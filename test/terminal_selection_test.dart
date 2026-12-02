import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/terminal_selection.dart';
import 'package:xterm2/xterm.dart';

void main() {
  test('extractNormalizedTerminalSelection joins unmarked full-width wraps',
      () {
    const first = 'vllm serve --enable-chunked-pre';
    const next = 'fill --max-model-len 1';
    final terminal = Terminal(maxLines: 50);
    terminal.resize(first.length, 10);
    terminal.write('$first\r\n$next');

    final text = extractNormalizedTerminalSelection(
      terminal.buffer,
      BufferRangeLine(
        CellOffset(0, 0),
        CellOffset(first.length, 1),
      ),
    );
    expect(text, 'vllm serve --enable-chunked-prefill --max-model-len 1');
  });

  test(
      'extractNormalizedTerminalSelection preserves hard line breaks on short or padded rows',
      () {
    final terminal = Terminal(maxLines: 50);
    terminal.resize(13, 10);
    terminal.write('echo one     \r\necho two');

    final text = extractNormalizedTerminalSelection(
      terminal.buffer,
      BufferRangeLine(
        CellOffset(0, 0),
        CellOffset(13, 1),
      ),
    );
    expect(text, 'echo one\necho two');
  });

  test(
      'extractNormalizedTerminalSelection handles full-width rows ending in wide CJK char',
      () {
    final terminal = Terminal(maxLines: 50);
    terminal.resize(4, 10);
    terminal.write('ab中\r\ncd');

    final text = extractNormalizedTerminalSelection(
      terminal.buffer,
      BufferRangeLine(
        CellOffset(0, 0),
        CellOffset(4, 1),
      ),
    );
    expect(text, 'ab中cd');
  });
}
