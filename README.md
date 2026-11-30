# Marvel Manager

![Screenshots](docs/screenshots.png)

An Android app (Flutter) to monitor and control a **Marvel Axpert VMIII Twin** inverter and a
**Marvel ML200‑25.6‑W01** LiFePO4 battery (25.6 V, 200 Ah, 8S) directly over your local
connection, with no cloud.

## Features

**Dashboard**
- Live power flow: solar (PV1 + PV2), grid, load, battery and inverter temperature
- Battery SOC, current, power and time to full or empty
- 2‑hour history chart of solar, load and battery power
- Quick switches for output source priority (Utility / Solar / SBU) and charger priority
- Inverter warning and fault banner (decoded from QPIWS)

**Inverter**
- All QPIGS / QPIGS2 values: PV1, PV2, grid, output, load, bus, heat sink and battery
- Device info: protocol, serial number and firmware
- Settings, each confirmed before it is sent:
  - Output and charger source priority, AC input range
  - Max charging current and max utility charging current (choices read from the inverter)
  - Battery type
  - Bulk/CV, float, cut‑off, back‑to‑grid and back‑to‑battery voltages
  - One‑tap **LiFePO4 8S preset** (28.4 / 27.2 / 24.0 / 25.0 / 27.0 V). Check these against the battery manual first.
  - Enable/disable flags: buzzer, backlight, power saving, overload bypass, auto restart and others
- **Command console** to send any raw PI30 command

**Battery (with the BMS connected)**
- SOC, voltage, current, remaining Ah, energy left, cycles
- Voltage of each of the 8 cells, with the highest and lowest cell marked and the cell delta
- All temperature sensors
- BMS charge/discharge limits and whether charging/discharging is allowed
- BMS alarms and protections
- Address scan (0–16)

Without the BMS link, the battery tab uses the inverter's own battery readings.

**Demo mode:** the app starts with simulated devices, so you can try it before wiring anything.

## Connecting the hardware

The inverter and the battery are configured separately in **Settings**.

### Inverter (PI30 protocol, 2400 baud 8N1)

| Option | What you need |
|---|---|
| **Inverter USB port (OTG)** | A USB‑OTG cable from the phone to the inverter's USB‑B port. Simplest option, no extra hardware. |
| **USB‑serial adapter (OTG)** | A USB‑RS232 adapter (CH340, CP2102, FTDI or PL2303) plus the RJ45‑to‑DB9 cable that came with the inverter. |
| **WiFi/LAN bridge (TCP)** | An RS232‑to‑WiFi bridge such as the Elfin EW11/EW10 or USR‑W610 on the RS232 port. Set it to 2400 8N1, TCP server, transparent mode. Enter its IP and port (often 8899) in the app. Works whenever the phone is on your WiFi. |

> The stock WiFi stick (SmartESS / WatchPower) only talks to the vendor cloud. It cannot be used for
> local control.

> Never connect the RS232 port straight to an ESP32 or Arduino UART. It needs a proper RS232 level
> shifter.

### Which device has WiFi or Bluetooth? (from Marvel's documentation)

| Device | Wireless | Wired |
|---|---|---|
| **Axpert VM III Twin** inverter | **Built‑in WiFi**. It broadcasts a hotspot named after the WiFi module's PN number (default password `12345678`) for the WatchPower app, with a range of about 6–7 m. | USB, RS232, RS485/CAN (BMS port) |
| **ML200‑25.6‑W01** battery | **None listed.** Marvel lists only RS232, RS485 and CAN terminals. Bluetooth is advertised for other variants (W07 "with screen and Bluetooth", S, II, and the ML314 W01 with an LCD). | RS232, RS485, CAN |

So a hotspot near the system is most likely the **inverter's**. A network named like
`E50000253598707553` is the inverter's built‑in **EyBond** WiFi module, the one SmartESS and
WatchPower use.

#### Inverter built‑in WiFi (EyBond module)

The module doesn't listen for connections; it dials **out** to a server. Marvel Manager does what
SmartESS does in local mode:

1. Join the `E5000…` network (password `12345678`).
2. Settings → Inverter → Connection **Inverter built‑in WiFi** → Save & connect.
3. The app listens on TCP **8899** and announces `set>server=<phone IP>:8899;` on UDP **58899**.
   The module connects back, usually within a minute.
4. PI30 commands travel inside the EyBond frame `[tid:2][devcode:2][len‑6:2][devaddr:1][fc:1]`
   (fc 1 = heartbeat, fc 4 = forward to inverter).

