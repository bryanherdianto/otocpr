# OtoCPR ESP32 Firmware

The DOIT ESP32 DevKit V1 reads the HX711 load cell and motor encoder, drives the LCD and buzzer, and emits telemetry over Serial at 115200 baud and over Bluetooth Low Energy on physical hardware.

## Pin mapping

| Part | Module pin | ESP32 pin |
| --- | --- | --- |
| HX711 load cell | DT / SCK | GPIO 19 / GPIO 18 |
| I2C LCD (0x27) | SDA / SCL | GPIO 21 / GPIO 22 |
| IBT-2 motor driver | RPWM / LPWM | GPIO 25 / GPIO 26 |
| IBT-2 motor driver | R_EN / L_EN | GPIO 27 |
| Motor encoder | ChA / ChB | GPIO 32 / GPIO 33 |
| Local stop button (physical board) | Signal | GPIO 23 |
| Buzzer | Signal | GPIO 4 |

## Physical ESP32 and Flutter on Android

Run these commands from the repository root.

```powershell
pio run -d Firmware -e esp32doit-devkit-v1
pio run -d Firmware -e esp32doit-devkit-v1 -t upload
flutter pub get
flutter run -d "<android-device-id>"
```

1. Turn on Bluetooth. Open **Telemetry → Scan for device** in OtoCPR and allow the requested Android permissions.
2. Select **OtoCPR_Kelompok20_DesproMantap**. Enter **006767** if the Bluetooth pairing dialog asks for a code. The PIN is **6767**, padded to six digits for BLE.
3. **Live readings** appear after the first valid sample. Open **Logs** for saved ESP32 snapshots. All valid samples are stored locally.
4. In **Robotic System**, open **OtoCPR Unit 1** and tap **Start (60 s)** to run one cycle or **Stop** to end it early. The firmware starts with its output off and ends the cycle if the Bluetooth link drops. GPIO 23 also stops the physical board while held. Verify the controls on the bench with the actuator unloaded.
5. If pairing was previously done with a different firmware or PIN, forget that Bluetooth device in Android Settings before pairing again.

The full name is set in the ESP32 GAP device name. Legacy BLE advertising has room for only 29 name bytes in its scan response, so scanners may show the shortened name `OtoCPR_Kelompok20_DesproManta`. OtoCPR discovers the board by service UUID and displays the full name.

## Telemetry format

Serial and BLE send the same six fields every 200 ms, followed by a newline. BLE sends a record in chunks of up to 20 bytes. The app reassembles complete lines.

```text
Time(ms),Actual_RPM,PWM,Encoder_Counts,Freq_Hz,LoadCell
```

`Time(ms)` is ESP32 uptime. `Encoder_Counts` is signed. `LoadCell` is the raw HX711 reading. The current firmware does not report GPS, calibrated force, depth, or temperature.

| GATT attribute | UUID |
| --- | --- |
| OtoCPR service | `4FAFC201-1FB5-459E-8FCC-C5C9C331914B` |
| Telemetry characteristic (encrypted read and notifications) | `BEB5483E-36E1-4688-B7F5-EA07361B26A8` |
| Motor control (authenticated write with response) | `BEB5483E-36E1-4688-B7F5-EA07361B26A9` |

Motor control accepts `S` to start and `X` to stop. Stop takes priority and repeated Start commands do not extend a running cycle. Flutter uses the applied PWM field to confirm motor output.

## Wokwi and Serial logging

Build the simulator version with BLE disabled.

```powershell
pio run -d Firmware -e esp32doit-devkit-v1-wokwi
```

Open [wokwi.toml](./wokwi.toml) in the Wokwi VS Code extension and start the simulator. Press the simulated **Start** button to begin the 60-second cycle. Use the HX711 slider and rotary encoder to vary the readings. In Flutter, choose **Connect Wokwi** to receive the CSV stream over RFC2217 port 4000.

From the Firmware folder, use `python log_serial.py --wokwi` for Wokwi or `python log_serial.py --port COM3` for a physical ESP32 over USB. Substitute the actual COM port.