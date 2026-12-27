# ``ColourEngine``

Average the colours at the edges of a frame with Metal.

## Overview

A ``SamplingLayout`` describes the areas of the screen to read. A ``MetalColourSampler`` averages each area on the GPU in linear light, then applies brightness, saturation, gamma and smoothing.

```swift
let sampler = try MetalColourSampler(
    layout: .pairedBars(depth: 0.12, zonesPerBar: 6),
    adjustments: ColourAdjustments(saturation: 1.25)
)
let sample = try await sampler.sample(surface: surface, timestamp: seconds)
print(sample.colours)
```

Keep one sampler for the whole stream, because it holds the smoothing history. When frames stop arriving, call ``MetalColourSampler/settle(elapsed:)`` until ``MetalColourSampler/isSettled`` is true so the colours finish changing.

## Topics

### Sampling frames

- ``MetalColourSampler``
- ``ColourSample``
- ``SampledRGB``

### Choosing what to sample

- ``SamplingLayout``
- ``SamplingRegion``

### Adjusting colours

- ``ColourAdjustments``

### Handling errors

- ``ColourEngineError``
