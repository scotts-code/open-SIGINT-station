# Ionospheric monitoring: what to build and what to buy

This is a review of four ways to measure the ionosphere with the station's
own receivers, plus whistlers and other natural VLF radio, written before any
code. The first four came from an AI chat about
the next hardware purchases, so each claim was checked against datasheets,
published papers and the source code of existing tools. What didn't hold up is
in [Claims that need correcting](#claims-that-need-correcting).

Today the app shows other people's measurements: space weather and one
ionosonde, on the [propagation timeline](propagation-context.md). The new
measurements would sit on the same timeline as rows measured here. Only
the [chirp finder](chirp-finder.md) (step 4) and the [file half of step 8](ionosphere-tec.md) are built so far.

## Verdict

| Item | Measurement | Worth adding? | Hardware needed beyond the RSPduo |
|---|---|---|---|
| 1 | **VLF flare monitor**: level of Navy VLF stations | Yes, first | None (a wire or loop) |
| 2 | **HF Doppler**: carrier shift of WWV and CHU | Yes, on the same code as 1 | GPS-disciplined clock (LBE-1421) |
| 3 | **Chirp sounding**: delay against frequency on oblique paths | Yes, in two stages | None to detect sounders; the clock and a time mark for true delay |
| 4 | **GPS signal fading and electron content (TEC)** | Yes, but with a dedicated receiver module, not the SDR | A dual-frequency GNSS board and antenna |
| 5 | **Whistlers and natural VLF** (added 2026-12-22) | Yes; opening recordings comes early, live input when there is a quiet site | An E-field antenna with preamp, and a USB audio interface |
| Last | GPS scintillation from raw SDR samples | Only as a learning project | Second GPS antenna, the clock |

## What to buy, and what can wait

| Item | For this work | Why |
|---|---|---|
| Leo Bodnar LBE-1421 | **Buy** | HF Doppler depends on it. The RSPduo's own oscillator is rated 0.5 ppm, or 5 Hz at 10 MHz, which is larger than the usual ionospheric shift of about 1 Hz. Listed at 225 EUR before tax, with an active GPS antenna included. |
| HackRF Pro | **Not for this** | It adds nothing here that the RSPduo can't do, except a trigger input for exact timing. At HF it gives 8-bit samples at 20 MS/s; the RSPduo gives 14 bits up to 6 MS/s. Its case is still 2 to 6 GHz and the wide 900 MHz band. $400 at SparkFun. |
| GPS puck for the RSPduo | **Wait** | Only the last item needs it. The antenna that comes with the LBE-1421 is in use by the LBE-1421 itself, so this would be a second antenna, and it must accept the RSPduo's 4.7 V bias-T. A puck rated for 3.3 V only could be damaged. |
| Dual-band L1/L2 antenna for the RSPduo | **Don't** | A dual-frequency receiver board does the same job far better (next row). |
| Dual-frequency GNSS board (u-blox ZED-F9P type) and L1/L2 antenna | **Later, if TEC appeals** | $260 for SparkFun's board. A published low-cost monitor built on this chip matched a professional receiver's phase TEC very closely. Its antenna cost $155 in that paper. |
| VLF E-field antenna and preamp, USB audio interface | **When a quiet site is settled** | The RSPduo is the wrong tool for whistlers (see [item 5](#5-whistlers-and-natural-vlf)). The site matters more than the equipment. |

**One LBE-1421 can't serve everything at once.** It has two outputs. The RSPduo
needs 24 MHz, the HackRF 10 MHz, and a one-pulse-per-second (1 PPS) mark takes
over OUT1. So either both receivers are locked with no time mark, or one
receiver gets clock and time mark and the other runs unlocked. For this plan
the RSPduo needs only 24 MHz on OUT2, which leaves OUT1 free to give the 1 PPS
mark for chirp sounding or for the audio interface.

## 1. VLF flare monitor

**What it measures.** Powerful Navy transmitters between about 20 and 26 kHz
travel between the ground and the D layer. When a solar flare's X-rays hit
the sunlit side, the D layer changes and the received level jumps or dips
within minutes: a sudden ionospheric disturbance (SID). In one study a C8.5
flare moved a 20.27 kHz signal by 6 dB, and an M8.4 flare by 10 dB. The
direction depends on the path, so a dip is as real as a rise.

**US stations:** NAA 24.0 kHz (Maine), NLK 24.8 kHz (Washington), NML
25.2 kHz (North Dakota), NPM 21.4 kHz (Hawaii). One capture covers them all.
NML has been listed as off the air for Tuesday maintenance, 12:00 to 19:00
UTC (2023 list), so the log must tell "station off" from "ionosphere".

**Why first.** It needs no purchase, a level against time is the simplest
thing to log, and the answer key is already in the app: the GOES X-ray flux
and flare list are on the timeline.

**Limits**

- Daytime only. At night there is no sunlit D layer to disturb, and sunrise
  and sunset make large changes of their own. The monitor needs a normal-day
  curve to compare against.
- House wiring and power supplies are noisy at VLF. Antenna placement will
  matter more than anything in the app.
- Level and carrier phase only. The content is encrypted military traffic
  and stays identify-only under the privacy gate.

**Antenna.** Use a wire on the RSPduo's Hi-Z port, or a passive loop such as
the YouLoop on tuner 1's 50 ohm port, which also goes down to 1 kHz. The loop
is a low-impedance antenna and doesn't belong on Hi-Z. Airspy says it needs a
very sensitive receiver (-140 dBm or better), so it may need a preamplifier.
Try both and keep the one with the better signal over noise.

## 2. HF Doppler on WWV and CHU

**What it measures.** As the reflecting layer rises or falls, the path
length changes and the carrier shifts. Usual swings are about ±1 Hz. The log
shows sunrise and sunset, traveling ionospheric disturbances (slow waves with
periods of 14 to 33 minutes in one published analysis) and flares. An X1.0
flare on 1 June 2024 moved WWV's 15 MHz carrier by about 9 Hz peak to peak
over four minutes, so the logger must keep at least ±25 Hz, not the 2 Hz the
chat suggested.

**Stations:** WWV on 2.5, 5, 10, 15, 20 and 25 MHz; CHU on 3.330, 7.850 and
14.670 MHz. NIST's outage page lists one WWV outage in 2026, 23 minutes long
(page read 5 December). One 6 MS/s capture centered on 7.5 MHz should cover
WWV 5, CHU 7.85 and WWV 10 MHz together, at 14 bits.

**The clock.** Locked to a GPS-disciplined oscillator, the reference error at
10 MHz is well under a millihertz, and what is left is the ionosphere. Without
it, only sudden changes such as flares can be trusted, because the
receiver's own drift looks like a slow Doppler shift. Two rules follow:

- Refuse to call the reading "Doppler" unless the reference is locked. Show
  it as "receiver plus path" otherwise.
- Never apply a [WWV calibration](signal-chain-and-calibration.md) to this
  measurement. It would subtract the very thing being measured.

**Limits**

- WWVH in Hawaii shares 2.5, 5, 10 and 15 MHz with WWV. The two carriers add,
  and so do several hops of the same station, so one frequency can hide two
  shifts. Keep the spectrum, not only the strongest line. 20 and 25 MHz are
  WWV only.
- 0.01 Hz resolution needs a 100-second average, which blurs anything faster.
  Log at one-second steps and choose the averaging when viewing.
- The shift gives the rate of change of the path. Turning that into vertical
  layer speed needs an assumed geometry, and must be labeled as such.

**Company.** HamSCI's Grape stations measure exactly this and publish the
data, so results can be compared with theirs, and contributed later if wanted.

## 3. Chirp sounding

**What it measures.** Chirp sounders sweep upward through HF, most at 100 kHz
per second and repeating every 5 to 30 minutes. Mixing with a matching sweep
turns each path's delay into a steady tone. Delay against frequency is an
oblique ionogram: one trace per propagation mode, ending at the highest
frequency that path supports.

**The work splits in two:**

1. **Find sounders and show the path's MUF.** A bank of chirp-rate filters
   finds sweeps without knowing the schedule. This needs no clock and no
   absolute time, gives the list of sounders heard and the highest frequency
   seen on each, and supplies the automatic sweep detection already on the
   [future features](future-features.md) list.
2. **True delay.** Most sounders start on an exact UTC second, so the arrival
   time gives the path delay, but 1 ms of timing error is 300 km. The Mac's
   clock isn't good enough. The reference matters too: 0.5 ppm at 15 MHz
   reads as 75 µs, or about 22 km.

**No wide capture needed.** The chirp crosses only 100 kHz each second. The
RSPduo can watch 6 MHz at 14 bits and retune ahead of the sweep, or sit still
and collect the piece that passes through. Existing software records 25 MHz
at once so it can catch every sounder; following one doesn't need that.

**Getting exact time.** The RSPduo has no time input. Options, in the order to
try them:

1. Couple a weak, attenuated 1 PPS edge from the LBE-1421 into the antenna
   path, so each second is marked in the samples themselves.
2. Receive GPS on tuner 2 while tuner 1 takes HF. This needs item 6's code,
   and tests that the two tuners' samples line up.
3. A HackRF Pro, if one is bought for other reasons: 10 MHz on one SMA port
   and 1 PPS as a trigger on the other. This uses both LBE-1421 outputs. A HackRF One can also
   be triggered, but only from a header inside the case.

The first two are our own ideas and untested. The receiver's own delay has to
be measured and removed in every case.

**Limits**

- An oblique ionogram gives the path's MUF directly. It doesn't give foF2 or
  layer heights directly: those need the transmitter's position, absolute
  delay and an inversion, and then describe the middle of the path. One study
  that did this could not reach the F-layer peak at all.
- foE and foF2 overhead come from vertical sounders. Those in the GIRO
  network are mostly Digisondes, which send coded pulses on stepped
  frequencies, not sweeps. The app already shows their results.
- No current list of sounders audible in the US was found. The Navy's ROTHR
  sounders have been received in the US and abroad. The chirp finder will tell.

**Reuse.** [chirpsounder2](https://github.com/jvierine/chirpsounder2) does all
of this and is MIT-licensed, so its method, and code if useful, can be used
with credit in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). Its supported version is
written in Rust for Linux and Ettus radios, so for us it is a reference and a
test oracle rather than something to embed.

## 4. GPS fading and electron content

**What it measures.** Two numbers. **S4** is how strongly a satellite's
signal level flickers over a minute. **TEC** is the number of electrons along
the path, from the difference between two GPS frequencies.

**Use a receiver module.** A dual-frequency GNSS board tracks every satellite
in view on both bands and reports level and phase many times a second. The
ScintPi 3.0 project built on this chip agreed with a professional
receiver: S4 correlation of 0.97 to 0.98, and near-identical phase TEC. Our
part would be reading its serial messages, computing S4 and TEC, and
plotting them. No sample-rate signal processing is needed.

**A free first look.** The LBE-1421 reports its own satellite data over USB.
If that includes signal strength (standard NMEA GSV messages do), the app
could log deep fades before any purchase. It would be coarse: 1 dB steps, and
probably once a second.

**Limits.** Strong scintillation is mainly an equatorial and auroral
phenomenon. In most of the continental US it should show up mostly during
geomagnetic storms, so expect long quiet stretches. TEC varies every day and
is the more rewarding measurement. Absolute TEC also needs each satellite's and
the receiver's own bias removed; changes in TEC don't.

## 5. Whistlers and natural VLF

**What it measures.** Lightning makes a click across the whole audio range
(a sferic). Some of that energy leaks into space, follows Earth's magnetic
field to the other hemisphere, and arrives stretched out, high frequencies
first: a falling tone from about 6 kHz to 0.5 kHz, lasting a second or two.
The delay follows `t = D / sqrt(f)`. The dispersion `D` comes straight from the
curve and depends on the electrons along that path, so this is a
measurement and not only a sound. With D = 50 s^1/2, for example, 6 kHz
arrives 0.6 s after the lightning and 0.5 kHz arrives 2.2 s after it. The same
setup hears tweeks (ringing near 1.7 kHz, set by the height of the lower
ionosphere at night), dawn chorus and hiss.

**Why not the RSPduo.** Its lower limit is 1 kHz and its Hi-Z input is about
1 kilohm. A short vertical antenna at these frequencies needs a preamplifier with
a far higher input impedance right at its base. After that the signal is
plain audio, and an audio interface records it with more bits and less
data. HamSCI's Whistler Catcher does this: an active vertical antenna into a
Behringer UMC202HD, with a GPS pulse-per-second on the other channel.

**What the app lacks**

| Piece | Today | Needed |
|---|---|---|
| Real samples | Everything is complex I/Q. The importer lists real (not complex) recordings as unsupported, and 24-bit WAV too. | Read them, by converting to I/Q (a half-band shift or Hilbert filter) at the door so the rest of the app is unchanged |
| Audio input | Output only | A Core Audio source with device, channel and rate choice, and no system voice processing. The app has the hardened runtime, so it needs the audio input entitlement and a microphone permission text. |
| Display | Starts from a tuned radio band | A 0 to 10 kHz view with fast lines, no center-frequency controls, and a filter that removes mains hum and its harmonics (60 Hz steps) |
| Listening | Demodulates a channel | A straight-through mode: the signal already is audio |
| Whistler finder | None | Try a range of `D`, undo each curve, and look for the one that turns the whistler into a click. Reports `D`, time and strength with uncertainty. |
| Time | Host clock | 1 PPS on the second channel becomes a time anchor (`TimeSource` already has GPS PPS) |

This isn't either of the two sound card sources already on the
[future features](future-features.md) list. One is stereo I/Q from a radio,
the other is a radio's demodulated audio. All three can share the Core Audio
part.

**One input, two jobs.** At 96 kHz sampling, the same audio input also covers
the Navy stations of item 1, if the antenna's preamplifier reaches 26 kHz.
That would free the RSPduo from the all-day flare log.

**Limits**

- **Mains hum decides whether this works.** A widely used listening guide
  asks for at least 400 to 800 m from power lines, and prefers twice
  that. HamSCI asks for about 60 m from house wiring for a fixed antenna. A
  suburban house is probably too noisy, so expect field trips or a remote
  antenna.
- Field trips suit a battery recorder, with the WAV file opened in the app
  later. That is why opening recordings comes before live input.
- Best from about two hours before sunrise to an hour after. In North
  America the loudest whistlers are reported from about 30 to 55 degrees
  north. Many nights have none.

**Reuse.** Paul Nicholson's vlfrx-tools is the usual software for this. Copies
on GitHub carry differing license labels, so check the original's license
before using any code. Published methods are enough to write our own finder.

## 6. Scintillation from raw SDR samples

This is feasible, but it is a software GPS receiver: acquisition, then code
and carrier tracking for each satellite. It comes last because item 4 gets a
better answer for less work. What to know if it is tried:

- **S4 needs no special clock.** It uses level only.
- **The phase index needs more than the LBE-1421.** A GPS-disciplined clock
  is excellent over minutes but not over the seconds that matter here. Its
  listed phase noise at 10 MHz (-72 dBc/Hz at 1 Hz, -101 at 10 Hz), scaled
  to 1575 MHz, comes to roughly 0.4 rad RMS above 0.1 Hz. That estimate
  extends the published slope below 1 Hz. It is as large as moderate scintillation,
  the effect being measured. The fix is to subtract a quiet satellite's phase from the
  others, since the clock error is common to all. Cornell's receiver did
  this using a TCXO. With that in place, the GPS clock is optional.
- **RSPduo limits.** In dual-tuner mode each tuner passes 1.536 MHz, narrower
  than the 2 MHz main lobe of the GPS L1 signal. It should work with a small
  loss. The bias-T is on tuner 2 only.
- **L2 is harder than it sounds.** The civil L2C signal is on 1227.60 MHz, but
  only on GPS satellites launched since 2005. One dual-band antenna would
  have to feed both tuners through a splitter that passes DC to one side.
- **Licenses.** GNSS-SDR is GPL-3.0, so it can't go into any component that
  loads the SDRplay API ([exception](../LICENSE-EXCEPTION.md)). It could run
  as a separate program on a recording.

## Privacy

| Data | Shows where the station is? | Rule |
|---|---|---|
| Raw GPS samples, GNSS module raw data, NMEA | **Yes, to within meters** | Never in the repository or an export. Store only derived values (S4, TEC change). Warn before a GPS-band recording is shared. |
| Chirp delays with absolute time | Yes, roughly, when several known transmitters are combined | Strip absolute delay from exports by default |
| Satellite elevation and azimuth | Yes, with time and satellite number | Keep on the Mac |
| Whistler recordings | Weakly; nearby sounds may be recorded if a microphone is picked by mistake | Audio input is off until a device is chosen, and never the built-in microphone by default |
| WWV Doppler, VLF levels | Weakly (sunrise timing) | Treat as the propagation log is treated |

The station location, if it is needed for path midpoints, is the same typed,
git-ignored setting proposed for satellite Doppler. There should be one, not
two.

## Build order

| Step | What it adds | Needs |
|---|---|---|
| 1. Narrowband logger | One engine that follows several set frequencies and logs level, carrier frequency and phase each second, with receiver lock state, overload and gaps marked. Keeps about 50 samples per second of raw I/Q per station (roughly 35 MB a day), so a day can be reanalyzed. Synthetic scenes with a known Doppler curve and level steps to score it. | Station engine step 4 (channels) |
| 2. VLF flare monitor | Station presets, normal-day curve, SID detection, rows on the propagation timeline, match against the GOES flare list | Step 1, a wire or loop |
| 3. HF Doppler | WWV and CHU presets, Doppler spectrogram, flare and wave marking, lock required | Step 1, LBE-1421 |
| 4. Chirp finder | Automatic sweep detection, list of sounders by rate and repeat time, highest frequency heard | None; can run beside 1 to 3 |
| 5. Natural VLF recordings | Open real and 24-bit WAV files, the 0 to 10 kHz view with hum removal, whistler finder with `D`, synthetic whistlers, tweeks and hum to score it | None; can start any time |
| 6. Live VLF audio input | Core Audio source, straight-through listening, 1 PPS time marks, optional feed to step 2 | Step 5, a quiet site, antenna, preamp and audio interface |
| 7. Oblique ionogram | Dechirped delay against frequency, absolute when a time mark is present | Step 4, LBE-1421, the timing test |
| 8. TEC and S4 from a GNSS module | Serial reader, S4, timeline rows. TEC change and ROTI are built for files, see [electron content](ionosphere-tec.md) | A dual-frequency board |
| 9. GPS from raw samples | Software GPS tracking on L1, differenced phase index | Second GPS antenna; learning project |

Steps 2 and 3 share step 1. Steps 2, 4 and 5 need nothing bought.
Gain must stay fixed while logging: automatic gain would erase the very level
changes being measured. The logger turns AGC off and records the setting.

### First checks on the Mac

These need no new code:

1. With the RSPduo on Hi-Z and a wire, look for the VLF stations between 21
   and 26 kHz at midday. Tune the center well above them, so they are clear
   of the DC spike. Repeat with a loop on tuner 1's 50 ohm port.
2. Once the LBE-1421 arrives, set OUT2 to 24 MHz, connect it before the
   RSPduo's USB, and compare the measured WWV carrier with and without it.
   This also shows whether the RSPduo tunes exactly where it says: a small
   fixed offset would have to be measured and removed.

## Claims that need correcting

| Claim | Finding |
|---|---|
| The LBE-1421 is critical for GPS phase scintillation | Not by itself. Differencing between satellites does the job, and the LBE-1421's short-term noise is too high without it. It is critical for HF Doppler. |
| The RSPduo gives 14 bits across 10 MHz | 14 bits only up to 6.048 MS/s; 12 to 8.064, 10 to 9.216, 8 above that. |
| The HackRF Pro sees nearly all of 0 to 30 MHz at 20 MS/s | It sees at most 20 MHz, about 15 MHz of it clean if its filter follows the HackRF One's 75% rule. It has a 40 MS/s mode, at 4 bits. |
| Connect the YouLoop to the Hi-Z port | Use the 50 ohm port. |
| Chirp ionograms yield foE, foF2 and h'F | They yield the path's MUF. The rest needs inversion, geometry and absolute time. |
| WWV Doppler is 0.1 to 2 Hz | True on ordinary days. A strong flare reached 9 Hz peak to peak. |
| Dual-frequency TEC works on the RSPduo's two tuners | Possible in principle, on newer GPS satellites only, and much worse value than a receiver board. |
| A GPS puck and the LBE-1421 make one shared setup | Each needs its own antenna, or a splitter. |

## Sources

- SDRplay, [RSPduo datasheet](https://www.sdrplay.com/docs/RSPduoDatasheetV0.5.pdf): ports, bias-T, dual-tuner bandwidth, ADC bits, 24 MHz clock
- Great Scott Gadgets, [HackRF Pro](https://hackrf.readthedocs.io/en/latest/hackrf_pro.html), [external clock](https://hackrf.readthedocs.io/en/latest/external_clock_interface.html) and [hardware triggering](https://hackrf.readthedocs.io/en/latest/hardware_triggering.html); price from [SparkFun](https://www.sparkfun.com/hackrf-pro.html)
- Batronix, [LBE-1421](https://www.batronix.com/shop/frequency-references/GPSDO/LBE-1421.html): outputs, phase noise, antenna, NMEA, price
- Airspy, [YouLoop](https://airspy.com/youloop)
- Stanford Solar Center, [VLF station list](https://solar-center.stanford.edu/SID/vlf-list.html) (2005); [SID station list](https://sidstation.loudet.org/stations-list-en.xhtml) (2023)
- [VLF and LF flare amplitude and phase study](https://arxiv.org/pdf/1404.1019)
- HamSCI Grape: [data paper](https://essd.copernicus.org/preprints/essd-2022-303/essd-2022-303.pdf)
- W. Reeve, [sudden frequency deviation, 1 June 2024](https://reeve.com/Documents/Articles%20Papers/Observations/Reeve_SFD_01Jun2024.pdf)
- NIST, [WWV and WWVH outages](https://www.nist.gov/pml/time-and-frequency-division/time-distribution/radio-station-wwv/wwv-and-wwvh-broadcast-outages)
- [Passive chirp sounding](https://www.qsl.net/zl1bpu/IONO/chirps.htm) (ZL1BPU); [chirpsounder2](https://github.com/jvierine/chirpsounder2); [ROTHR reception, HamSCI 2021](https://hamsci.org/sites/default/files/publications/2021_TAPR_DCC/Dev%20Joshi%20TAPR%20Paper%202021.pdf)
- [Midpoint profiles from oblique ionograms](https://core.ac.uk/download/42413532.pdf)
- [ScintPi 2.0 and 3.0](https://par.nsf.gov/servlets/purl/10434950); SparkFun [ZED-F9P board](https://www.sparkfun.com/sparkfun-gps-rtk-sma-breakout-zed-f9p-qwiic.html)
- HamSCI, [Whistler Catcher](https://hamsci.org/vlf-wc) and its [2026 poster](https://www.hamsci.org/sites/default/files/article/Workshop_2026/Jonathan_Rizzo_HamSCI%20Whistler%20Catcher%20VLF%20Reception%20System%20HamSCI%20Workshop%202026%20Poster.pdf)
- S. McGreevy, [natural VLF listening guide](https://ia802906.us.archive.org/32/items/auroral_chorus_2_cd/WR-3%20Receiver%20and%20Natural%20ELF-VLF%20Radio%20Listening%20Guide_March_2019_ed.pdf)
- Jacobson and others, [automated whistler detection](https://webflash.ess.washington.edu/publications/Jacobson.AutomatedWhistler.RadioSci2016.pdf) (satellite data; the dispersion search)
- Cornell, [dual-frequency scintillation receiver](https://gps.mae.cornell.edu/Paper_F4_2_ION_GNSS_2011.pdf); Inside GNSS, [scintillation monitoring](https://insidegnss.com/wp-content/uploads/2018/01/sepoct14-WP.pdf)
- GPS.gov, [new civil signals](https://gps.gov/systems/gps/modernization/civilsignals)
