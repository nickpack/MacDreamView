# ``CaptureKit``

Choose a display and receive its frames.

## Overview

CaptureKit wraps ScreenCaptureKit. It delivers SDR sRGB frames backed by an IOSurface, so they can go straight to Metal without being copied.

```swift
guard await ScreenRecordingPermission.request(),
      let display = await CaptureDisplays.connected().first else { return }

try await DisplayCapture.run(displayID: display.id, configuration: .init(framesPerSecond: 30)) { frames in
    for try await frame in frames {
        print(frame.width, frame.height)
    }
}
```

Listing displays needs no permission. Capturing one needs Screen Recording access, and macOS may need the app to be reopened after it's granted. A display that isn't changing may send no frames. If your code falls behind, it receives the newest frame and older ones are dropped.

## Topics

### Choosing a display

- ``CaptureDisplays``
- ``CaptureDisplay``
- ``ScreenRecordingPermission``

### Capturing frames

- ``DisplayCapture``
- ``DisplayCaptureConfiguration``
- ``CapturedFrame``

### Handling errors

- ``DisplayCaptureError``
