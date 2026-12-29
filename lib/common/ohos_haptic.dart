import 'dart:async';

import 'app_ports.dart';
import 'system.dart';

class OhosHaptic {
  const OhosHaptic._();

  void _trigger(String style) {
    if (!system.isOhos) {
      return;
    }
    unawaited(ohosPort?.haptic(style).catchError((Object _) => false));
  }

  void nodeSelect() => _trigger('soft');

  void modeSwitch() => _trigger('sharp');

  void vpnStarted() => _trigger('success');

  void vpnStopped() => _trigger('hard');
}

const ohosHaptic = OhosHaptic._();
