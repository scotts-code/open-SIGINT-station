# Signal chain and calibration

What sits between the antenna and the samples changes every level the app
shows and limits every frequency it measures. This page explains how the
station describes that path, how it is calibrated, and how the results feed
the accuracy numbers. The code is in `Packages/OpenSIGINTKit/Sources/SIGINTProfiles`.

## The signal chain

A **signal chain** (`SignalChain`) belongs to one receiver input. It runs
from the antenna, through filters, preamps, attenuators, cables and
splitters in order, to the receiver. The receiver's own switchable filters
(such as the RSPduo's broadcast notches) are added at the end from the
receiver settings, so a notch you switch on in the sidebar's Receiver
section (or the Calibration window's Receiver filters list) is part of the
chain without editing it.

Each part is a **component** (`ChainComponent`) copied from your component
library. A stage can be bypassed without removing it, which is handy for a
filter you switch in and out.

From the chain the app works out:

| Result | How |
|--------|-----|
| Level at the antenna terminals | Reading at the receiver minus the chain's gain (`levelCorrectionDB`) |
| Uncertainty of that correction | Each stage's uncertainty, added in quadrature |
| System noise figure | Friis cascade of the stages, with the receiver's datasheet noise figure last |
| Stopbands to shade | Regions where some part cuts the signal by 10 dB or more (`ChainAnalysis.stopbands`) |

### Component data comes in tiers

1. **Datasheet:** a passband gain or loss, a noise figure, passbands, and
   stopbands with their minimum rejection. Rough, but enough to start. A
   level correction with datasheet figures is taken as good to about 1 dB.
   Inside a stopband it is taken as 6 dB, because datasheets give only a
   minimum ("more than 30 dB").
2. **Measured:** a response table from a Touchstone `.s2p` file (a vector
   network analyzer or NanoVNA sweep) or a CSV of frequency, gain and,
   optionally, noise figure. Inside the table's span it replaces the
   datasheet figures, and the correction is taken as good to 0.3 dB.

Touchstone files are read as described in the IBIS
Touchstone specification (IBIS Open Forum, [ibis.org](https://ibis.org)):
versions 1.x and the common part of 2.0, S-parameters in MA, DB or RI, any
frequency unit, wrapped lines, and the 2.0 `[Two-Port Data Order]` keyword.
Only the file name is kept with the data, never its folder.

The library starts with templates (an MW broadcast reject filter, an FM
band-stop, an HF preamp, a 10 dB pad, a 2-way splitter and LMR-400 coax).
Templates use round, typical figures and say so: replace them with your own
part's datasheet or a sweep.

### Built-in component library

Alongside your own components the Components tab lists a read-only
**built-in library** of about 50 common parts: coax (RG-58, RG-8X, RG-213,
RG-6, RG-174, RG-316, the LMR range, 9913F7, Ecoflex 10, Aircell 7),
preamps (Nooelec LaNA and SAWbird+, RTL-SDR Blog, Uputronics,
Mini-Circuits ZX60 and ZFL), filters (FM and AM broadcast band-stops,
Mini-Circuits low-pass, high-pass and band-pass, 1090 MHz band-pass),
bias-Ts, splitters and attenuators. Each entry's figures were read from the
maker's published datasheet, and the entry names the document, its
revision and a link. Where no datasheet exists (a product page or launch
announcement instead), or a figure is a placeholder, the entry is marked
"Check these figures" and shows a question mark in the list.

Built-in parts can't be edited. Choose **Copy to My Components** to make
your own copy (it keeps the source), then change it, for example to set a
cable's length (built-in cables are 10 m). The full list with sources is in
[component-library.md](component-library.md).

The library is `Sources/SIGINTProfiles/Resources/component-library.json`.
To add a part, add an entry with an id starting `lib-`, a manufacturer and
a `source` (kind `datasheet`, `productPage` or `announcement`; title; https
link; revision as printed; `verified`). Take only numbers from the
document, never its text or drawings. The tests run
`BuiltInComponentLibrary.validate()` on the file.

### RSPduo notch filters

From the [RSPduo datasheet v0.5](https://www.sdrplay.com/docs/RSPduoDatasheetV0.5.pdf):

| Filter | Port | Rejection |
|--------|------|-----------|
| FM notch | 50-ohm ports | >30 dB 77–115 MHz, >50 dB 85–107 MHz, >3 dB 144–148 MHz |
| MW notch | 50-ohm ports | >15 dB 400–1650 kHz, >30 dB 500–1530 kHz, >40 dB 540–1490 kHz |
| DAB notch | 50-ohm ports | >20 dB 155–235 MHz, >30 dB 160–230 MHz |
| MW notch | Hi-Z port | >15 dB 490–1640 kHz, >30 dB 560–1470 kHz |

The SDRplay API has one RF notch control for the 50-ohm ports that switches
the MW and FM notches together, a DAB notch control, and an AM notch control
for the Hi-Z port. They map to the driver options `sdrplay.rfNotch`,
`sdrplay.dabNotch` and `sdrplay.amNotch`.

In the app each one is a switch under the gain controls in the sidebar's
Receiver section, shown only for the inputs it works on: the MW and FM
broadcast notch and the DAB notch on the two 50-ohm ports, the MW notch on
the Hi-Z port. The same switches are in Receiver > Calibration > Chain > Receiver
filters. A switch changes the filter while streaming (no restart), logs the
change in the system log, and from then on the chain analysis, the level
correction, the dashed stopband outlines on the spectrum and the recording
metadata (`oss:signal_chain`) all include the filter. The tooltip lists the
datasheet rejection.

### Measured levels: at the antenna or at the receiver input

Receiver > Calibration > Measured Levels, the Measured levels section of the Signal
Chain tab, and a control above the background survey and scan results
choose where calibrated levels are referred:

- **At the antenna**: the chain's gain or loss is taken out at each
  frequency, so a level is what arrived at the antenna terminals.
- **At the receiver input**: levels as the receiver saw them.

A level calibration made at the other plane is moved through the chain.
The receiver profile's older amplitude calibration counts as made at the
receiver input. Without a calibration at fixed gain, levels stay in dBFS.
Units name the plane ("dBm at antenna", "dBm at RX input"), so surveys
saved at different planes are flagged as different units when compared.
The choice is also an element of a saved analysis.

## Frequency reference

Each receiver profile has a **frequency reference** (`FrequencyReference`):

- **Internal oscillator**, with its rated accuracy (the RSPduo's TCXO is
  0.5 ppm).
- **External reference**, such as a GPS-disciplined oscillator, with its
  free-running, locked and holdover ratings and its GPS lock status. The
  RSPduo's clock input takes **24 MHz** (MCX, sine or square, 1 to 3.3 V
  peak to peak), not 10 MHz, so a 10 MHz GPSDO needs a 24 MHz output or a
  synthesizer in between. It is switched in only if present at power-up.
- **Shared** with another receiver profile, for two receivers on one clock.

A rated bound is treated as the half-width of a uniform distribution, so the
standard uncertainty is the bound divided by √3 (GUM, JCGM 100:2008, 4.3.7).

### ppm correction against a known signal

Tune a standard-frequency station (WWV or WWVH), measure its carrier
with no correction applied, and the difference is the receiver's error:

    offset (ppm) = (measured − known) / known × 10⁶

The correction's uncertainty combines the frequency estimator's uncertainty
with a path term for ionospheric Doppler (0.3 Hz as a planning figure for
sky-wave HF; measure at midday and average over minutes to keep it small).
If the reference has a rated drift, the uncertainty grows with the age of
the correction, and it never becomes worse than the rating. While a GPSDO
reports lock, its locked rating applies and any manual correction is ignored.

### What the reference limits

The reference uncertainty, in ppm times the frequency, is a contribution to
every frequency and rate measurement in `AccuracyModel`. It also sets
`minimumFrequencySeparationHz`: the smallest difference in carrier frequency
that can be called real when comparing carriers across captures, days or
receivers (k = 2, two readings, so 2√2 u f). At 10 MHz the RSPduo's TCXO
gives about 8 Hz; a locked GPSDO brings it to well under a millihertz. This
is the limit on telling transmitters apart by frequency offset in the carrier
inventory. Carriers in the same capture share the error, so it cancels there.

## Levels for the S meter

Listen's S meter has to keep its reading when the gain changes, so it goes
further than the other readouts, which show dBm only at the exact settings
of a calibration. It takes the first of these that it can:

1. A level calibration for these very settings.
2. A calibration that differs only in LNA state and IF gain, moved by the
   RSPduo's nominal gain steps and the IF gain reduction in force (the one
   Receiver AGC reports, when it is on). With the same LNA state, an IF gain
   within 10 dB and a frequency the calibration covers, it counts as
   calibrated. Otherwise the meter says "about".
3. Typical figures: the SDRplay API reports the gain from the input to the
   samples, and full scale at the converter is a 1.5 V peak sine into 50
   ohms, so 0 dBFS = 13.5 dBm − gain. This was worked out by SDRplay users
   ([forum](https://www.sdrplay.com/community/viewtopic.php?p=11532)), is not
   an SDRplay specification, and can be several dB off at some LNA states.
   On the Hi-Z input, which isn't 50 ohms, it is rougher still. The meter
   says "about".

With none of these it shows dBFS. The chain, the antenna's match and the
measured passband count as they do elsewhere, at the plane chosen under
Measured Levels.

The noise in the filter comes from the spectrum beside it: the level that
30% of the bins stay under, corrected to the mean of white noise and scaled
to the filter's width. Stations next door therefore don't count, unless they
fill most of the neighborhood.

## Level calibration tiers

A level calibration (`LevelCalibration`) gives the power, in dBm, that reads
0 dBFS, against frequency. It holds only for its **conditions**: the
receiver, the chain, the input, the mode, the fixed gain and the driver
options (LNA state, notches, bias-T). Change any of them and it no longer
applies. The store keeps one of each tier per set of conditions and uses the
best one.

| Tier | How | Standard uncertainty |
|------|-----|----------------------|
| Datasheet | Terminate the input in 50 ohms and read the noise floor. Full scale = −174 dBm/Hz + datasheet NF − floor (dBFS/Hz). | 3 dB (datasheet NFs are typical, not tested) |
| Signal generator | Feed known levels at several frequencies. Full scale = generator level − cable loss − reading. | Generator accuracy, cable loss and reading noise in quadrature, plus the scatter of repeated points |
| Noise source | Y-factor with a calibrated noise source: Y = N_on / N_off, NF = ENR − 10 log₁₀(Y − 1), then full scale from the "off" floor (Keysight application note 57-1) | ENR uncertainty and the readings, amplified by Y / (Y − 1) |

A calibration made at the receiver input still needs the chain correction to
give levels at the antenna terminals. One made through the whole chain is
marked as referred to the antenna terminals and is used as is.

`AccuracyModel.antennaLevel` combines the reading noise, the calibration and
the chain correction into the uncertainty of a level at the antenna.

### Guided calibration with a signal source

The Levels tab's **Guided calibration with a signal source** builds a
signal-generator calibration for every RSPduo LNA state at once:

1. Connect a CW source of known level (a tinySA Ultra+ in signal generator
   mode, or a bench generator) straight to the receiver input, through a
   jumper whose loss you know. Pick that jumper from the component library;
   a NanoVNA `.s2p` sweep of it makes its loss a measured figure.
2. Start the receiver at a fixed gain (for the RSPduo, the IF gain
   reduction), give the receiver a name you choose ("Shack RSPduo"), and
   list the frequencies. The default list puts at least two points in each
   of the RSPduo's LNA bands (below 60, 60 to 420, 420 to 1000 and 1000 to
   2000 MHz).
3. For each frequency the app asks you to set the source; you click
   **Measure** and it tunes so the tone sits 5 % of the sample rate above
   the centre (clear of the DC spike), then steps through every LNA state
   that exists there (SDRplay API Specification v3.15: 7 states below
   60 MHz on the 50-ohm ports, 5 on Hi-Z, 10 from 60 to 1000 MHz, 9 above),
   reading the tone each time.
4. At the end it saves one calibration per LNA state, each a table of dBm
   for 0 dBFS against frequency, and puts the receiver settings back.

The tone's power comes from the spectrum by summing the bins around the
peak and dividing by the window's equivalent noise bandwidth in bins, with
the noise in those bins taken out (`ToneMeasurement`), so it does not
matter where the tone falls between bins. A reading is left out if it is
within 6 dB of full scale (possible compression), less than 20 dB over the
noise, the receiver reports an overload, or the strongest signal is not at
the source frequency.

The source's level accuracy is the main uncertainty. A rated ±bound is read
as a uniform distribution, bound / √3 (GUM, JCGM 100:2008, 4.3.7): the
tinySA Ultra+'s ±2 dB below 5.3 GHz becomes 1.15 dB (1σ); above 5.3 GHz no
figure is published, so ±3 dB is assumed. Guided calibrations are made at
the receiver input and saved without a chain, so they hold whatever chain
is in front; the chain correction takes levels to the antenna.

Receivers are named by you, never by serial number (the app never stores
serial numbers; see `ProfileMetadata`).

### Band-edge roll-off

Near the edges of the sampled band the receiver's IF and decimation filters
roll off, so a signal there reads low. **Measure Band-Edge Roll-Off** keeps
the source at one frequency and retunes 24 times so the tone visits offsets
from −49 % to +49 % of the sample rate, denser near the edges. The result
(`PassbandResponse`), relative to the readings within ±10 % of the centre,
is saved per receiver, input, sample rate and IF filter, and calibrated
readouts (spectrum, markers, surveys, scans) add it back. Corrections are
capped at 10 dB: further down the filter skirt a reading is mostly noise
and aliases.

### Antenna match and mismatch loss

The **Antenna** tab takes a one-port Touchstone `.s1p` sweep of the antenna
(S11 from a NanoVNA's CH0 port) and shows return loss, SWR, the impedance as
resistance and reactance (Z = 50 (1 + Γ) / (1 − Γ)), the best-matched
frequency, and the **mismatch loss**: how much less reaches the receiver
from this antenna than from a 50-ohm source with the same available power,

    L = −10 log10[(1 − |Γa|²) / |1 − Γa Γin|²]     (Pozar, Microwave Engineering, 4th ed., 11.1)

with Γa the antenna's reflection and Γin what the antenna sees looking into
the chain. Levels are referred to the antenna through the chain's 50-ohm
gain, and a 50-ohm gain (a datasheet or VNA |S21|) already holds the chain's
own input reflection, so only this ratio is added. (Before 2026-12-16 the
app used the full power-transfer formula, (1 − |Γs|²)(1 − |Γl|²) / |1 − Γs Γl|²,
which counted the chain's input reflection twice when its match was known.)
L can be negative: an antenna whose mismatch partly cancels the chain's
delivers more than a 50-ohm source would. Without any chain match the chain
is taken as 50 ohms and L = −10 log10(1 − |Γa|²). Levels at the antenna add
L, so they are the power the antenna had available, and the uncertainty
gains an "antenna mismatch loss" term (0.3 dB planning figure, more without
the chain's match). A small untuned loop can lose 10 dB or more this way.

Γin comes from, in order:

1. the **chain input match**, if measured (S11 at the antenna end of the
   feedline with the receiver connected and running);
2. otherwise the **cascade** below, when any part has full S-parameters or
   the receiver's own match is known;
3. otherwise 50 ohms.

**Swept through.** If the NanoVNA was calibrated at its own port and the
antenna swept through the feedline, choose that cable under **Swept
Through** before importing: the app de-embeds it,

    Γa = (Γm − S22) / (S12 S21 + S11 (Γm − S22))

(the cable's port 1 faces the antenna, the NanoVNA is on port 2), and the
saved match is the antenna's at its feed point. Only parts whose phase is
known are offered: a NanoVNA `.s2p` sweep of the part covering the same
frequencies, or a cable with its length and **velocity factor** set (a
matched lossy line, phase −360 f L / (v c)). Calibrating at the end of the
cable instead (port extension) needs no de-embedding.

**Receiver input match.** An optional `.s1p` sweep straight into the
receiver's antenna socket, receiver on. It lets the cascade work out the
chain's input match, and counts the reflections between the chain's last
part and the receiver.

NanoVNA-Saver writes `.s1p` with an option line `# HZ S RI R 50`; other
tools use `MHz`, `MA` or `DB`; all are read, case-insensitive, with `!`
comments. Data in another reference impedance is referred to 50 ohms.

### Full S-parameters and the cascade

Touchstone files are now read in full (`TouchstoneReader.swift`): any port
count, S, Z or Y parameters (Z and Y normalized to R in version 1.x, in
ohms and siemens in 2.0), MA, DB or RI, version 2.0 keywords including
per-port `[Reference]` impedances and `[Matrix Format]` Lower and Upper,
and the **noise block** at the end of an amplifier's `.s2p` (minimum noise
figure, optimum source reflection, noise resistance). Such files used to be
refused. Everything is referred to 50 ohms.

* **Two ports of a bigger file.** An `.s3p` or `.s4p` (splitter, diplexer,
  coupler) asks which port faces the antenna and which the receiver; the
  others are taken as terminated in 50 ohms, the way the analyzer measured
  them.
* **Noise parameters.** The noise figure the Friis cascade uses is the one
  with a 50-ohm source, F = Fmin + (4 Rn / 50) |Γopt|² / |1 + Γopt|².
* **Checks on import.** The component editor warns, and the system log notes,
  when a passive part shows gain (the largest eigenvalue of SᴴS above 1,
  usually a stale calibration), when a cable, filter or attenuator has S21
  and S12 more than 6 % apart, or when an amplifier looks turned round or
  unpowered.
* **The cascade.** Each part is a two-port: its measured S-parameters
  inside their sweep (magnitude and phase interpolated), otherwise a part
  matched to 50 ohms with its datasheet gain (an amplifier with perfect
  isolation; a cable with phase from its length and velocity factor, 0.66
  when none is set). The parts are cascaded with every reflection between
  them counted (Pozar 4.3, 4.4), and the gain to the receiver is
  |S21|² / |1 − S22 ΓL|², with ΓL the receiver's match (0 without one). The
  receiver is calibrated with a 50-ohm generator, so it reads the wave
  arriving at it; its own reflection is already in that calibration. With
  datasheet parts only, this equals the gains added, as before. **At a
  Frequency** shows the difference as "Mismatch between parts" and the
  worked-out input match.

The math is written for this project from Pozar. Its results are checked
against [scikit-rf](https://scikit-rf.org) (BSD-3-Clause), run offline:
`Tools/network_oracle.py` writes Touchstone files, reads them with
scikit-rf, cascades, inverts, de-embeds and renormalizes them there, and
stores the files and answers in
`Tests/SIGINTProfilesTests/NetworkOracleFixtures.swift`, which
`NetworkMathTests` compares against. No scikit-rf code is in the app. See
the [scikit-rf and GNU Radio review](scikit-rf-gnuradio-assessment.md).

Two-port sweeps also keep S21's phase for
`MeasuredResponse.groupDelaySeconds` / `meanGroupDelaySeconds` (a cable's
electrical length over c, which with its physical length gives the velocity
factor). The phase is not applied to the spectrum: that matters only for
coherent dual-tuner or wideband pulse work.

### Antenna factor and field strength

The Antenna tab also imports an antenna factor table (CSV of frequency and
AF in dB/m, a header such as `MHz,AF` sets the unit). With one, readouts at
the antenna also show field strength:

    V (dBµV) = P (dBm) + 10 log₁₀(50) + 90 = P + 107.0
    E (dBµV/m) = V + AF

The antenna factor comes from the antenna's maker or a test range with a
reference antenna; a NanoVNA cannot measure it. For a matched antenna it
relates to gain by AF = 20 log₁₀(f / 1 MHz) − G (dBi) − 29.79.

### ITU-R P.372 sanity check

On a real antenna, a calibrated noise floor should land among the median
external noise levels of [ITU-R P.372](https://www.itu.int/rec/R-REC-P.372)
(Table 1: Fam = c − d log₁₀ f, f in MHz, 0.3 to 250 MHz; city 76.8/27.7,
residential 72.5/27.7, rural 67.2/27.7, quiet rural 53.6/28.6, galactic
52.0/23.0). The check (`RadioNoiseCheck`) reports:

- **Plausible:** among the environments.
- **Receiver-limited:** the receiver's own noise is above the quietest band
  noise, so the floor shows the receiver. Common above about 30 MHz.
- **Too low:** more than 6 dB below quiet rural. Suspect the calibration, a
  loss missing from the chain, or an inefficient antenna.
- **Too high:** more than 10 dB above city. Local interference or a
  calibration error.

It is a sanity check, not a calibration: P.372 gives medians, and real sites
vary by several dB.

## What goes into recordings

Recordings carry, in the SigMF `global` object (extension namespace `oss`):

    oss:signal_chain         the chain, with every component's data
    oss:frequency_reference  the reference, its lock state and any ppm correction
    oss:level_calibration    the level calibration in use, if any

`core:hw` also names the chain's parts and any receiver filters that were on.
Component serial numbers are removed, like receiver serial numbers, unless
you choose to keep them.

## The Calibration menu

**Receiver > Calibration** in the menu bar opens one Calibration window with
five tabs:

- **Signal Chain:** pick or create the chain on the displayed channel's
  input, add components from the library, reorder or bypass them, see the
  receiver's switchable filters, and read the gain, level correction, its
  uncertainty and the system noise figure at any frequency.
- **Components:** your component library. Add one from a template or blank,
  edit its datasheet figures (passbands, stopbands with rejection, gain,
  noise figure, cable length and velocity factor), and import a Touchstone
  `.s2p` (or two ports of an `.s3p`/`.s4p`) or CSV sweep; warnings show
  under it when the data looks wrong for the part.
- **Antenna:** the antenna's `.s1p` match (return loss, SWR, impedance,
  mismatch loss, with a graph across the sweep), optionally de-embedded
  through the feedline, the chain's input match, the receiver's input
  match, and an antenna factor table for field strength.
- **Frequency Reference:** the receiver's clock (internal, external with
  GPS lock state, or shared), the uncertainty it gives at the tuned
  frequency, and the ppm correction against WWV or WWVH. An
  ⌥-click marker on the carrier can fill in the measured frequency.
- **Levels:** the conditions in force, saved calibrations, the guided
  calibration with a signal source, the band-edge roll-off, entry tables for
  each tier, and the P.372 check.

**Settings > Display > Shade frequencies a filter blocks** outlines, over the spectrum,
every stretch where the chain or the receiver's filters cut the signal by
10 dB or more, so a quiet stretch there isn't read as an empty band. The
waterfall's colors are never changed.

With a level calibration that matches the current settings, levels the app
shows in dBm (background surveys and the noise floor) are referred to the
antenna terminals through the chain. Without one they stay in dBFS.
Recordings made while a chain or calibration is in force carry them in
their metadata.
