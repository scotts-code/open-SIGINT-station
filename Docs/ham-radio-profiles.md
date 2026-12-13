# Amateur radio receiver profiles

open-SIGINT-station works with any receiver. Every receiver comes with a
capability profile (`ReceiverProfile` in `SIGINTProfiles`), and the
measurement engine works out each uncertainty from that profile. The SDRplay
RSPduo is the reference receiver. This page covers the library of profiles
for amateur transceivers and receivers that can send I/Q to a computer. The
profiles are in
`Packages/OpenSIGINTKit/Sources/SIGINTProfiles/HamRadioProfiles.swift`.
`ReceiverProfile.builtInLibrary` lists all of them, and
`ReceiverProfile.builtIn(id:)` finds one by its id.

**None of these radios has a driver yet.** The profiles let you plan a
measurement and check settings now. Each driver is listed as a future item in
[future features](future-features.md).

## What a library profile adds

Three optional fields were added to `ReceiverProfile` for these profiles.
Profiles saved before this change still load, because the new fields are
optional.

- `iqInterfaces` says how the I/Q gets to the computer: USB bulk, an analog
  sound card input, an IF output that needs a separate digitizer, or the
  network. It also gives the sample format and control channel where they are
  known, and a driver status: planned, or waiting for the manufacturer to
  publish documentation.
- `sources` lists the documents each figure comes from.
- `uncertainValues` names every figure that is assumed rather than published.
  Treat limits that come from those figures as provisional until a
  calibration run (requirement R-03) replaces them.

These limits come from the profile, as they do for every receiver:

- The **reference accuracy** sets the frequency error. A WWV calibration
  replaces it, the same way it does for the RSPduo.
- The **sample rate and usable bandwidth** set resolution and the widest
  signal that can be measured.
- The **nominal bits** set the quantization-limited dynamic range.

On these radios the I/Q is usually decimated from a much faster ADC. So the
real dynamic range is often better than the ADC bits suggest, and
`measuredENOB` is the place to record a measured value.

## The profiles

| Profile id | Radio | How I/Q is delivered | Rates | Usable bandwidth | Reference |
|------------|-------|----------------------|-------|------------------|-----------|
| `icom-ic-7610` | Icom IC-7610 | USB 3 bulk on the USB 2 port, 16-bit | 1.92 MS/s fixed | 1.66 MHz | 0.5 ppm, 10 MHz in |
| `icom-ic-7760` | Icom IC-7760 | USB 3 bulk (FTDI D3XX) | 1.92 MS/s (others unconfirmed) | 1.66 MHz | 0.5 ppm, 10 MHz in |
| `icom-ic-r8600` | Icom IC-R8600 (receiver) | USB bulk on I/Q OUT, 16 or 24-bit | 0.24 to 5.12 MS/s | about 85% of rate | 0.5 ppm at 25 C, 10 MHz in/out |
| `elecraft-kx3` | Elecraft KX3 | Analog RX I/Q jack into a sound card | 48, 96, 192 kHz | sound card | not published (5 ppm assumed) |
| `elecraft-k3-if-out` | Elecraft K3, K3S | IF output (about 8.215 MHz) into an external I/Q digitizer | set by the digitizer | set by the digitizer | 5 ppm (1 ppm option), 10 MHz in with K3EXREF |
| `elecraft-k4` | Elecraft K4, K4D, K4HD | Ethernet I/Q, announced but not yet documented | not published | not published | 0.1 ppm typical, 10 MHz in |
| `flexradio-flex-6400` | FLEX-6400, 6400M | DAX IQ, VITA-49 over UDP | 24, 48, 96, 192 kHz | about 90% assumed | 0.5 ppm TCXO, GPSDO option, 10 MHz in |
| `flexradio-flex-6600` | FLEX-6600, 6600M | DAX IQ | 24 to 192 kHz, 4 channels | about 90% assumed | 0.5 ppm TCXO, GPSDO option, 10 MHz in |
| `flexradio-flex-6700` | FLEX-6700 | DAX IQ | 24 to 192 kHz, 4 channels | about 90% assumed | 0.02 ppm OCXO |
| `flexradio-flex-8400` | FLEX-8400, 8400M | DAX IQ | 24 to 192 kHz, 2 channels | about 90% assumed | 0.5 ppm TCXO, GPSDO option, 10 MHz in |
| `flexradio-flex-8600` | FLEX-8600, 8600M | DAX IQ | 24 to 192 kHz, 4 channels | about 90% assumed | 0.5 ppm TCXO, GPSDO option, 10 MHz in |
| `flexradio-aurora-au-520` | Aurora AU-520, AU-520M | DAX IQ | 24 to 192 kHz, 4 channels | about 90% assumed | 0.5 ppm TCXO, 0.001 ppm GNSS locked, 10 MHz in |

