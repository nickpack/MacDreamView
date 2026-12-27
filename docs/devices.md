# DreamView device profiles

MacDreamView keeps a small built-in catalog and uses the exact SKU from LAN discovery. The profile supplies the packet mode, output zone count and sampling layout. The initial orientation is a choice for the screen mapping and can be adjusted for the installation.

| SKU | Device | Zones | Evidence |
| --- | --- | --- | --- |
| H6056 | Flow Plus Light Bars | 12, six per bar | Verified on the MacDreamView reference installation. The [Govee Toolkit H6056 hardware record](https://github.com/damient/govee-toolkit/blob/main/devices/H6056.yaml) independently observed 12 LAN zones. |
| H6046 | RGBIC TV Light Bars | 20, ten per bar | Preview. [GLanSync's bar guide](https://glansync.com/guides/light-bars/) reports hardware confirmation of the two ten-zone blocks. The [SignalRGB Direct Connect guide](https://github.com/fu-raz/signalrgb-govee-direct-connect) reports ten positions per bar. |
| H6047 | RGBIC Gaming Light Bars | 20, ten per bar | Preview. [GLanSync's bar guide](https://glansync.com/guides/light-bars/) reports hardware confirmation of the two ten-zone blocks. |
| H6609 | Gaming Light Strip G1 | 10 around the display | Preview. [GLanSync's catalog](https://glansync.com/devices/) reports a hardware check, and [LeoSko's GoveeDreamView](https://github.com/LeoSko/GoveeDreamView/blob/main/Program.cs) documents the clockwise perimeter layout. |

The preview label means the underlying hardware evidence comes from another project and the device has yet to be exercised with MacDreamView. The reported firmware, local rendering behaviour and optimal send rate can vary. The [SignalRGB community encoder](https://github.com/RypperMan/signalrgb-govee-custom/blob/main/GoveeCustom.js) lists all four SKUs with discrete mode. Govee's [official DreamView compatibility list](https://desktop.govee.com/dreamview/devices) is a starting point for candidate SKUs. The community hardware reports supply the wire-level output counts and layouts.

## Adding a model

### 1. Collect the device details

With LAN Control enabled, use `govee discover` and `govee info --ip ADDRESS` to get the exact SKU and Wi-Fi firmware. Those commands work before the model is in the catalog. Use a hardware report or packet fixture to establish the number of independently addressable LAN zones, their order, and the frame format and colour mode. The [protocol notes](protocol.md) describe the supported formats.

### 2. Register the model

Add a static entry inside `DreamViewModel` in `Sources/GoveeKit/DreamViewModel.swift`. Use the SKU exactly as the device reports it. The existing H6046 entry illustrates a 20-zone pair of light bars.

```swift
public static let h6046 = Self(
    "H6046", name: "RGBIC TV Light Bars",
    primary: .init(segmentCount: 20, topology: .bars)
)
```

Add your new entry to `DreamViewModel.allCases`. Discovery, the menu's manual device picker, and `capture sync --model` use that list.

- Use `.bars` for two equal bars. The segment count is the total across both bars.
- Use `.perimeter(horizontalZones:)` for a clockwise strip. For example, 10 segments with four zones on each horizontal edge leaves one on each vertical edge. Both built-in layouts require an even segment count.
- The default wire format is `.dreamview` with `.discrete` colour mode. Set `format:` and `mode:` on the variant when the device evidence calls for a different combination. The `.legacy0E` format requires `.stretch`.
- The app uses the `primary` variant. Add a `compatibility` variant if the model has a second segment count that should be the diagnostic default. The H6056's app uses 12 zones and its diagnostics default to six. `capture sync --segments` can select either registered count.

For a different geometry or packet order, extend the layout and mapping in `Sources/SyncEngine/DreamViewLayout.swift`. Add a test with the expected region names and one-based packet order in `Tests/SyncEngineTests/DreamViewModelTests.swift`.

### 3. Run the tests and check the lights

Run `make test TEST_FLAGS='--filter DreamViewModelTests'`, then `make test`. The catalog tests exercise every registered variant and check that its sample regions, packet positions, and wire encoding agree. Run `make release` before using the hardware commands below.

Leave the entry in preview while hardware checks are pending. Set `isPreview: false` after confirming on the physical device that each zone can be controlled independently, the selected display maps to the expected positions, and streaming releases cleanly. Add the SKU, firmware, and observations to the table above. If you're working from external evidence, link to the report and keep the preview label.

## Layout controls

Use **Govee Device → Zone Layout** after selecting a device. Orientation settings are saved per device.

- The bar profiles start at the left bottom, go up the left bar, then go bottom to top on the right. Swap the bars if the controller sends its first block to the right. Flip either bar independently if its physical order is inverted.
- The H6609 starts at top-left and goes clockwise. Its screen samples are four along the top, one at the right, four along the bottom, and one at the left. Set **First Screen Zone** if the strip starts elsewhere and reverse its direction if needed. The top and bottom menu entries are numbered left to right.

## Testing another device

Keep one stream active per device. Stop menu bar sync before using a separate streaming diagnostic. The example uses the H6046 profile. Replace the address, display ID, SKU, and segment count with your own. `govee` takes the packet settings directly, while `capture sync` looks up the registered model.

```sh
govee=.build/release/govee
capture=.build/release/capture
ip=192.0.2.10
display_id=5
sku=H6046
segments=20

"$govee" discover
"$govee" info --ip "$ip"
"$govee" segments --ip "$ip" --count "$segments" --format dreamview --mode discrete --fps 15
"$govee" identify --ip "$ip" --count "$segments" --format dreamview --mode discrete --fps 15 --seconds 2
"$capture" list
"$capture" sync --display "$display_id" --ip "$ip" --model "$sku" --segments "$segments" --send-fps 15
```

- During `segments`, check that the zones show distinct colours at the same time. During `identify`, record where each one-based packet position lights up.
- During `sync`, move content near each edge of the selected display and verify the physical order. Let it run through a stream refresh, then press Ctrl-C and check that regular device control returns. Use the app's **Zone Layout** controls to account for how the lights are mounted.
- In the test report, include the SKU, Wi-Fi firmware, observed packet order, stable frame rate, and what happened on release. The send counters measure local UDP submission. Replace device IDs and local addresses with placeholders in public reports.
