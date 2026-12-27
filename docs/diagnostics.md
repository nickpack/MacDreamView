# Command-line tools and hardware checks

Use `capture` and `govee` to test screen capture and lights without the menu bar app, or to gather details for a new device. For everyday use, see the [setup guide](../README.md).

## Synchronise the H6056 with a monitor

Run from the desktop terminal after granting Screen Recording access. Set `display_id` to the ID from `capture list` and `ip` to your device’s LAN address. The values below are examples.

```sh
make release
.build/release/capture list
display_id=12345
ip=192.0.2.44
.build/release/capture sync --display "$display_id" --ip "$ip" --seconds 30
```

To match the menu bar app, pass `--segments 12`. The CLI defaults to the original six-zone layout. Packet order goes bottom to top on the left bar, then bottom to top on the right. If you mount the bars differently, pass `--map` with one logical zone per packet position. Logical indices run top to bottom on the left edge, then top to bottom on the right edge. For 12 zones the reference mapping is `--map 6,5,4,3,2,1,12,11,10,9,8,7`. For six zones it is `--map 3,2,1,6,5,4`.

Before a CLI sync or streaming diagnostic, uncheck that light in the running MacDreamView app or choose **No Devices**. Stop other active streams to the same device. Concurrent streams can overwrite each other's frames and cause visible flashing.

Capture and transmission default to 30 FPS. Use `--fps` for capture and `--send-fps` for the UDP cap. The pipeline keeps one unread capture frame and one pending colour sample, so overload replaces older work instead of accumulating delay. All sampling options also work with `sync`.

Omit `--seconds` for a continuous run. Normal completion, Ctrl-C and display loss attempt to release streaming mode. The bars remain powered and the firmware determines the visible state after release. The sender logs an enable-only refresh about every 30 seconds, followed immediately by the latest colours. Power-on is sent when starting a session or retrying after a reported transport failure. In the CLI, reported transient UDP errors trigger up to three retries with 1, 2 and 4 second delays. Successful UDP sends confirm local submission only. If the device changes address, relaunch with the new IP.

For the hardware check, play moving content at the edges of the selected monitor. Verify the left and right bars follow the expected zones, then check Ctrl-C and a device power cycle during a continuous run. If normal control does not return after shutdown, run `.build/release/govee stop --ip "$ip"` once the device is reachable.

The summary reports sampled frames, UDP sends, replaced pending samples, replays, mean GPU time and callback-to-UDP latency. Replayed colours are excluded from the latency figures. Frame drops inside ScreenCaptureKit are outside the replacement count. To record process CPU and peak resident memory during a representative run, use:

```sh
/usr/bin/time -l .build/release/capture sync --display "$display_id" --ip "$ip" --seconds 60
```

To measure visible end-to-end latency, record the matching monitor edge and bar together in slow motion while the edge alternates between contrasting colours. Divide the number of recording frames between the screen and bar transitions by the recording frame rate. Keep this result separate from callback-to-UDP timing.

## Test display capture

Run from a terminal in your logged-in macOS desktop session.

```sh
capture=.build/release/capture
"$capture" list
"$capture" permission
"$capture" run --display 12345 --fps 30 --seconds 10
```

Replace `12345` with the ID next to the centre monitor. The list shows display names, desktop coordinates, and which display is primary. If macOS asks for Screen Recording access, grant it in **System Settings → Privacy & Security** for the app or terminal listed there, then relaunch it and rerun the command. Listing displays works independently of that grant.

- Play moving content on the selected display. The diagnostic prints the ID and pixel dimensions of the first complete frame and reports delivered frames per second. A static desktop can produce few complete frames. Test with the centre monitor selected and another display marked primary.
- For a disconnect test, omit `--seconds` and unplug the selected monitor while capture runs. Expect the diagnostic to exit and report that display as disconnected. Reconnect it, rerun `capture list`, and select its current ID. Mirrored outputs can appear as one logical screen.
- Press Ctrl-C to stop an ongoing test. The diagnostic closes the stream before exiting. The longest output edge defaults to 1920 pixels. Use `--max-dimension` to test another cap.

The diagnostic keeps one unread frame, replacing it with the newest complete frame if the consumer falls behind. Frame delivery preserves the ScreenCaptureKit IOSurface and performs no CPU pixel readback. No frames are written to disk. The reported rate measures complete frames delivered to the CLI, and does not measure GPU usage or end-to-end lighting latency. [Apple ScreenCaptureKit documentation](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)

## Test Metal colour sampling

```sh
make test TEST_FLAGS="--filter metalReducesSixZonesAndAveragesInLinearLight"
.build/release/capture run --display 12345 --sample --fps 30 --seconds 15 --smoothing 0
```

