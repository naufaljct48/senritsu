// Runs the real engine, so it is skipped where the system has none (Windows,
// Linux). It runs on a Mac as it is. Elsewhere, name a JavaScriptCore library:
//   SENRITSU_JSC=<path> flutter test test/javascript_core_test.dart
// Add SENRITSU_PLAYER_JS=<path to a YouTube base.js> to try the solver as well.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:senritsu/data/services/javascript_core.dart';
import 'package:senritsu/data/services/player_script.dart';

void main() {
  final library = Platform.environment['SENRITSU_JSC'];
  final playerJs = Platform.environment['SENRITSU_PLAYER_JS'];
  final noEngine = library == null && !JavaScriptCore.isAvailable
      ? 'no JavaScriptCore on this system'
      : null;

  test('text goes in and out unchanged', () {
    final engine = JavaScriptCore.open(libraryPath: library);
    addTearDown(engine.close);
    const odd = 'ü漢字😀 "\\\n\u2028\u2029\u0000 </script> `\${1}`';
    final text = '$odd${'a' * 1000000}';
    engine.setString('text', text);
    engine.run('globalThis.length = String(text.length);');
    expect(engine.readString('length'), '${text.length}');
    expect(engine.readString('text'), text);
  }, skip: noEngine);

  test('an exception is reported and the engine stays usable', () {
    final engine = JavaScriptCore.open(libraryPath: library);
    addTearDown(engine.close);
    expect(
      () => engine.run('missing()'),
      throwsA(isA<JavaScriptCoreException>()
          .having((e) => e.message, 'message', contains('missing'))),
    );
    expect(() => engine.run('not javascript'), throwsA(isA<JavaScriptCoreException>()));
    expect(() => engine.readString('nothing'), throwsA(isA<JavaScriptCoreException>()));
    engine.run('globalThis.answer = String(6 * 7);');
    expect(engine.readString('answer'), '42');
  }, skip: noEngine);

  test('many values survive the garbage collector', () {
    final engine = JavaScriptCore.open(libraryPath: library);
    addTearDown(engine.close);
    for (var i = 0; i < 200; i++) {
      engine.setString('text', '${'abc$i' * 20000}#$i');
      engine.run('var junk = []; for (var k = 0; k < 5000; k++) junk.push({k: k, s: "x" + k});'
          'globalThis.out = JSON.stringify({end: text.slice(-4), count: junk.length});');
      final end = 'abc$i#$i';
      expect(engine.readString('out'), '{"end":"${end.substring(end.length - 4)}","count":5000}');
    }
  }, skip: noEngine);

  test('the solver understands a real player script', () async {
    final dir = await Directory.systemTemp.createTemp('senritsu_solver');
    addTearDown(() => dir.delete(recursive: true));
    final solver = JavaScriptCoreSolver(
      loadAsset: (path) => File(path).readAsString(),
      libraryPath: library,
    );
    final prepared = File('${dir.path}/prepared.js');
    expect(
      await solver.prepare(player: File(playerJs!), prepared: prepared),
      greaterThan(10000),
    );
    const n = 'ZdZIqFPQK-Ty8wId';
    final answer = await solver.solve(prepared, n: n, signature: 'gN7a-hudCuAuPH6fByOk1_GNXN0yNMHShjZXS2V');
    expect(answer.n, allOf(isNotNull, isNotEmpty, isNot(n)));
    expect(answer.signature, allOf(isNotNull, isNotEmpty));
  }, skip: noEngine ?? (playerJs == null ? 'SENRITSU_PLAYER_JS is not set' : null));
}
