import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bootstrap/worker_output_decoder.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';

void main() {
  List<int> line(Object? value) => utf8.encode('${jsonEncode(value)}\n');

  group('WorkerOutputDecoder', () {
    test('parses one or more complete NDJSON responses', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final WorkerOutputBatch batch = decoder.add(<int>[
        ...line(<String, Object?>{
          'id': 1,
          'body': <String, Object?>{'ok': true},
        }),
        ...line(<String, Object?>{
          'id': 2,
          'body': <String, Object?>{'ok': false},
        }),
      ]);
      expect(batch.envelopes.map((BridgeEnvelope e) => e.id), <int>[1, 2]);
      expect(batch.envelopes.first.body['ok'], isTrue);
      expect(batch.rejections, isEmpty);
      expect(decoder.malformedLines, 0);
      expect(decoder.pendingBytes, 0);
    });

    test('keeps a partial line until the next chunk', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final List<int> bytes = line(<String, Object?>{
        'id': 7,
        'body': <String, Object?>{'value': 'abcdef'},
      });
      expect(decoder.add(bytes.sublist(0, 12)).isEmpty, isTrue);
      expect(decoder.pendingBytes, 12);
      final WorkerOutputBatch batch = decoder.add(bytes.sublist(12));
      expect(batch.envelopes.single.id, 7);
      expect(decoder.pendingBytes, 0);
    });

    test('preserves a multibyte UTF-8 character split across chunks', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final List<int> bytes = line(<String, Object?>{
        'id': 9,
        'body': <String, Object?>{'title': '音乐'},
      });
      final int cut = bytes.indexOf(0xe9); // “音”的首字节
      expect(cut, greaterThan(0));
      expect(decoder.add(bytes.sublist(0, cut + 1)).isEmpty, isTrue);
      final WorkerOutputBatch batch = decoder.add(bytes.sublist(cut + 1));
      expect(batch.envelopes.single.body['title'], '音乐');
    });

    test('ignores empty lines', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final WorkerOutputBatch batch = decoder.add(<int>[
        0x0a,
        0x0a,
        ...line(<String, Object?>{
          'id': 3,
          'body': <String, Object?>{},
        }),
      ]);
      expect(batch.envelopes.single.id, 3);
      expect(batch.rejections, isEmpty);
      expect(decoder.pendingBytes, 0);
    });

    test('rejects malformed lines without poisoning the next one', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final WorkerOutputBatch batch = decoder.add(<int>[
        ...utf8.encode('{not json}\n'),
        ...utf8.encode('[1,2,3]\n'),
        ...utf8.encode('{"id":"nope","body":{}}\n'),
        ...line(<String, Object?>{
          'id': 4,
          'body': <String, Object?>{},
        }),
      ]);
      expect(batch.rejections.length, 3);
      expect(batch.rejections.map((WorkerOutputRejection r) => r.reason), <WorkerOutputRejectionReason>[
        WorkerOutputRejectionReason.malformedJson,
        WorkerOutputRejectionReason.notEnvelope,
        WorkerOutputRejectionReason.notEnvelope,
      ]);
      expect(batch.envelopes.single.id, 4);
      expect(decoder.malformedLines, 3);
    });

    test('rejects invalid UTF-8 as a malformed line', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      final WorkerOutputBatch batch = decoder.add(<int>[0xff, 0x0a]);
      expect(batch.envelopes, isEmpty);
      expect(batch.rejections.single.reason, WorkerOutputRejectionReason.invalidUtf8);
      expect(batch.rejections.single.bytes, 1);
      expect(decoder.malformedLines, 1);
    });

    test('drops an oversized complete line but keeps subsequent lines', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      final String oversized = List<String>.filled(33, '1').join();
      final WorkerOutputBatch batch = decoder.add(<int>[
        ...utf8.encode('$oversized\n'),
        ...line(<String, Object?>{
          'id': 5,
          'body': <String, Object?>{},
        }),
      ]);
      expect(batch.rejections.single.reason, WorkerOutputRejectionReason.oversizedLine);
      expect(batch.rejections.single.bytes, 33);
      expect(batch.envelopes.single.id, 5);
      expect(decoder.oversizedLines, 1);
      expect(decoder.malformedLines, 0);
    });

    test('drops an oversized line split across chunks, then recovers', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      expect(decoder.add(utf8.encode('1234567890123456')).isEmpty, isTrue);
      expect(decoder.add(utf8.encode('78901234567890123456')).isEmpty, isTrue);
      final WorkerOutputBatch batch = decoder.add(<int>[
        0x0a,
        ...line(<String, Object?>{
          'id': 6,
          'body': <String, Object?>{},
        }),
      ]);
      expect(batch.rejections.single.reason, WorkerOutputRejectionReason.oversizedLine);
      expect(batch.rejections.single.bytes, 36);
      expect(batch.envelopes.single.id, 6);
      expect(decoder.pendingBytes, 0);
      expect(decoder.oversizedLines, 1);
    });

    test('flush parses a final line without a newline', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      decoder.add(utf8.encode('{"id":11,"body":{}}'));
      expect(decoder.pendingBytes, greaterThan(0));
      final WorkerOutputBatch batch = decoder.flush();
      expect(batch.envelopes.single.id, 11);
      expect(batch.rejections, isEmpty);
      expect(decoder.pendingBytes, 0);
    });

    test('flush reports an oversized tail instead of dropping it silently', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      final String oversized = List<String>.filled(40, '1').join();
      expect(decoder.add(utf8.encode(oversized)).isEmpty, isTrue);
      expect(decoder.pendingBytes, 0);
      final WorkerOutputBatch batch = decoder.flush();
      expect(batch.rejections.single.reason, WorkerOutputRejectionReason.oversizedLine);
      expect(batch.rejections.single.bytes, 40);
      expect(decoder.oversizedLines, 1);
      expect(decoder.flush().isEmpty, isTrue);
    });

    test('accumulates discarded bytes across chunks before the newline', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      final String oversized = List<String>.filled(40, '1').join();
      expect(decoder.add(utf8.encode(oversized)).isEmpty, isTrue);
      expect(decoder.add(utf8.encode('xxxx')).isEmpty, isTrue);
      expect(decoder.pendingBytes, 0);
      final WorkerOutputBatch batch = decoder.add(<int>[0x0a]);
      expect(batch.rejections.single.reason, WorkerOutputRejectionReason.oversizedLine);
      expect(batch.rejections.single.bytes, 44);
      expect(decoder.oversizedLines, 1);
    });

    test('accepts a line exactly at the byte limit but not one byte over', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      final WorkerOutputBatch exact = decoder.add(<int>[
        ...utf8.encode(List<String>.filled(32, '1').join()),
        0x0a,
      ]);
      expect(exact.rejections.single.reason, WorkerOutputRejectionReason.malformedJson);
      expect(exact.rejections.single.bytes, 32);
      expect(decoder.oversizedLines, 0);
      final WorkerOutputBatch over = decoder.add(<int>[
        ...utf8.encode(List<String>.filled(33, '1').join()),
        0x0a,
      ]);
      expect(over.rejections.single.reason, WorkerOutputRejectionReason.oversizedLine);
      expect(decoder.oversizedLines, 1);
    });

    test('reset clears a partial line but keeps counters', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder();
      decoder.add(utf8.encode('{"id":'));
      expect(decoder.pendingBytes, greaterThan(0));
      decoder.reset();
      expect(decoder.pendingBytes, 0);
      final WorkerOutputBatch batch = decoder.add(line(<String, Object?>{
        'id': 8,
        'body': <String, Object?>{},
      }));
      expect(batch.envelopes.single.id, 8);
    });

    test('reset exits oversized discard mode', () {
      final WorkerOutputDecoder decoder = WorkerOutputDecoder(maxLineBytes: 32);
      final String oversized = List<String>.filled(40, '1').join();
      decoder.add(utf8.encode(oversized));
      decoder.reset();
      final WorkerOutputBatch batch = decoder.add(line(<String, Object?>{
        'id': 10,
        'body': <String, Object?>{},
      }));
      expect(batch.envelopes.single.id, 10);
      expect(decoder.oversizedLines, 0);
    });

    test('rejects a non-positive line limit', () {
      expect(() => WorkerOutputDecoder(maxLineBytes: 0), throwsArgumentError);
    });
  });
}