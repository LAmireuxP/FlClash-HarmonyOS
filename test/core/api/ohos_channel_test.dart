import 'dart:async';

import 'package:fl_clash/core/api/channels/ohos_channel.dart';
import 'package:fl_clash/core/api/errors.dart';
import 'package:fl_clash/core/api/frame_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'test/fl_clash/ohos_frames';
  const methodChannel = MethodChannel(channelName);
  late OhosFrameChannel channel;
  late List<int> sessions;
  late List<MethodCall> calls;

  setUp(() {
    sessions = [];
    calls = [];
    channel = OhosFrameChannel(channel: methodChannel, onSession: sessions.add);
  });

  tearDown(() async {
    await channel.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
  });

  void answer(FutureOr<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          calls.add(call);
          return handler(call);
        });
  }

  Future<void> nativeCall(String method, [Object? arguments]) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channelName,
          methodChannel.codec.encodeMethodCall(MethodCall(method, arguments)),
          (_) {},
        );
  }

  test('an open failure with no waiter leaves no uncaught error', () async {
    answer((call) async {
      if (call.method == 'open') {
        throw PlatformException(code: 'open_failed');
      }
      return null;
    });
    final events = <ChannelEvent>[];
    final subscription = channel.events.listen(events.add);
    addTearDown(subscription.cancel);

    channel.connect();
    await pumpEventQueue();

    expect(channel.generation, isNull);
    expect(events, isEmpty);
    expect(sessions, isEmpty);
    expect(calls.map((call) => call.method), ['open']);
  });

  test('a waiter hears an open failure and a retry opens a session', () async {
    var fail = true;
    answer((call) async {
      if (call.method != 'open') {
        return null;
      }
      if (fail) {
        throw PlatformException(code: 'open_failed');
      }
      return 5;
    });

    final waiting = channel.waitUntilConnected(const Duration(seconds: 5));
    channel.connect();

    await expectLater(waiting, throwsA(isA<PlatformException>()));
    expect(channel.generation, isNull);
    expect(sessions, isEmpty);

    fail = false;
    channel.connect();

    expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 1);
    expect(channel.generation, 1);
    expect(sessions, [5]);
  });

  test('an open without a session fails the waiter', () async {
    answer((call) async => call.method == 'open' ? 0 : null);

    final waiting = channel.waitUntilConnected(const Duration(seconds: 5));
    channel.connect();

    await expectLater(
      waiting,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'The Core did not open a session',
        ),
      ),
    );
    expect(channel.generation, isNull);
    expect(sessions, isEmpty);
  });

  test('disconnecting while opening closes the late session', () async {
    final opened = Completer<int?>();
    answer((call) async => call.method == 'open' ? opened.future : null);
    final events = <ChannelEvent>[];
    final subscription = channel.events.listen(events.add);
    addTearDown(subscription.cancel);

    channel.connect();
    final waiting = channel.waitUntilConnected(const Duration(seconds: 5));
    channel.disconnect();

    await expectLater(waiting, throwsA(isA<StateError>()));
    opened.complete(9);
    await pumpEventQueue();

    expect(channel.generation, isNull);
    expect(events, isEmpty);
    expect(sessions, isEmpty);
    final close = calls.singleWhere((call) => call.method == 'close');
    expect(close.arguments, {'session': 9});
  });

  test(
    'connect, disconnect, connect: a late open only closes its own session',
    () async {
      final first = Completer<int?>();
      var opens = 0;
      answer((call) async {
        if (call.method == 'open') {
          opens++;
          return opens == 1 ? first.future : 2;
        }
        return null;
      });
      final events = <ChannelEvent>[];
      final subscription = channel.events.listen(events.add);
      addTearDown(subscription.cancel);

      channel.connect();
      channel.disconnect();
      channel.connect();
      expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 1);
      expect(channel.generation, 1);
      expect(sessions, [2]);

      first.complete(1);
      await pumpEventQueue();

      expect(channel.generation, 1);
      expect(sessions, [2]);
      expect(events.whereType<ChannelConnected>(), hasLength(1));
      final close = calls.singleWhere((call) => call.method == 'close');
      expect(close.arguments, {'session': 1});
    },
  );

  test(
    'a failed send from an old session leaves the new session connected',
    () async {
      var next = 0;
      Completer<bool>? pendingSend;
      answer((call) {
        switch (call.method) {
          case 'open':
            return ++next;
          case 'send':
            pendingSend = Completer<bool>();
            return pendingSend!.future;
          default:
            return null;
        }
      });
      channel.connect();
      expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 1);
      channel.send([1]);
      await pumpEventQueue();
      channel.disconnect();
      await pumpEventQueue();
      channel.connect();
      expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 2);

      pendingSend!.completeError(PlatformException(code: 'gone'));
      await pumpEventQueue();

      expect(channel.generation, 2);
      expect(sessions, [1, 0, 2]);
    },
  );

  test(
    'a refused send from an old session leaves the new session connected',
    () async {
      var next = 0;
      Completer<bool>? pendingSend;
      answer((call) {
        switch (call.method) {
          case 'open':
            return ++next;
          case 'send':
            pendingSend = Completer<bool>();
            return pendingSend!.future;
          default:
            return null;
        }
      });
      channel.connect();
      expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 1);
      channel.send([1]);
      await pumpEventQueue();
      channel.disconnect();
      await pumpEventQueue();
      channel.connect();
      expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 2);

      pendingSend!.complete(false);
      await pumpEventQueue();

      expect(channel.generation, 2);
      expect(sessions, [1, 0, 2]);
    },
  );

  test('a refused send of the live session ends it with that error', () async {
    answer((call) async => call.method == 'open' ? 4 : false);
    final events = <ChannelEvent>[];
    final subscription = channel.events.listen(events.add);
    addTearDown(subscription.cancel);
    channel.connect();
    await channel.waitUntilConnected(const Duration(seconds: 5));

    channel.send([1]);
    await pumpEventQueue();

    expect(channel.generation, isNull);
    expect(sessions, [4, 0]);
    expect(
      events.whereType<ChannelDisconnected>().single.error,
      isA<CoreMethodException>()
          .having((error) => error.code, 'code', 'transport_disconnected')
          .having(
            (error) => error.details.toString(),
            'cause',
            'Bad state: The Core ended the session',
          ),
    );
  });

  test('connects, sends, receives frames and closes', () async {
    answer(
      (call) async => switch (call.method) {
        'open' => 7,
        'send' => true,
        _ => null,
      },
    );
    final events = <ChannelEvent>[];
    final eventSubscription = channel.events.listen(events.add);
    addTearDown(eventSubscription.cancel);
    final frames = <List<int>>[];
    final frameSubscription = channel.frames.listen(frames.add);
    addTearDown(frameSubscription.cancel);

    channel.connect();

    expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 1);
    await pumpEventQueue();
    expect(channel.generation, 1);
    expect(
      events.single,
      isA<ChannelConnected>().having(
        (event) => event.generation,
        'generation',
        1,
      ),
    );
    expect(sessions, [7]);

    channel.send([1, 2, 3]);
    await pumpEventQueue();
    final send = calls.singleWhere((call) => call.method == 'send');
    expect(send.arguments['session'], 7);
    expect(send.arguments['frame'], [1, 2, 3]);

    await nativeCall('frame', Uint8List.fromList([4, 5]));
    await pumpEventQueue();
    expect(frames, [
      [4, 5],
    ]);

    channel.disconnect();
    await pumpEventQueue();
    expect(channel.generation, isNull);
    expect(sessions, [7, 0]);
    expect(
      events.last,
      isA<ChannelDisconnected>().having(
        (event) => event.generation,
        'generation',
        1,
      ),
    );
    expect(() => channel.send([1]), throwsStateError);

    channel.connect();
    expect(await channel.waitUntilConnected(const Duration(seconds: 5)), 2);
    expect(channel.generation, 2);

    await channel.close();
    expect(() => channel.connect(), throwsStateError);
    await expectLater(
      channel.waitUntilConnected(Duration.zero),
      throwsStateError,
    );
  });

  test('a native disconnect ends the session and closes it', () async {
    answer((call) async => call.method == 'open' ? 3 : null);
    final events = <ChannelEvent>[];
    final subscription = channel.events.listen(events.add);
    addTearDown(subscription.cancel);
    channel.connect();
    await channel.waitUntilConnected(const Duration(seconds: 5));

    await nativeCall('disconnected', 'the core session ended');
    await pumpEventQueue();

    expect(channel.generation, isNull);
    expect(sessions, [3, 0]);
    final close = calls.singleWhere((call) => call.method == 'close');
    expect(close.arguments, {'session': 3});
    expect(
      events.last,
      isA<ChannelDisconnected>().having(
        (event) => event.error,
        'error',
        isA<CoreMethodException>().having(
          (error) => error.code,
          'code',
          'transport_disconnected',
        ),
      ),
    );
  });
}
