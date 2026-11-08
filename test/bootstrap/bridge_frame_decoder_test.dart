import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bootstrap/bridge_frame_decoder.dart';

/// 运行时写回环 socket 的一帧：JSON.stringify(message) + '\n'
/// （MusicBridge/ios-runtime.cjs:13）。
List<int> frameOf(Map<String, Object?> message) =>
    utf8.encode('${jsonEncode(message)}\n');

/// 与 Buffer#toString('base64') 等价（ios-runtime.cjs:58/63）。
String base64Of(String text) => base64Encode(utf8.encode(text));

void main() {
  test('首帧不是 {token} 握手就终止分帧器，之后再用即编程错误', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    final frames = decoder.add(
      frameOf(<String, Object?>{'type': 'started', 'session': 's1'}),
    );

    // Qt 侧对应「第一条消息不是令牌就 abort」（BridgeProcessAndroid.cpp:81–86）。
    expect(frames, hasLength(1));
    final rejected = frames.single as BridgeFrameRejected;
    expect(rejected.terminal, isTrue);
    expect(decoder.isTerminated, isTrue);
    expect(decoder.terminalReason, isNotNull);
    expect(decoder.pendingBytes, 0);
    expect(() => decoder.add(const <int>[]), throwsStateError);
  });

  test('握手 + started + output 在同一批字节里按顺序解出', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{'token': 'tok'}),
      ...frameOf(<String, Object?>{'type': 'started', 'session': 's1'}),
      ...frameOf(<String, Object?>{
        'type': 'output',
        'session': 's1',
        'data': base64Of('{"id":1}\n'),
      }),
    ]);

    expect(frames, hasLength(3));
    expect((frames[0] as BridgeHandshakeFrame).token, 'tok');
    expect((frames[1] as BridgeStartedFrame).session, 's1');
    // output 的字节不再按行切分：解码器交付 worker 的原始 stdout 字节。
    final output = frames[2] as BridgeOutputFrame;
    expect(utf8.decode(output.bytes), '{"id":1}\n');
    expect(decoder.handshakeComplete, isTrue);
    expect(decoder.pendingBytes, 0);
  });

  test('一帧被任意字节边界切开（含多字节 UTF-8）也能拼回', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final bytes = frameOf(<String, Object?>{
      'type': 'error',
      'session': 's1',
      'detail': '崩溃：栈',
    });

    final frames = <BridgeRuntimeFrame>[];
    for (final int byte in bytes) {
      // 每次只喂 1 字节：多字节 UTF-8 序列必然跨读取，切分只能发生在 0x0a 上。
      frames.addAll(decoder.add(<int>[byte]));
    }

    expect(frames, hasLength(1));
    expect((frames.single as BridgeErrorFrame).detail, '崩溃：栈');
    expect(decoder.pendingBytes, 0);
  });

  test('旧会话的会话域帧被丢弃并计数，stderr 不受会话过滤', () {
    final decoder = BridgeFrameDecoder(session: 'new');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{
        'type': 'output',
        'session': 'old',
        'data': base64Of('stale'),
      }),
      // stderr 在会话过滤之前处理（BridgeProcessAndroid.cpp:248–253）：旧 Worker
      // 崩溃的最后一行只能靠它留下，所以即使 session 已过期也必须交付。
      ...frameOf(<String, Object?>{
        'type': 'stderr',
        'session': 'old',
        'data': base64Of('boom'),
      }),
      ...frameOf(<String, Object?>{
        'type': 'finished',
        'session': 'old',
        'exitCode': 3,
      }),
    ]);

    expect(frames, hasLength(1));
    final stderr = frames.single as BridgeStderrFrame;
    expect(utf8.decode(stderr.bytes), 'boom');
    expect(stderr.session, 'old');
    expect(decoder.droppedStaleFrames, 2);
  });

  test('会话未建立（session 为空）时会话域帧被丢弃，system-trust 例外', () {
    final decoder = BridgeFrameDecoder(session: '');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{'type': 'started', 'session': 's1'}),
      ...frameOf(<String, Object?>{
        'type': 'system-trust',
        'session': 's1',
        'id': '1',
      }),
    ]);

    // system-trust 不参与会话过滤：iOS 宿主在会话逻辑之前单独处理它且不比较 session
    // （BridgeProcessIOS.cpp:70–77），丢弃等于让一次信任评估静默消失。
    expect(frames, hasLength(1));
    expect((frames.single as BridgeSystemTrustFrame).session, 's1');
    expect(decoder.droppedStaleFrames, 1);
  });

  test('finished 允许缺 exitCode（被信号杀死），非整数只丢这一帧', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{'type': 'finished', 'session': 's1'}),
      ...frameOf(<String, Object?>{
        'type': 'finished',
        'session': 's1',
        'exitCode': '9',
      }),
    ]);

    expect((frames[0] as BridgeFinishedFrame).exitCode, isNull);
    final rejected = frames[1] as BridgeFrameRejected;
    expect(rejected.terminal, isFalse);
    expect(rejected.type, 'finished');
  });

  test('error 缺 detail 时给空串，detail 非字符串只丢这一帧', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{'type': 'error', 'session': 's1'}),
      ...frameOf(<String, Object?>{
        'type': 'error',
        'session': 's1',
        'detail': <String, Object?>{'stack': 'x'},
      }),
    ]);

    expect((frames[0] as BridgeErrorFrame).detail, '');
    expect((frames[1] as BridgeFrameRejected).type, 'error');
  });

  test('坏帧只丢一帧，后续帧照常解出（不终止）', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{
        'type': 'output',
        'session': 's1',
        'data': '不是base64',
      }),
      ...utf8.encode('{oops}\n'),
      ...utf8.encode('[1,2]\n'),
      ...frameOf(<String, Object?>{'session': 's1'}),
      ...frameOf(<String, Object?>{
        'type': 'output',
        'session': 's1',
        'data': base64Of('ok'),
      }),
    ]);

    final rejected = frames.whereType<BridgeFrameRejected>().toList();
    expect(
      rejected.map((BridgeFrameRejected f) => f.type).toList(),
      <String?>['output', null, null, null],
    );
    expect(rejected.every((BridgeFrameRejected f) => !f.terminal), isTrue);
    expect(decoder.isTerminated, isFalse);
    expect(utf8.decode((frames.last as BridgeOutputFrame).bytes), 'ok');
  });

  test('旧会话的帧在 base64 解码之前就被丢弃', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{
        'type': 'output',
        'session': 'old',
        'data': '不是base64',
      }),
    ]);

    // 若先解码再过滤，这里会冒出一个「帧不是合法 base64」的拒绝帧；丢弃在前则什么都不交付。
    expect(frames, isEmpty);
    expect(decoder.droppedStaleFrames, 1);
    expect(decoder.isTerminated, isFalse);
  });

  test('单帧上限：恰好等于上限放行，超一字节即终止；未结束帧同样计界', () {
    // 上限按「单帧字节数（不含分隔符）」计，与 Qt 的 48 MiB abort 同向不同口径。
    // 边界帧本身必须是**能解出来的**帧，否则「放行」只证明非法 JSON 被拒，证明不了上限。
    final List<int> frame = frameOf(<String, Object?>{
      'type': 'stderr',
      'session': 's1',
      'data': base64Of('x'),
    });
    final int size = frame.length - 1; // 不含结尾的换行

    final boundary = BridgeFrameDecoder(
      session: 's1',
      requireHandshake: false,
      maxFrameBytes: size,
    );
    final atLimit = boundary.add(frame);
    expect(utf8.decode((atLimit.single as BridgeStderrFrame).bytes), 'x');
    expect(boundary.isTerminated, isFalse);
    expect(boundary.pendingBytes, 0);

    final overLimit = BridgeFrameDecoder(
      session: 's1',
      requireHandshake: false,
      maxFrameBytes: size,
    );
    final over = overLimit.add(<int>[
      ...frame.sublist(0, size),
      0x20,
      BridgeFrameProtocol.delimiter,
    ]);
    expect((over.single as BridgeFrameRejected).terminal, isTrue);
    expect(overLimit.isTerminated, isTrue);

    final unfinished = BridgeFrameDecoder(
      session: 's1',
      requireHandshake: false,
      maxFrameBytes: size,
    );
    final partial = unfinished.add(<int>[...frame.sublist(0, size), 0x20]);
    expect((partial.single as BridgeFrameRejected).terminal, isTrue);
    expect(unfinished.pendingBytes, 0);
  });

  test('上限必须为正数', () {
    expect(() => BridgeFrameDecoder(maxFrameBytes: 0), throwsArgumentError);
  });

  test('空白行在握手后是非终止拒绝，不会被当成静默丢弃', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(utf8.encode('\n'));

    final rejected = frames.single as BridgeFrameRejected;
    expect(rejected.terminal, isFalse);
    expect(rejected.reason, '空帧');
    expect(decoder.isTerminated, isFalse);
  });

  test('未知类型也参与会话过滤：旧会话丢弃、同会话原样交付', () {
    // runtime 目前只发 6 种 type，是封闭集合；但过滤口径不能依赖这一点，
    // 否则新增一个 type 就等于给旧会话开了一条跨会话的通道（Qt 侧一律过滤）。
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(<int>[
      ...frameOf(<String, Object?>{
        'type': 'trace',
        'session': 'old',
        'seq': 7,
      }),
      ...frameOf(<String, Object?>{
        'type': 'trace',
        'session': 's1',
        'seq': 8,
      }),
    ]);

    final unsupported = frames.single as BridgeUnsupportedFrame;
    expect(unsupported.type, 'trace');
    expect(unsupported.payload['seq'], 8);
    expect(decoder.droppedStaleFrames, 1);
  });

  test('system-trust 的整帧内容原样交付给传输层', () {
    // 线上字段即 worker 那条消息加 session（ios-runtime.cjs:53–55）：
    // ios-system-trust.cjs:26 postMessage({type, id, hostname, certificates})。
    // 宿主回包必须带 id（BridgeProcessIOS.cpp:72 读 message["id"]）。
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(
      frameOf(<String, Object?>{
        'type': 'system-trust',
        'session': 's1',
        'id': '1',
        'hostname': 'example.com',
        'certificates': <String>['MIIB'],
      }),
    );

    final trust = frames.single as BridgeSystemTrustFrame;
    expect(trust.session, 's1');
    expect(trust.payload['id'], '1');
    expect(trust.payload['hostname'], 'example.com');
    expect(trust.payload['certificates'], <String>['MIIB']);
  });

  test('reset 清空半帧、丢弃计数与握手状态，终止后可复用', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    // 先制造一次旧会话丢弃，好让 reset 之后 droppedStaleFrames == 0 不是空转断言。
    decoder.add(
      frameOf(<String, Object?>{'type': 'started', 'session': 'old'}),
    );
    expect(decoder.droppedStaleFrames, 1);
    decoder.add(utf8.encode('{"type":"out'));
    expect(decoder.handshakeComplete, isTrue);
    expect(decoder.pendingBytes, greaterThan(0));

    decoder.reset(session: 's2');
    expect(decoder.session, 's2');
    expect(decoder.handshakeComplete, isFalse);
    expect(decoder.pendingBytes, 0);
    expect(decoder.droppedStaleFrames, 0);

    // 新连接必须重新握手：半帧已被丢弃，剩下的首帧不是令牌。
    final frames = decoder.add(
      frameOf(<String, Object?>{'type': 'started', 'session': 's2'}),
    );
    expect((frames.single as BridgeFrameRejected).terminal, isTrue);
    expect(decoder.isTerminated, isTrue);

    decoder.reset(session: 's3');
    expect(decoder.isTerminated, isFalse);
    expect(decoder.terminalReason, isNull);
  });

  test('空 chunk 既不解帧也不改变状态', () {
    final decoder = BridgeFrameDecoder(session: 's1');

    expect(decoder.add(<int>[]), isEmpty);
    expect(decoder.handshakeComplete, isFalse);
    expect(decoder.isTerminated, isFalse);
  });

  test('帧不是合法 UTF-8 时只丢这一帧', () {
    final decoder = BridgeFrameDecoder(session: 's1', requireHandshake: false);
    final frames = decoder.add(<int>[
      0xff,
      0xfe,
      BridgeFrameProtocol.delimiter,
    ]);

    final rejected = frames.single as BridgeFrameRejected;
    expect(rejected.reason, '帧不是合法 UTF-8');
    expect(rejected.terminal, isFalse);
    expect(decoder.isTerminated, isFalse);
  });

  test('requireHandshake 为 false 时首帧直接按类型分派', () {
    final decoder = BridgeFrameDecoder(session: 's1', requireHandshake: false);
    final frames = decoder.add(
      frameOf(<String, Object?>{'type': 'started', 'session': 's1'}),
    );

    expect((frames.single as BridgeStartedFrame).session, 's1');
    expect(decoder.handshakeComplete, isFalse);
  });

  test('session 不是字符串的帧按旧会话丢弃', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final frames = decoder.add(
      frameOf(<String, Object?>{'type': 'started', 'session': 42}),
    );

    expect(frames, isEmpty);
    expect(decoder.droppedStaleFrames, 1);
  });

  test('握手期坏帧一律终止（Qt 对首行垃圾必 abort）', () {
    for (final List<int> bytes in <List<int>>[
      <int>[0x78, 0x0a], // 不是 JSON
      utf8.encode('{oops}\n'),
      <int>[0xff, 0xfe, BridgeFrameProtocol.delimiter], // 不是合法 UTF-8
      utf8.encode('[1,2]\n'), // 是 JSON，但不是对象
    ]) {
      final decoder = BridgeFrameDecoder(session: 's1');
      final frames = decoder.add(bytes);

      final rejected = frames.single as BridgeFrameRejected;
      expect(rejected.terminal, isTrue);
      expect(decoder.isTerminated, isTrue);
    }
  });

  test('首帧 token 是空串也按握手失败终止', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    final frames = decoder.add(frameOf(<String, Object?>{'token': ''}));

    final rejected = frames.single as BridgeFrameRejected;
    expect(rejected.terminal, isTrue);
    expect(rejected.reason, '首帧不是 {token} 握手');
    expect(decoder.handshakeComplete, isFalse);
    expect(decoder.isTerminated, isTrue);
  });

  test('一帧跨两批到达也能拼回', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    final List<int> frame = frameOf(<String, Object?>{
      'type': 'output',
      'session': 's1',
      'data': base64Of('跨批'),
    });
    final int cut = frame.length ~/ 2;

    expect(decoder.add(frame.sublist(0, cut)), isEmpty);
    expect(decoder.pendingBytes, cut);

    final frames = decoder.add(frame.sublist(cut));
    expect(utf8.decode((frames.single as BridgeOutputFrame).bytes), '跨批');
    expect(decoder.pendingBytes, 0);
  });

  test('小帧之后紧跟超限残帧：先交付小帧，再终止并清空缓冲', () {
    final decoder = BridgeFrameDecoder(
      session: 's1',
      requireHandshake: false,
      maxFrameBytes: 8,
    );
    // 同一批里先是一条恰好 8 字节的帧、后面跟着 10 字节残帧：残帧的界必须扣掉
    // 本批已交付的前缀（decoder 里是 length - consumed），consumed == 8 时才会命中。
    final frames = decoder.add(utf8.encode('{"a":1}\n0123456789'));

    expect(frames, hasLength(2));
    expect((frames[0] as BridgeFrameRejected).terminal, isFalse);
    expect((frames[1] as BridgeFrameRejected).terminal, isTrue);
    expect(decoder.isTerminated, isTrue);
    expect(decoder.pendingBytes, 0);
  });

  test('reset 之后可以成功重握手', () {
    final decoder = BridgeFrameDecoder(session: 's1');
    decoder.add(frameOf(<String, Object?>{'token': 'tok'}));
    decoder.reset(session: 's2');

    final frames = decoder.add(frameOf(<String, Object?>{'token': 'tok2'}));

    expect((frames.single as BridgeHandshakeFrame).token, 'tok2');
    expect(decoder.handshakeComplete, isTrue);
    expect(decoder.droppedStaleFrames, 0);
  });
}