The redirect is temporary: when the app stops announcing, the module goes back to the cloud.
Based on the community implementation
[arasuludag/tommatech-local-pi30](https://github.com/arasuludag/tommatech-local-pi30). Join it and use **Settings → Find
inverter on WiFi**; the probe now also tries the inverter's PI30 protocol on every open port. If
the battery's RS485/CAN cable goes to the inverter's BMS port, its SOC, voltage and current already
appear through the inverter (battery source "From inverter only").

### Battery over its own WiFi (BMS Meta hotspot)

The ML200 can broadcast its own WiFi network (the one the **BMS Meta** app uses). To try it
directly:

1. Join the battery's WiFi in Android settings and stay connected when Android warns "no internet".
2. In the app, go to **Settings → Find battery on WiFi → Scan**.
3. The probe checks the usual ports of WiFi‑serial modules on the gateway (and on `10.10.100.254`
   and `192.168.4.1`). For each open port it reports whether it speaks the Pylontech / PACE / Seplos
   BMS protocol, Modbus TCP, a Solarman logger frame or a web page.
4. If the BMS is found, tap **Use for battery** and the app connects.

The app ties its sockets to WiFi, so Android doesn't send them over mobile data when the hotspot
has no internet.

If the probe finds the module but not a known protocol, tap the copy icon and share the report. It
contains exactly what the module answers, so support for it can be added.

### Battery over Bluetooth (BMS Meta protocol)

The battery's BMS speaks the protocol used by the **BMS Meta** app. The app was studied to make this
interoperable. Marvel Manager talks to it directly over Bluetooth LE, with no cloud account:

- Settings → Battery BMS (direct connection) → **BMS protocol: BMS Meta** → **Connection: Bluetooth**
- Tap the Bluetooth icon to scan. The battery advertises as `XDZN…`.
- The address is usually **1**.

The BMS is made by the OEM **XDZN (小电智能)**, which also supplies Wattcycle batteries. The OEM
doesn't publish a protocol spec. The best public reference is the community's reverse‑engineered
documentation of the Wattcycle app, which matches what BMS Meta does:
[qume/wattcycle_ble – PROTOCOL.md](https://github.com/qume/wattcycle_ble/blob/main/PROTOCOL.md) (MIT).

Protocol summary (`lib/protocol/xdbms.dart`):

```
frame : 7E | ver | addr | func | reg(2) | len(2) | data | CRC16 Modbus (hi,lo) | 0D
read  : func 03, reg 140 = live data, 141 = status/MOSFETs, 146 = version/name/serial
BLE   : service FFF0, notify FFF1, write FFF2, write "HiLink" to FFFA first
```

What BMS Meta does with WiFi: the battery's hotspot belongs to a Hi‑Link (HLK) WiFi module. It is
used only to give the module your home WiFi credentials (`hlkATat+STASsid=…` on port 80). After
that, BMS Meta sends the same frames **through the vendor's cloud** (Alibaba IoT / MQTT), not
locally. Marvel Manager's WiFi probe still tries the frames on the module's local ports and uses the
Hi‑Link discovery broadcast (`hlk_dd` → UDP 988), in case the module also exposes a local
transparent port.

### Battery (Pylontech RS485 protocol, 9600 baud 8N1)

The ML‑series BMS talks the Pylontech‑compatible protocol on its RS485 port. That is the same
protocol the inverter uses when its battery type is set to *PYL*.

| Option | What you need |
|---|---|
| **USB‑serial adapter (OTG)** | A USB‑RS485 adapter wired to the battery's RS485 A/B pins. Set the baud rate to 9600. |
| **WiFi/LAN bridge (TCP)** | An RS485‑to‑WiFi bridge (Elfin EW11) on the battery's RS485 port, 9600 8N1, TCP server. |

The BMS address is usually **2** (the Pylontech default). Use **Scan for BMS address** if no data
appears. If your firmware expects protocol version 3.5, change *Protocol ver.* to v3.5.

> Most phones have one USB port. To use USB for both devices at once you need an OTG hub, or put
> one device on a WiFi bridge. Two WiFi bridges is the most convenient setup.

## Laptop probe (Windows / macOS / Linux)

`tools/marvel_probe.py` is a standard‑library Python tool for testing the inverter's WiFi module from
a laptop joined to its `E5000…` network:

```
py tools\marvel_probe.py scan      # full TCP port scan + UDP probes of 192.168.88.88
py tools\marvel_probe.py eybond    # EyBond connect-back test in 5 variants
py tools\marvel_probe.py listen    # announce, then record whatever the module sends
```

On Windows, allow Python on **Public** networks when the firewall asks. Each run saves a
`marvel_probe_*.log` file next to the script.

## Building

```bash
flutter pub get
flutter test
flutter build apk --release --split-per-abi
# build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

Every push also builds the APKs on GitHub Actions (`.github/workflows/android.yml`). Download them
from the run's **Artifacts**.

The release build is signed with the debug key so you can sideload it. Add your own keystore in
`android/app/build.gradle.kts` before publishing it anywhere.

## Code layout

```
lib/
  protocol/pi30.dart        Axpert PI30: CRC, frames, QPIGS/QPIGS2/QPIRI/QPIWS/QFLAG parsers, setting commands
  protocol/pylontech.dart   Pylontech RS485: frame/checksum, analog (0x42), alarms (0x44), limits (0x92), info (0x51)
  transport/                TCP socket, USB (native), demo simulator
  services/                 Polling, command queue, history, config persistence
  ui/                       Dashboard, inverter, battery, settings, console
android/app/src/main/kotlin/.../MainActivity.kt
                            USB bridge: usb-serial-for-android for adapters, raw HID for the inverter USB port
```

## Notes and limits

- The VMIII Twin firmware variants differ slightly. If a setting is rejected (`NAK`), use the
  command console to see what the inverter accepts.
- PV2 values come from `QPIGS2`. If the inverter does not answer it, PV2 is hidden automatically.
- The app polls only while it is open. It does not run in the background.
