# ``SyncEngine``

Keep one or more lights in step with a display.

## Overview

SyncEngine joins the other three libraries together. ``ScreenLightingSync`` captures a display once, samples its colours and sends them to each light at its own pace, with retries and cleanup.

```swift
let model = DreamViewModel.h6056
let configuration = try SyncConfiguration(
    displayID: display.id,
    deviceIP: "192.0.2.44",
    capture: DisplayCaptureConfiguration(),
    layout: model.samplingLayout(),
    adjustments: ColourAdjustments(),
    profile: model.capability(),
    mapping: model.mapping()
)
try await ScreenLightingSync(configuration: configuration).run()
```

The sync runs until its duration ends, capture stops or the task is cancelled. Each light is released before it returns.

## Topics

### Running a sync

- ``ScreenLightingSync``
- ``SyncConfiguration``

### Fitting the lights to the screen

- ``DreamViewOrientation``
- ``SegmentMapping``

### Following progress

- ``SyncEvent``
- ``SyncMetrics``

### Handling errors

- ``SyncError``