Each profile's notes give its coverage and a published noise floor (MDS)
where one exists. The radio makers don't publish noise figures for these
radios, so `noiseFigureDB` is empty in every one.

### Notes by maker

**Icom.** The IC-7610 and IC-7760 send I/Q from the main or the sub receiver
over a USB 3 FTDI FT60x bridge. The IC-7610 always sends 16-bit samples at
1.92 MS/s. Icom's own software is Windows only, but a Linux user has read the
IC-7610 stream with FTDI's D3XX library, so it works away from Windows too.
The IC-R8600 is a receiver, not a transceiver. It has the widest I/Q of any
radio here (5.12 MS/s) and covers 10 kHz to 3 GHz. Windows drives it with the
generic WinUSB class, so a libusb reader on the Mac is likely enough.

Icom radios checked and **left out**, because no I/Q output was found:
IC-7300, IC-7300MK2, IC-705 and IC-9700. Their USB ports carry demodulated
audio, or a 12 kHz IF in some modes, and CI-V control. A 12 kHz-wide audio
stream is too narrow to be a useful receiver profile. The IC-905 was not
confirmed either way.

**Kenwood.** No current Kenwood was found with an I/Q or IF output. The
TS-890S has an 8.248 MHz first IF but no IF output jack. It does have RX IN
and RX OUT jacks for an external receiver. The TS-990S and TS-590SG have
USB audio and no I/Q. The way to get a panadapter on a Kenwood is to feed an
SDR, such as the RSPduo, from the RX OUT or DRV jack (or from an internal
tap). Then the SDR's own profile applies, so no Kenwood profile is needed.

**Yaesu.** No current Yaesu was found with I/Q. The FTDX101, FTDX10 and FT-710
send CAT and audio over USB, with no I/Q. The older FTDX5000 has a factory
9 MHz IF output, which people feed into an SDR. The same applies as for
Kenwood: the SDR on the tap or IF output brings its own profile. If IF-tap
setups turn out to matter, a future "front end plus digitizer" profile could
combine the radio's reference error with the SDR's.

**Elecraft.** The KX3 has true analog I/Q from its quadrature mixer on a
2.5 mm jack. Elecraft gives the response roll-off toward the band edges
(about 7 dB at plus or minus 96 kHz), so wide captures need an amplitude
correction. The K3 and K3S only have an IF output, on the KXV3 or KXV3B
module. That output is made for the P3 panadapter, and it needs a sound card
I/Q board or an SDR to turn it into I/Q. The K4 lists I/Q over Ethernet, but
Elecraft's programmer's reference still marks raw I/Q as pending. The
streaming protocol is available from Elecraft on request, so that profile's
rates are a placeholder.

**FlexRadio.** Every SmartSDR radio (FLEX-6000, FLEX-8000, Aurora) streams
DAX IQ as VITA-49 over UDP port 4991. It is set up through the TCP command API
on port 4992. A DAX IQ channel follows one panadapter and runs at 24, 48, 96
or 192 kHz. The radios run their ADCs at 122.88 or 245.76 MS/s, so the
narrow DAX IQ streams are heavily decimated. With the GPSDO option or an
external 10 MHz reference, a Flex is far better on frequency than the RSPduo.
Record that as a calibration.

## Driver work each radio would need

| Transport | Radios | What a driver needs |
|-----------|--------|---------------------|
| USB 3 FTDI FT60x bulk + CI-V | IC-7610, IC-7760 | A bulk reader for the FT60x bridge, CI-V on the same link to start the stream and tune, and a USB 3 port. FTDI's D3XX library is binary-only, so its license has to be checked against [LICENSE-EXCEPTION.md](../LICENSE-EXCEPTION.md). |
| USB bulk (WinUSB-class) + CI-V | IC-R8600 | A libusb bulk reader, I/Q enable and rate commands, and 16 or 24-bit unpacking. |
| Core Audio stereo capture + CAT | KX3; K3 or K3S with a sound card I/Q board | A stereo capture source with I/Q balance correction (and the KX3 roll-off correction), plus serial CAT for the center frequency. |
| IF output into an SDR | K3/K3S, FTDX5000, Kenwood RX OUT taps | The SDR's own driver, plus CAT so the app can map the IF offset back to the radio's dial. |
| SmartSDR network API + VITA-49 | All FlexRadio models | Discovery on UDP, the TCP command API, a VITA-49 packet parser, and DAX IQ channel setup tied to a panadapter. |
| K4 Ethernet I/Q | K4, K4D, K4HD | Waiting for Elecraft's streaming protocol documentation. |

All of these are ordinary receivers, so the privacy gate and decoder rules
apply to them unchanged ([decoders and the privacy gate](decoders.md)).
