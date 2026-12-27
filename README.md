# MacDreamView

MacDreamView is a stupid simple native macOS menu bar app that matches your Govee lights to what's on your screen.

I looked at the available options for doing this on a Mac, and the only seemingly viable one couldn't make its mind up if it was free or premium. That didn't work for me. This is nowhere near as full featured as its alternatives, but does exactly what I need it to do.

Everything happens on your Mac and your local network. There's no account, and your screen is never recorded to disk or sent anywhere. The lights only receive colours.

## What you need

- A Mac running macOS 14 or later. The installer needs Apple Silicon.
- A supported Govee light on the same network as your Mac.
- The Govee Home app on your phone, to switch on LAN Control.

| Light | Status |
| --- | --- |
| H6056 Flow Plus Light Bars | Tested. These are the ones I own. |
| H6046 RGBIC TV Light Bars | Preview |
| H6047 RGBIC Gaming Light Bars | Preview |
| H6609 Gaming Light Strip G1 | Preview |

Preview lights are set up from other people's published findings, and I haven't been able to test them myself. The [device catalog](docs/devices.md) has the details and explains how to add another light.

## Set up

### 1. Turn on LAN Control

In Govee Home, open your light, go to its settings and turn on **LAN Control**. If the option is missing, check for a firmware update for the light.

### 2. Install the app

Download the `.pkg` installer from this project's **Releases** page on GitHub and open it.

The installer isn't notarised by Apple, so macOS will probably block it the first time. If you're happy to continue, close the warning, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

The app goes in your Applications folder. The installer also adds two command-line tools, `capture` and `govee`, which you can ignore unless you're testing a light.

### 3. Choose your monitor and lights

Open MacDreamView. It has no Dock icon or window. Look for a small monitor with a light on either side in the menu bar at the top of the screen.

1. If macOS asks to find devices on your local network, click **Allow**.
2. Click the icon and choose your screen under **Monitor**.
3. Choose one or more lights under **Govee Device**.

If your light isn't listed, use **Connect by IP Address…**. You can usually find the address in your router's list of devices.

### 4. Allow screen access

macOS asks for permission once you've chosen a monitor and a light. The app needs it to see the colours on your screen.

1. Click **Open System Settings** when macOS asks. If you missed it, choose **Monitor → Allow Screen Recording…** from the MacDreamView menu.
2. Under **Privacy & Security**, open **Screen & System Audio Recording**. On macOS 14 it's called **Screen Recording**.
3. Turn on **MacDreamView**.
4. Quit MacDreamView from its menu and open it again.

macOS calls this "recording", but MacDreamView only works out average colours around the edges of the screen. It doesn't capture audio or save any pictures. Newer versions of macOS may ask you to confirm the permission again from time to time.

Your lights should now follow the screen. The app remembers your choices for next time.

## Everyday use

- **Pause Sync** stops the lights without losing your choices. **Resume Sync** starts them again.
- **Govee Device → Zone Layout** fixes colours that appear on the wrong side or upside down.
- **Quit MacDreamView** stops sync and hands the lights back.

These options are under **Settings** and apply to all your lights:

| Setting | What it does |
| --- | --- |
| Brightness, Saturation | Makes the colours brighter, dimmer, stronger or softer. |
| Smoothing | Higher values fade more gently. Lower values react faster. |
| Edge Depth | How far in from the edge of the screen to look for colours. |
| Ignore Black Bars | Matches the edges of the film instead of the black bars around it. Takes about two seconds to start. |
| Turn Off Lights When Display Sleeps | Also applies when you lock the screen, switch user or put the Mac to sleep. Sync starts again when you return. |
| Restore Lights When Sync Stops | Puts back the colour your lights had before. Scenes may not come back, because the lights don't report them. |
| Launch at Login | Opens MacDreamView when you log in. |

## If something isn't working

**There's an "Allow Screen Recording…" item in the Monitor menu**

The app doesn't have screen access yet. Follow step 4 above, and remember to quit and reopen the app.

**Screen access is on, but the app still asks for it**

This can happen after an update, because macOS treats the new version as a different app. In the same System Settings list, select **MacDreamView** and remove it with the **−** button. Reopen the app and allow access again.

**My light isn't found**

- Check that it has power and that LAN Control is on in Govee Home.
- Check that the Mac and the light are on the same network. Guest networks often keep devices apart.
- On macOS 15 or later, check that MacDreamView is on under **System Settings → Privacy & Security → Local Network**.
- Choose **Govee Device → Refresh Devices**, or connect by IP address.
- Close other apps that control Govee lights over the network, as only one can listen for replies at a time.

**The lights flash or show the wrong colours**

Make sure nothing else is streaming to the same light, such as another Govee sync app. If the colours are right but in the wrong places, use **Zone Layout**.

**Sync stopped**

The app tries again by itself after most problems, such as a light losing its connection. If it doesn't recover, look for **Sync Error…** or **Device Errors…** under **Govee Device**, then choose **Retry Sync**. If you stopped screen sharing from the macOS menu bar, the app waits for you to start it again.

**The lights are stuck after a crash**

Open the app and quit it again, or turn the light off and on.

If you're still stuck, open an issue on GitHub. The [contributor guide](CONTRIBUTING.md) lists what to include.

## Build the app yourself

You'll need a Swift 6 toolchain, which comes with current versions of Xcode.

```sh
make app
open .build/MacDreamView.app
```

macOS ties screen access to the app's signature, which changes with every build by default. To avoid granting access each time, sign with a certificate from your keychain. A self-signed code signing certificate made with Keychain Access will do.

```sh
make app CODESIGN_IDENTITY="Certificate name"
```

## Build and test

Use macOS 14 or later and a Swift 6 toolchain. The Swift package has no external dependencies.

```sh
make build
make test
make release
.build/release/govee --help
.build/release/capture --help
```

The package exports `GoveeKit` for independent LAN control, `CaptureKit` for monitor selection and frame delivery, and `ColourEngine` for Metal sampling.

Run `make coverage` to run the suite and print LLVM line coverage across all Swift sources, including the app and both CLI executables. The target prints the path to `full-source-summary.json` beside SwiftPM’s coverage profile.

Run `make clean` to remove `.build`, including compiled products, the app bundle, installers, coverage reports, and generated documentation. Custom output directories outside `.build` are managed separately.

On a macOS CI runner, run `make ci` to collect coverage, build the release products, and package and verify the ad hoc signed app. Set `SWIFTPM_FLAGS` to pass options to SwiftPM, `TEST_FLAGS` to pass options to the test run, or `APP_BUNDLE` to change the bundle output path.

Run `MACDREAMVIEW_TEST_IOSURFACE=1 make coverage` from a Mac session with IOSurface access to include the surface-backed frame test. The Metal sampling test runs when a Metal device is available. LAN tests use simulated devices. Set `MACDREAMVIEW_TEST_UDP=1` to also test real BSD sockets over localhost. Neither covers physical light response.

With Screen Recording already allowed, set `MACDREAMVIEW_TEST_DISPLAY_ID` to an ID from `capture list` to include the live display capture test. Move a window on the selected display if it stays static.

The [command-line tools guide](docs/diagnostics.md) covers testing capture, colours and lights by hand. The [protocol notes](docs/protocol.md) describe how the app talks to the lights.

## Contributing

See the [contributor guide](CONTRIBUTING.md) for development, test, and issue reporting instructions.

## Author

[Nikki James Pack](https://github.com/nickpack)

## Licence

Original project code is available under the [MIT licence](LICENSE).

MacDreamView is an independent project. It is not affiliated with or endorsed by Govee.
