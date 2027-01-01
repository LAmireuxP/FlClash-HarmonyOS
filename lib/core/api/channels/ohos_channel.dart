import 'dart:async';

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
  int _openToken = 0;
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
        final frame = call.arguments;
        if (frame is Uint8List) {
          _frames.add(frame);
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
    unawaited(_open(++_openToken));
  }

  Future<void> _open(int token) async {
    final int? session;
    try {
      session = await _channel.invokeMethod<int>('open');
    } catch (error) {
      if (token != _openToken) {
        return;
      }
      _opening = false;
      _failWaiter(error);
      return;
    }
    if (token != _openToken || _closed) {
      if (session != null && session != 0) {
        unawaited(_close(session));
      }
      return;
    }
    _opening = false;
    if (session == null || session == 0) {
      _failWaiter(StateError('The Core did not open a session'));
      return;
    }
    _session = session;
    final generation = ++_generation;
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(generation);
    }
    commonPrint.log('Core session $session opened');
    _events.add(ChannelConnected(generation));
    _onSession?.call(session);
  }

  void _failWaiter(Object error) {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.completeError(error);
    }
  }

  @override
  void send(List<int> frame) {
    final session = _session;
    if (session == 0) {
      throw StateError('The Core session is closed');
    }
    final data = frame is Uint8List ? frame : Uint8List.fromList(frame);
    unawaited(_send(session, data));
  }

  Future<void> _send(int session, Uint8List frame) async {
    if (session != _session) {
      return;
    }
    try {
      final sent = await _channel.invokeMethod<bool>('send', {
        'session': session,
        'frame': frame,
      });
      if (session != _session) {
        return;
      }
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
      if (session != _session) {
        return;
      }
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
      if (_opening) {
        _opening = false;
        _openToken++;
      }
      _failWaiter(StateError('The Core session is closed'));
      return;
    }
    _session = 0;
    _openToken++;
    unawaited(_close(session));
    _events.add(ChannelDisconnected(_generation, error: error));
    _onSession?.call(0);
  }

  Future<void> _close(int session) async {
    try {
      await _channel.invokeMethod<void>('close', {'session': session});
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
    final waiter = _waiter ??= _newWaiter();
    return waiter.future.timeout(timeout);
  }

  Completer<int> _newWaiter() {
    final waiter = Completer<int>();
    waiter.future.ignore();
    return waiter;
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
