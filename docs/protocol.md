# Govee LAN and DreamView protocol

## Evidence and scope

The five references below were reviewed as source or protocol documentation. The packet fixtures test the Swift implementation against that evidence. The project owner reported that all documented CLI checks worked on their H6056 Flow Plus, including the six-zone diagnostics, 30 Hz rainbow test, Ctrl-C, and explicit stop. The physical order was also confirmed on that installation. Firmware versions and detailed timing observations remain unrecorded.

| Reference | Findings used |
| --- | --- |
| [LeoSko/GoveeDreamView client](https://github.com/LeoSko/GoveeDreamView/blob/main/GoveeClient.cs#L479), MIT | Multicast discovery, explicit enable/release, computed frame length, and the author's observation that a tested strip needed time between release and another command. |
| [bochelork/govee_razer_led protocol notes](https://github.com/bochelork/govee_razer_led/blob/main/PROTOCOL.md), MIT | Independent envelope and checksum descriptions, discrete/stretch modes, and guidance on frame cadence and keepalive. Its [README](https://github.com/bochelork/govee_razer_led#supported-devices) lists H6056 among compatible devices. |
| [RypperMan/signalrgb-govee-custom](https://github.com/RypperMan/signalrgb-govee-custom/blob/main/GoveeCustom.js), no licence visible at repository root | Includes H6056 in the list using flag 0. Its DreamView encoder writes both length bytes. The same source shows an alternate fixed length and uses a periodic re-arm. |
| [wez/govee2mqtt LAN implementation](https://github.com/wez/govee2mqtt/blob/main/src/lan_api.rs) and [LAN notes](https://github.com/wez/govee2mqtt/blob/main/docs/LAN.md), MIT | Request/response schemas, fixed UDP ports, unicast scans, and sender-IP fallback. Its `ptReal` route has a different command and payload structure. |
| [LedFx Govee device](https://github.com/LedFx/LedFx/blob/main/ledfx/devices/govee.py), GPL-3.0 | Matching mode bytes, 30 Hz target, timing around enable, optional send-only operation. The [current sender dependency](https://pypi.org/project/ledfx-senders/0.7.0/) describes a computed length. Its [older sender documentation](https://pypi.org/project/ledfx-senders/0.2.0/) records the historical fixed FA variant. |

The Swift source is original. The upstream projects are credited for protocol observations and fixture provenance. No upstream code is bundled. LeoSko additionally credits [egold555's Govee reverse-engineering work](https://github.com/egold555/Govee-Reverse-Engineering).

## Discovery and regular LAN commands

| Operation | Destination | JSON inside `msg` |
| --- | --- | --- |
| Discovery | `239.255.255.250:4001` or device IPv4 port `4001` | `"cmd":"scan","data":{"account_topic":"reserve"}` |
| Status | Device IPv4 port `4003` | `"cmd":"devStatus","data":{}` |
| Power | Device IPv4 port `4003` | `"cmd":"turn","data":{"value":1}` (0 for off) |
| Whole-device RGB | Device IPv4 port `4003` | `"cmd":"colorwc","data":{"color":{"r":255,"g":0,"b":0},"colorTemInKelvin":0}` |

Bind local UDP port **4002** before sending discovery or status requests. Responses are unicast to that fixed destination port. The device's UDP source port may vary. The client logs it and correlates direct requests by sender IPv4 and command. The devices join the multicast group to receive scans. The client transmits the query using the OS-selected IPv4 multicast route and receives unicast replies, so it does not join the group. GoveeKit uses nonblocking BSD datagram sockets for both paths so the same transport can send multicast and receive on a fixed local port. Direct writes use a separate ephemeral socket and can run without holding port 4002.

A scan response reports a device ID, SKU, IP and optionally hardware and firmware versions. Some firmware omits the IP, so the client uses the source IPv4 when the advertised address is missing or unusable. Discovery deduplicates by device ID. Requests are sent up to three times, 300 ms apart, while waiting for replies. The menu bar app also scans the saved addresses directly. Status reports power, brightness, RGB and colour temperature. The two queries in `info` are independent and partial results are possible. [Missing-IP reports](https://github.com/wez/govee2mqtt/issues/437)

## Real-time streaming

Send one UTF-8 JSON envelope per UDP datagram to the device on port 4003. The `pt` string contains standard base64.

```json
{"msg":{"cmd":"razer","data":{"pt":"uwABsQEK"}}}
```

| Action | Binary bytes in hex | Base64 |
| --- | --- | --- |
| Enable | `BB 00 01 B1 01 0A` | `uwABsQEK` |
| Disable | `BB 00 01 B1 00 0B` | `uwABsQAL` |

The computed-length colour frame is:

```text
BB LEN_HI LEN_LO B0 MODE COUNT R1 G1 B1 ... RN GN BN XOR
```

- The big-endian length is `2 + 3 × COUNT`. It covers mode, count and RGB bytes. For six colours it is `00 14`, and for ten it is `00 20`. Both follow from the triplet count.
- Mode `00` selects discrete zones. Mode `01` requests stretching or interpolation, with the resulting rendering determined by firmware.
- The count field allows 1–255 triplets in the codec. Firmware determines the supported count and physical assignment. Counts above 84 require a nonzero high length byte in computed-length mode.
- XOR every preceding byte, including the length and opcode, to obtain the last byte. XOR across the complete valid packet is zero. This checksum detects some corruption.
- For the six diagnostic colours red, yellow, green, cyan, blue and magenta, the discrete fixture ends in `E6`. Its base64 is `uwAUsAAG/wAA//8AAP8AAP//AAD//wD/5g==`. This fixture is derived from the reference encoder rules and has no H6056 capture provenance.

The CLI also exposes explicit compatibility overrides `legacy-fa` (`00 FA` length, configurable mode) and `legacy-0e` (`00 0E` length, mode `01`). The fixed bytes are preserved even when they differ from the actual payload length. A device may ignore the frame or render it differently. There is no automatic downgrade or evidence yet that either override is needed for the H6056.

## Session timing and hardware unknowns

- The CLI sends power on, waits 100 ms and sends enable before transmitting frames. The 100 ms delay is a diagnostic starting point informed by LeoSko and LedFx. The device keeps its configured brightness. The reference clients also show sequences that set brightness explicitly.
- The CLI sends at up to 30 Hz by default and exposes 1–60 Hz for testing. Late sends produce no frame backlog. Finite rainbow runs report local send counts and average cadence. UDP provides no device acknowledgement for these frames, so send cadence and rendered cadence can differ.
- The session repeats the enable packet on a frame when 30 seconds have passed since the previous enable. bochelork reports about a minute of idle timeout with 30–45 second re-enables. SignalRGB reasserts power and enable every four seconds by default to recover from interruptions. Actual timeout and recovery behavior on H6056 remain unmeasured.
- Normal completion, handled errors after an enable attempt, and SIGINT/SIGTERM cancellation attempt a release. The disable packet is sent three times, 25 ms apart, because UDP can lose it. Release does not send power off or restore a saved scene. The resulting visible state depends on firmware. The LeoSko client waits 150 ms before subsequent control after release on its test device. Leave a short pause during manual checks. The menu bar app waits 200 ms after release before it restores the earlier colour or turns a light off. This delay is untested on hardware.
- The owner report supports the six-zone discrete profile on the reference unit. Maximum rendered rate, idle expiry, and the visible scene after release remain unrecorded.
- The app and `capture sync` send B1 enable about every 30 seconds, immediately followed by the latest colours. Each sender wakes at its own refresh deadline, including when the display is static. The earlier 10-second refresh included a power-on command. The owner confirmed that the brief red fallback stopped after switching to the enable-only refresh. The test changed both the cadence and the commands, so the exact cause remains unknown. The CLI logs successful refresh submissions for comparison with visible behaviour. The IP is fixed for the run and there is no per-frame acknowledgement.

## H6056 reference installation segment order

From the viewer's position, the left bar lights first, then the right. Each bar runs bottom to top.

| Packet index (1-based) | Screen zone |
| --- | --- |
| 1 | Left bottom |
| 2 | Left middle |
| 3 | Left top |
| 4 | Right bottom |
| 5 | Right middle |
| 6 | Right top |

The sampler emits left top/middle/bottom, then right top/middle/bottom. For this installation, reverse the three colours within each bar when converting sampling order to packet order. Mounting orientation and left/right placement can differ on other installations.

The reference installation also renders 12 independently controlled zones over the same LAN stream. Packet indices 1–6 climb the left bar and 7–12 climb the right bar. The [Govee Toolkit H6056 hardware record](https://github.com/damient/govee-toolkit/blob/main/devices/H6056.yaml) reports the same result on a separate unit. The first local 12-zone run flashed while menu bar sync was active. Repeating it with menu bar sync stopped produced the expected sequence. Use one active stream per device when verifying a layout.

The [device catalog](devices.md) records sources and test status for the additional profiles.