The automated GPU test uses a synthetic BGRA IOSurface and runs when Metal is available. It checks the six logical zones and a black/white mixture that should average to sRGB `#BCBCBC`. For a live check, show [the six-colour pattern](six-zone-pattern.png) on the selected display so its colours reach the sampled screen edges. The image is 16:9. Borders, letterboxing and visible controls can change the measurements. Move into or out of full screen during capture to generate complete frames.

| Screen position | Expected RGB |
| --- | --- |
| Left top, middle, bottom | `#FF0000`, `#00FF00`, `#0000FF` |
| Right top, middle, bottom | `#FFFF00`, `#00FFFF`, `#FF00FF` |

The default layout samples the outermost 12% of each edge, divided vertically into thirds. Use `--edge-depth` to change the fraction. The library also accepts custom normalized rectangles. Each region samples a grid of up to 32 by 32 points. Metal reads the BGRA surface directly, converts sRGB samples to linear light, and returns one RGB average per region to the CPU. The stream requests SDR sRGB. The menu bar app can also skip black bars around a film. HDR handling is future work. [Apple Metal IOSurface texture API](https://developer.apple.com/documentation/metal/mtldevice/maketexture(descriptor:iosurface:plane:))

Brightness and saturation operate in linear light. Smoothing defaults to a 0.1-second time constant. Gamma applies an output exponent and black level zeroes colours whose strongest adjusted channel falls at or below the cutoff. See `capture --help` for ranges. To measure cadence and timing, run with changing content on the selected display. The diagnostic reports average GPU command time when available and average wall time from encoding through GPU completion and CPU adjustments. These figures exclude capture, Metal setup, IOSurface texture creation, and lighting transmission. [Apple Metal GPU command timing](https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpustarttime)

## Test the H6056

Enable LAN Control for the bars in Govee Home and connect the Mac to a network that can reach the device. Close other active streaming clients and any local service bound to UDP port 4002. Allow local network access if macOS prompts for it. Use a brightness that makes all zones visible.

Run the release binary directly so Ctrl-C reaches the diagnostic process. In the commands below, set `ip` to the device's address from discovery, the router's client list or the device settings.

```sh
govee=.build/release/govee
"$govee" discover -v
ip=192.0.2.44
"$govee" discover --ip "$ip" -v
"$govee" info --ip "$ip" -v
```

Multicast discovery should list the H6056 and its address. Direct discovery tests a unicast scan. `info` should show model and firmware from the scan reply and power, brightness and colour from the status reply. Some firmware answers only one query. Direct power, colour and streaming are available even when discovery or the reply port fails.

| Command | Expected observation |
| --- | --- |
| `"$govee" power --ip "$ip" on` | Both bars turn on. |
| `"$govee" colour --ip "$ip" --rgb FF0000` | Both powered bars show solid red. |
| `"$govee" power --ip "$ip" off` | Both bars turn off. |
| `"$govee" segments --ip "$ip" --count 6 -v` | The CLI powers on the bars. Look for red, yellow, green, cyan, blue and magenta simultaneously for six seconds. The colour list follows packet order. |
| `"$govee" identify --ip "$ip" --count 6 --seconds 2` | One logical zone is white while the other five are black. Write down the physical position for each numbered step. |
| `"$govee" rainbow --ip "$ip" --count 6 --fps 30 --seconds 60` | Colours cycle across all zones for a minute. Note stalls, flicker or drops, especially around the 30-second re-enable. The final rate is the sender's rate. |
| `"$govee" rainbow --ip "$ip" --count 6 -v` | Start the animation, then press Ctrl-C. Check that the log ends with the B1 disable bytes and the animation stops. |
| `"$govee" stop --ip "$ip" -v` | Sends B1 disable directly. After a brief pause, try a power or whole-device colour command and check that normal control works. |

Use `--help` for the frame-format and mode overrides. When discovery fails, check local network permissions and whether VLAN routing or Wi-Fi client isolation blocks UDP 4001–4003. A successful send confirms local submission of the datagram. Physical response is the test of device acceptance. If a stream loses connectivity during shutdown, rerun `stop` after the device is reachable.

## Hardware results to record

For a new device or firmware version, record the firmware from `info`, whether multicast and direct commands worked, the six-colour result, and the index-to-position mapping for left/right and top/middle/bottom. Include the tested rate, visual stability over 60 seconds, and what happened after Ctrl-C and explicit `stop`. For a failure, include the relevant `-v` output with device IDs redacted if desired. The reference installation's hardware checks and [segment order](protocol.md#h6056-reference-installation-segment-order) are confirmed. Its firmware versions remain unrecorded.

See [docs/protocol.md](protocol.md) for wire formats, fixture provenance and upstream references.
