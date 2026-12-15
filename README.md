# SPD1305X Power Supply Controller

A Flutter application for controlling the Siglent SPD1305X power supply over the network, using SCPI commands on a TCP socket.

## Features

- **TCP Connection**: Connect to the SPD1305X by host name or IP address. The last address is remembered.
- **Connection Test**: Check an address without connecting; a failed test says what to look at. Both the test and a connection attempt can be cancelled at any time.
- **Real-time Monitoring**: Live display of voltage, current, and power measurements
- **Output Control**: Turn the power supply output ON/OFF. Next to the switch stands what the output gets, as the device has it. If a value was typed but never sent, the app asks before switching on.
- **Honest about what it knows**: The device keeps its output as it is when the connection ends. The app then shows the output as *unknown* (and that it was on when last seen), never as off. Disconnecting with the output on offers to switch it off first.
- **Voltage/Current Setting**: Set voltage (0 – 30 V) and current (0 – 5 A). Every change is read back from the device, so the display shows what the device actually took.
- **Wire Mode**: Switch between 2-wire and 4-wire (remote sense) mode. Asks first while the output is on.
- **System Status**: View device status, mode (CV/CC), wire mode (2W/4W), timer status, and error information
- **Presets**: Voltage/current combinations for one-tap use. They can be added, edited and removed (pencil button, long press or right click), and are kept across restarts. While the output is on, a preset asks before it is applied, and the value that goes down is sent first.

## Usage

1. **Connection**: Enter the host name or IP address and the port (default 5025) of your SPD1305X
2. **Connect**: Click the Connect button. While the connection is being set up, the same button cancels it.
3. **Monitor**: View real-time measurements in the left panel
4. **Control**: Use the right panel to set voltage/current and control output
5. **Status**: Check device status and system information in the bottom left

The SPD1305X serves **one client at a time**. While this app is connected, other programs cannot connect, and the other way round. If a connection is dropped right away, something else is talking to the device.

## System Status Indicators

- **Output**: Shows if the output is ON or OFF
- **Mode**: Displays CV (Constant Voltage) or CC (Constant Current) mode
- **Wire Mode**: Shows 2W or 4W measurement mode
- **Timer**: Indicates if timer function is active

## SCPI Commands

The application uses the following commands of the SPD1000X series:

| Command | Purpose |
| --- | --- |
| `*IDN?` | Device identification |
| `MEASure:VOLTage? CH1` | Measure voltage |
| `MEASure:CURRent? CH1` | Measure current |
| `MEASure:POWEr? CH1` | Measure power |
| `CH1:VOLTage <value>` / `CH1:VOLTage?` | Set / query the voltage setpoint |
| `CH1:CURRent <value>` / `CH1:CURRent?` | Set / query the current setpoint |
| `OUTP CH1,{ON\|OFF}` | Switch the output |
| `MODE:SET {2W\|4W}` | Set the wire mode |
| `SYSTem:STATus?` | Status word: CV/CC, output, wire mode, timer |
| `SYSTem:ERRor?` | Read the error queue |
| `SYSTem:VERSion?` | Firmware version |

Only queries (commands ending in `?`) are answered by the device. After a command that changes something, the app queries the affected value to learn whether the device accepted it. The wire mode has no query of its own; it is taken from bit 5 of the status word.

## Requirements

- Flutter SDK 3.47 or newer
- Network connection to the SPD1305X power supply
- SPD1305X with LAN enabled (the socket port is fixed at 5025)

The app targets desktop and mobile. It does not run in a browser, which cannot open TCP sockets.

## Running the Application

```bash
flutter pub get
flutter run
```

## Tests

```bash
flutter analyze
flutter test
```

The tests need no hardware: `test/support/fake_spd.dart` is a small TCP server that behaves like the power supply, and `test/support/fake_client.dart` stands in for the connection in widget tests.

To check against a real device, give its address. These checks only send queries, so output and setpoints stay untouched; no other program may be connected to the device meanwhile.

```bash
SPD1305X_HOST=192.168.178.84 flutter test test/hardware_test.dart
```

One more check sends set commands and runs only with `SPD1305X_ALLOW_WRITES=1`. It sends the setpoints and the wire mode the device already has, so nothing changes; it sends nothing if the output is on and never switches the output.

```bash
SPD1305X_HOST=192.168.178.84 SPD1305X_ALLOW_WRITES=1 flutter test test/hardware_test.dart
```

## Architecture

- **SPD1305XClient** (`lib/spd1305x_client.dart`): TCP/SCPI layer. Runs commands one at a time, assembles replies line by line and enforces timeouts.
- **ConnectionTest** (`lib/connection_tester.dart`): The cancellable connection test and the hints for failed connections.
- **DeviceProvider** (`lib/device_provider.dart`): State management using the Provider pattern; polls the device while connected.
- **PresetService** / **SettingsStore** (`lib/services/`): Presets and the storage behind them and the connection settings.
- **UI Widgets** (`lib/widgets/`): Panels for connection, measurement, control, wire mode and status.

## Releases

Versions and `CHANGELOG.md` are produced by semantic-release from the commit messages (`npx semantic-release`). Pushing the resulting version tag makes GitHub Actions run the tests, build all platforms and publish a release.
