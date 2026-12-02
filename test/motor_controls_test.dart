import 'dart:async';

import 'package:auto_cpr/services/motor_controls.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'waits for real telemetry and does not restart a running motor',
    () async {
      final commands = <MotorCommand>[];
      final motor = MotorControls(
        (command) async => commands.add(command),
        fail,
      );
      addTearDown(motor.dispose);
      await motor.send(MotorCommand.start);
      expect(commands, isEmpty);
      motor.connect();
      expect(motor.canStart, isFalse);
      motor.observePwm(0);
      await motor.send(MotorCommand.start);
      expect(motor.pending, MotorCommand.start);
      motor.observePwm(200);
      expect(motor.running, isTrue);
      expect(motor.pending, isNull);
      await motor.send(MotorCommand.start);
      expect(commands, [MotorCommand.start]);
      motor.observePwm(0);
      expect(motor.canStart, isTrue);
    },
  );

  test('allows Stop while a Start write is pending', () async {
    final startSent = Completer<void>();
    final commands = <MotorCommand>[];
    final motor = MotorControls((command) {
      commands.add(command);
      return command == MotorCommand.start ? startSent.future : Future.value();
    }, fail);
    addTearDown(motor.dispose);
    motor.connect();
    motor.observePwm(0);
    final start = motor.send(MotorCommand.start);
    expect(motor.canStop, isTrue);
    await motor.send(MotorCommand.stop);
    motor.observePwm(0);
    startSent.complete();
    await start;
    expect(commands, [MotorCommand.start, MotorCommand.stop]);
    expect(motor.running, isFalse);
    expect(motor.pending, isNull);
  });

  test('disconnects and clears state after an uncertain write', () async {
    final failures = <String>[];
    final motor = MotorControls(
      (_) => Future.error(StateError('lost link')),
      failures.add,
    );
    addTearDown(motor.dispose);
    motor.connect();
    motor.observePwm(0);
    await motor.send(MotorCommand.start);
    expect(failures, hasLength(1));
    expect(motor.available, isFalse);
    expect(motor.running, isNull);
    expect(motor.canStart, isFalse);
  });
}
