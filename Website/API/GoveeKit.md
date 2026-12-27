# ``GoveeKit``

Find and control Govee lights over the local network.

## Overview

GoveeKit speaks the Govee LAN protocol over IPv4 UDP. It needs no account or internet connection, and it works without the rest of MacDreamView. **LAN Control** has to be on for each light in the Govee Home app.

Find the lights on your network, then stream colours to one of them:

```swift
let client = GoveeClient()
for device in try await client.discover() {
    print(device.sku, device.ip)
}

let profile = try DreamViewModel.h6056.capability()
let session = try client.streamingSession(ip: "192.0.2.44", profile: profile)
try await session.run { session in
    let red = Array(repeating: RGB(255, 0, 0), count: profile.segmentCount)
    try await session.sendColours(red)
    try await Task.sleep(for: .seconds(5))
}
```

The session turns the light on, and releases it when the closure returns, throws or is cancelled. UDP gives no confirmation, so a successful send means only that macOS accepted the packet.

## Topics

### Controlling lights

- ``GoveeClient``
- ``GoveeStreamingSession``
- ``RGB``

### Reading device details

- ``GoveeDevice``
- ``GoveeStatus``
- ``GoveeDeviceInfo``

### Describing supported models

- ``DreamViewModel``
- ``DreamViewVariant``
- ``DreamViewTopology``
- ``GoveeCapabilityProfile``

### Working with packets

- ``GoveeLAN``
- ``RazerPacket``
- ``RazerFrameFormat``
- ``RazerColourMode``

### Handling errors

- ``GoveeError``
