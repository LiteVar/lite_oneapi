import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

void main() {
  late String packageConfig;
  late String fixture;
  late Directory workingDirectory;

  setUpAll(() async {
    packageConfig = (await Isolate.packageConfig)!.toFilePath();
    fixture = (await Isolate.resolvePackageUri(
      Uri.parse('package:lite_oneapi/lite_oneapi.dart'),
    ))!.resolve('../test/fixtures/deepseek_embedded.dart').toFilePath();
    workingDirectory = await Directory.systemTemp.createTemp(
      'lite-oneapi-embedded-',
    );
    addTearDown(() => workingDirectory.delete(recursive: true));
  });

  for (final streaming in [false, true]) {
    final mode = streaming ? 'stream' : 'json';
    for (final (scenario, reason, finish) in const [
      ('empty', 'empty_block', 'stop'),
      ('length', 'truncated', 'length'),
      ('complete', null, 'tool_calls'),
    ]) {
      test('$mode $scenario in a working directory without CLI config', () async {
        // A fresh VM prevents another test from warming the logger or config.
        final result = await Process.run(
          Platform.resolvedExecutable,
          ['--packages=$packageConfig', fixture, mode, scenario],
          workingDirectory: workingDirectory.path,
          stdoutEncoding: utf8,
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final report =
            jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(report['status'], streaming || reason == null ? 200 : 502);

        final body = report['body'] as String;
        expect(body, isNot(contains('｜DSML｜')));
        final List<dynamic> frames;
        if (streaming) {
          final data = const LineSplitter()
              .convert(body)
              .where((line) => line.startsWith('data: '))
              .map((line) => line.substring(6))
              .toList();
          expect(data.removeLast(), '[DONE]');
          frames = data.map(jsonDecode).toList();
        } else {
          frames = [jsonDecode(body)];
        }

        final choices = frames.expand(
          (frame) => frame['choices'] as List? ?? [],
        );
        final toolCalls = choices.expand((choice) {
          final message = choice[streaming ? 'delta' : 'message'] as Map;
          return message['tool_calls'] as List? ?? [];
        });
        final errors = frames
            .map((frame) => frame['error'])
            .whereType<Map<String, dynamic>>();
        final finishes = choices
            .map((choice) => choice['finish_reason'])
            .nonNulls;

        if (reason == null) {
          expect(errors, isEmpty);
          expect(finishes, [finish]);
          final call = toolCalls.single;
          expect(call['type'], 'function');
          expect(call['function']['name'], 'save');
          expect(jsonDecode(call['function']['arguments']), {'value': '完成'});
          expect(report['diagnostics'], isEmpty);
          return;
        }

        expect(toolCalls, isEmpty);
        expect(errors.single['code'], 'deepseek_dsml_format_error');
        expect(finishes, [if (!streaming || finish == 'length') finish]);
        expect(report['diagnostics'], [
          '[ADAPTER] DeepSeek response format - category=$reason, choices=1, finish=$finish',
        ]);
      });
    }
  }
}
