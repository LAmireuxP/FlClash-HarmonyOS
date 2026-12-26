import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/api/errors.dart';
import 'package:fl_clash/core/api/frame_channel.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/services.dart';

final class OhosFrameChannel implements SessionFrameChannel {
  final MethodChannel _channel;
  final void Function(int session)? _onSession;
  final StreamController<Uint8List> _frames =
      StreamController<Uint8List>.broadcast();
  final StreamController<ChannelEvent> _events =
      StreamController<ChannelEvent>.broadcast();
  int _session = 0;
  int _generation = 0;
  bool _opening = false;
  bool _closed = false;
  Completer<int>? _waiter;

  OhosFrameChannel({
    MethodChannel? channel,
    void Function(int session)? onSession,
  }) : _channel = channel ?? const MethodChannel('$packageName/service/frames'),
       _onSession = onSession {
    _channel.setMethodCallHandler(_handleCall);
  }

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<ChannelEvent> get events => _events.stream;

  @override
  int? get generation => _session == 0 ? null : _generation;

  Future<Object?> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'frame':
        final encoded = call.arguments;
        if (encoded is String) {
          _frames.add(base64Decode(encoded));
        }
        return null;
      case 'disconnected':
        final reason = call.arguments;
        disconnect(
          CoreMethodException(
            code: 'transport_disconnected',
            message: 'Core transport disconnected',
            details: reason,
          ),
        );
        return null;
      default:
        throw MissingPluginException();
    }
  }

  @override
  void connect() {
    if (_closed) {
      throw StateError('Core frame channel is closed');
    }
    if (_session != 0 || _opening) {
      return;
    }
    _opening = true;
    final waiter = _waiter ??= Completer<int>();
    unawaited(_open(waiter));
  }

  Future<void> _open(Completer<int> waiter) async {
    final int? session;
    try {
      session = await _channel.invokeMethod<int>('open');
    } catch (error) {
      _opening = false;
      _waiter = null;
      if (!waiter.isCompleted) {
        waiter.completeError(error);
      }
      return;
    }
    _opening = false;
    if (session == null || session == 0) {
      _waiter = null;
      if (!waiter.isCompleted) {
        waiter.completeError(StateError('The Core did not open a session'));
      }
      return;
    }
    if (_closed) {
      unawaited(_channel.invokeMethod<void>('close'));
      _waiter = null;
      if (!waiter.isCompleted) {
        waiter.completeError(StateError('Core frame channel is closed'));
      }
      return;
    }
    _session = session;
    final generation = ++_generation;
    _waiter = null;
    if (!waiter.isCompleted) {
      waiter.complete(generation);
    }
    commonPrint.log('Core session $session opened');
    _events.add(ChannelConnected(generation));
    _onSession?.call(session);
  }

  @override
  void send(List<int> frame) {
    final session = _session;
    if (session == 0) {
      throw StateError('The Core session is closed');
    }
    final data = frame is Uint8List ? frame : Uint8List.fromList(frame);
    unawaited(_send(data));
  }

  Future<void> _send(Uint8List frame) async {
    try {
      final sent = await _channel.invokeMethod<bool>('send', {
        'session': _session,
        'frame': base64Encode(frame),
      });
      if (sent == false) {
        disconnect(
          CoreMethodException(
            code: 'transport_disconnected',
            message: 'Core transport disconnected',
            details: StateError('The Core ended the session'),
          ),
        );
      }
    } catch (error) {
      disconnect(
        CoreMethodException(
          code: 'transport_disconnected',
          message: 'Core transport disconnected',
          details: error,
        ),
      );
    }
  }

  @override
  void disconnect([Object? error]) {
    final session = _session;
    if (session == 0) {
      final waiter = _waiter;
      _waiter = null;
      if (waiter != null && !waiter.isCompleted) {
        waiter.completeError(StateError('The Core session is closed'));
      }
      return;
    }
    _session = 0;
    unawaited(_close(session));
    _events.add(ChannelDisconnected(_generation, error: error));
    _onSession?.call(0);
  }

  Future<void> _close(int session) async {
    try {
      await _channel.invokeMethod<void>('close');
    } catch (error) {
      commonPrint.log(
        'Unable to close Core session $session: ${compactError(error)}',
        logLevel: LogLevel.debug,
      );
    }
  }

  @override
  Future<int> waitUntilConnected(Duration timeout) {
    final live = generation;
    if (live != null) {
      return Future.value(live);
    }
    if (_closed) {
      return Future.error(StateError('Core frame channel is closed'));
    }
    final waiter = _waiter ??= Completer<int>();
    return waiter.future.timeout(timeout);
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    disconnect();
    _channel.setMethodCallHandler(null);
    await _frames.close();
    await _events.close();
  }
}
