# SDRplay RSPduo driver

The RSPduo is the reference receiver for open-SIGINT-station. This page says
how the driver is built, how to set it up on a Mac, and how to check it
against the hardware.

## How it is built

The SDRplay API is proprietary, so neither its headers nor its library are in
this repository.

- `Sources/CSDRplayShim` is a small C interface written for this project
  (`oss_sdrplay.h`). It is compiled against the SDRplay API headers only when
  they are installed in `/usr/local/include`, and it loads the API library
  with `dlopen` at run time. Nothing links against the library.
- Without the headers (CI, Linux, a Mac without the API) the shim builds as a
  stub, and the driver reports "made without the SDRplay API". Everything
  else, including the simulated receiver, still works.
- `Sources/SIGINTSDRplay` is the Swift driver: `SDRplayDriver` finds
  receivers and `SDRplayReceiver` streams from one through the app's
  `ReceiverSource` interface. Driver isolation: only these two targets touch the
  API (see CONTRIBUTING.md).
- The macOS app's hardened runtime normally refuses libraries signed by
  another developer, so `Config/OpenSIGINTStation-macOS.entitlements`
  allows the SDRplay-signed library to load.

The shim follows the
[SDRplay API Specification v3](https://www.sdrplay.com/docs/SDRplay_API_Specification_v3.pdf).
It checks that the installed API's version matches the headers the app was
built with, and refuses to run if not, because the parameter structures
would be misread.

## When the samples stop

After 3 s without samples the app restarts the stream by itself. A gap does
not say whether the SDRplay service is well, and a service that has gone bad
makes the SDRplay library write past its own list and crash. So the app first
starts itself a second time, without a window (`--check-sdrplay-service`), and
that process connects to the service and lists the receivers. If it gets sound
answers within 5 s, the app connects again and carries on. If it fails, hangs
or crashes, the app leaves the library alone and says how to restart the
service. The Restart button then checks again, so the app can stay open.

## What the driver supports

| Setting | How to set it |
| --- | --- |
| Single tuner, 2 to 10.66 MS/s | mode `single tuner`, input `Tuner 1 50 ohm`, `Tuner 1 Hi-Z` or `Tuner 2 50 ohm` |
| Dual tuner, two 2 MS/s streams | mode `dual tuner`; channel 0 on a tuner 1 input, channel 1 on `Tuner 2 50 ohm` |
| Hi-Z input (1 kHz to 30 MHz) | input `Tuner 1 Hi-Z` |
| Fixed gain, AGC off (A-05) | `GainSetting.fixed(dB:)` is the IF gain reduction, 20 to 59 dB |
| LNA state | driver option `sdrplay.lnaState` (0 is the most gain) |
| IF filter | the widest that fits the sample rate; override with `sdrplay.bandwidthKHz` |
| Bias-T on tuner 2, notches | `sdrplay.biasT`, `sdrplay.rfNotch`, `sdrplay.dabNotch`, `sdrplay.amNotch` |

Frequency, gain, AGC, input port, notches and bias-T change while
streaming. Changing the mode, sample rate or filter restarts the stream,
which shows as a jump in the sample index. Dropped samples (from the API's
sample counter) show the same way, so the recorder and the measurements can
tell. Overloads are reported per channel.

In dual-tuner mode the ADCs run at 6 MHz with a 1.62 MHz low IF and the API
decimates to 2 MS/s per tuner with the 1.536 MHz IF filter. The reference
offset from a WWV calibration is corrected in software, so the hardware runs
uncorrected and recordings match their receiver profile.

## Setting up a Mac

1. Install the SDRplay API for macOS from
   [sdrplay.com/api](https://www.sdrplay.com/api/). It puts the headers in
   `/usr/local/include`, the library in `/usr/local/lib` and starts the API
   service.
2. Clean the build so the shim is recompiled with the headers: in Xcode,
   Product > Clean Build Folder; from the command line, delete
   `Packages/OpenSIGINTKit/.build`.
3. Check it sees the receiver: `Tools/sigint-rx list`.

## Hardware check (Phase 1 gate, part 1)

With the random wire on the Hi-Z input:

```
Tools/sigint-rx stream --frequency 10e6 --input hiz --seconds 10
```

Expect about 2.000 MS/s each second, no gaps, and a peak at or very near
10.000000 MHz when WWV is audible. Then:

- `--rate 6e6` and `--rate 10e6`: the rate should keep up; a few gaps at
  10 MS/s point to USB limits.
- `--dual 145e6 --input hiz` (whip on tuner 2): two channels at 2 MS/s.
- Raise the gain (`--gain-reduction 20 --lna 0`) until an overload message
  appears, to check overload reporting.
- `--agc`: a warning that measurements need fixed gain.

The same run with `--simulated` shows what a working result looks like
without hardware.
