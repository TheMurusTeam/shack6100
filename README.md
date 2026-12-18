# Shack 6100

Native apps to use a **Xiegu X6100** running the **1KO125** firmware over the
network:

- **Shack 6100 for Mac** — Swift, AppKit, XIBs; macOS 15 or later.
- **Shack 6100 for iPad and iPhone** — one universal app, Swift, UIKit, XIBs;
  iPadOS 18 or later in landscape on the iPad, iOS 18 or later in portrait on
  the iPhone.

All of them talk to the radio's LAN server (the Icom-compatible protocol of the
firmware), show its scope and waterfall, play its receive audio and transmit
from the computer's microphone, and run the radio's own decoders on the
receive audio.

Website: https://www.murusfirewall.com/shack6100

## Download

Shack 6100 is a public beta on TestFlight, the same link for Mac, iPad and
iPhone: https://testflight.apple.com/join/Fvrp65hs (macOS v0.7, iOS v0.3).
Install Apple's free TestFlight app, then open the link.

## Features

- **The radio**: live spectrum and waterfall with the IARU band plan and
  DX Cluster spots; frequency, step, mode, filter (drawn, editable), AGC,
  ATU, preamp, attenuator, RF/AF gain, squelch, notch, NR, NB, TX power;
  analog S-meter with power, SWR and ALC; band memory; the radio's channel
  list (CHANNELS), with import and export of `channels.json`.
- **Receive audio**: jitter buffer, a declipper that rebuilds the samples the
  radio clips in hardware, neural noise reduction (AINR).
- **PHONE**: receive and transmit; broadcast scan with the EiBi schedule;
  DX Cluster, band activity, MUF, ionosphere and space weather panels.
- **Digital modes**: FT8/FT4/FT2 (with ADIF log and PSK Reporter map), RTTY,
  CW (receive), SSTV (receive and transmit, picture editor, callsign OCR),
  WEFAX, NAVTEX, DSC.
- Each app sets the radio up by itself (mode, filter, DSP).

## Requirements

- A Xiegu X6100 running **1KO125 v1.3 or later**:
  https://github.com/TheMurusTeam/x6100_gui/releases. Shack 6100 refuses to
  connect to other firmware: transmitting safely over the network, the
  filter, AGC, ATU and the "radio busy" pause need 1KO125's CAT extensions.
- The radio and the Mac, iPad or iPhone on the same local network. The radio's LAN
  server listens on UDP 50001 (control), 50002 (CI-V) and 50003 (audio).
- To build: Xcode 26 or later (the app icon is an Icon Composer `.icon`).

## Build

Open `Shack6100.xcodeproj`:

- **Shack6100Mac** scheme: the Mac app.
- **Shack6100iOS** scheme: the iPad and iPhone app.

The project also has a **Shack6100 Watch App** target (FT8 from the wrist,
paired with the iPhone). It is not embedded in the iOS app and is not
shipped.

To sign with your own certificate, pick your team in *Signing &
Capabilities* (and change the bundle identifier if Xcode asks). The first
connection triggers the system's *Local Network* permission prompt.

### iPad or iPhone with a free Apple account

A free Apple ID can install the app on your own iPad or iPhone from Xcode:
pick your Personal Team in *Signing & Capabilities*, give the target a bundle
identifier of your own, connect the device (or pair it over Wi-Fi) and run.
Apps signed with a free account stop opening after 7 days: run it from Xcode
again to renew it.

## Layout

```
Shack6100.xcodeproj       targets Shack6100Mac, Shack6100iOS and Shack6100 Watch App (folders synced with the targets)
X6100Kit/                 Swift package shared by the apps, no UI
  Sources/X6100Kit/       CI-V, LAN transport, audio, the Radio model, band plan, decoders' Swift side
  Sources/ShackCore/      the apps' shared logic: settings, sessions of each app (FT8, RTTY,
                          SSTV, WEFAX, NAVTEX, DSC, CW), channels, logs, scope display
  Sources/*Lib/           C/C++ libraries: decoders and networks (see THIRD_PARTY.md)
  Sources/WDSPDenoiser/   AINR with WDSP's NNR
  Sources/RNNoiseDenoiser/ AINR with RNNoise (alternative)
  Sources/x6100-cli/      command-line test client
  Tests/                  unit tests (with FakeX6100, a fake radio)
Mac/                      the Mac app: App, Panels (view controllers with their XIBs), Views
iPad/                     the iOS app on the iPad: App (also the iPhone's app delegate), Panels, Views
iPhone/                   the iOS app on the iPhone: its screens and the link with the Watch
Watch/                    the Apple Watch app (SwiftUI), not shipped
Shared/                   app icon, data, pictures and trained networks the apps bundle
Config/                   Info.plist keys (and the Mac's entitlements)
Tools/fake_x6100.py       fake radio for development
```

## Command-line tests

```sh
cd X6100Kit
swift test                                   # unit tests
swift run x6100-cli 192.168.1.50             # talk to the radio (with the app closed)
swift run x6100-cli 192.168.1.50 --freq 7074000 --mode USB-D --seconds 10
swift run x6100-cli 192.168.1.50 --record rx.wav --seconds 30
```

## Without the radio

`Tools/fake_x6100.py` imitates the firmware's network server (handshake,
CI-V commands, a synthetic scope with a few signals, receive audio with a
tone for each signal in the passband), so the apps can be developed without
the radio:

```sh
python3 Tools/fake_x6100.py     # then connect the app to 127.0.0.1
```

## Protocol notes

The LAN protocol was implemented from the firmware's own server
(`src/cat/lan/cat_lan.cpp`, `cat_lan_packets.h`) and CI-V handlers
(`src/cat/civ_processor.cpp`, `scope_streamer.cpp`) in
[TheMurusTeam/x6100_gui](https://github.com/TheMurusTeam/x6100_gui),
branch `1ko125`. No wfview code is used. The radio presents itself as an
IC-705 (CI-V address A4). 1KO125's own CAT extensions (`7E xx`, `1C 01`,
`16 12`) are documented in the firmware's repository.

## Contributing

Pull requests are closed for now. Bug reports and ideas are welcome in the
Issues.

## License

GPL v3, see [LICENSE](LICENSE), with the additional terms of
[LICENSE-ADDITIONAL-TERMS.md](LICENSE-ADDITIONAL-TERMS.md) (GPL v3 section
7): keep the attribution, mark modified versions as such, use another name
and icon, indemnification. © 2026 murus.it. Code by Hany El Imam.

The app icon and the Shack 6100 logo are © murus.it, all rights reserved,
and not covered by the GPL: a modified version must use its own.

Code and data by others keep their own licenses: see
[THIRD_PARTY.md](THIRD_PARTY.md).
