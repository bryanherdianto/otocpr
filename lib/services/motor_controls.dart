import 'dart:async';

import 'package:flutter/foundation.dart';

enum MotorCommand {
  start(0x53),
  stop(0x58);

  const MotorCommand(this.value);
  final int value;
}

class MotorControls extends ChangeNotifier {
  MotorControls(this._write, this._onUnconfirmed);

  final Future<void> Function(MotorCommand) _write;
  final void Function(String) _onUnconfirmed;
  bool _available = false;
  bool? _running;
  MotorCommand? _pending;
  bool _acknowledged = false;
  Timer? _confirmationTimer;
  int _request = 0;

  bool get available => _available;
  bool? get running => _running;
  MotorCommand? get pending => _pending;
  bool get canStart => _available && _running == false && _pending == null;
  bool get canStop =>
      _available &&
      _pending != MotorCommand.stop &&
      (_running != false || _pending == MotorCommand.start);

  void connect() {
    _available = true;
    notifyListeners();
  }

  void disconnect() {
    ++_request;
    _confirmationTimer?.cancel();
    _available = false;
    _running = null;
    _pending = null;
    _acknowledged = false;
    notifyListeners();
  }

  void observePwm(int pwm) {
    if (!_available) return;
    final running = pwm > 0;
    final changed = _running != running;
    _running = running;
    final pending = _pending;
    if (_acknowledged &&
        pending != null &&
        running == (pending == MotorCommand.start)) {
      _confirmationTimer?.cancel();
      _pending = null;
      _acknowledged = false;
      notifyListeners();
    } else if (changed) {
      notifyListeners();
    }
  }

  Future<void> send(MotorCommand command) async {
    if (command == MotorCommand.start ? !canStart : !canStop) return;
    final request = ++_request;
    _confirmationTimer?.cancel();
    _pending = command;
    _acknowledged = false;
    notifyListeners();
    try {
      await _write(command).timeout(const Duration(seconds: 4));
      if (request != _request) return;
      _acknowledged = true;
      _confirmationTimer = Timer(
        const Duration(seconds: 4),
        () => _handleUnconfirmed(request),
      );
    } catch (_) {
      _handleUnconfirmed(request);
    }
  }

  void _handleUnconfirmed(int request) {
    if (request != _request) return;
    disconnect();
    _onUnconfirmed('Motor command unconfirmed. Bluetooth disconnected.');
  }

  @override
  void dispose() {
    ++_request;
    _confirmationTimer?.cancel();
    super.dispose();
  }
}
