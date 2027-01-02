# Version 1 plan

One page on what version 1 is, what is in, and what is left. It describes the
main version on January 2, 2027. **Lines marked Proposed are suggestions that
the project owner has not confirmed yet.**

## What version 1 is

A Mac app that runs one receiver, shows its spectrum, measures what it hears,
suggests what each signal is, and decodes the ones with open decoders. It has
passed its tests on real signals, and someone else can build it by following
the instructions.

**Proposed cut line:** version 1 ends with step 2 below, channels on one
receiver. Steps 3 to 5 come after it.

## What is in

| Phase of the original plan | Built | Still open |
|---|---|---|
| 0. Foundations | All of it | Nothing: its test gate has passed |
| 1. Receiver and waterfall | All of it | Sign off the gate |
| 2. Detect and measure | Detection, measurements with uncertainty, WWV calibration, a carrier log | Finding over-the-horizon radar sweeps automatically, one signal log, the gate |
| 3. Mesh and Flipper | Meshtastic decoding and node list, Flipper Zero Wi-Fi scan import | A map of nodes, the gate |
| 4. Identify and decode | Ranked matches in the inspector, 15 decoders, bits workspace | Matching runs only when you ask, the gate |
| 5. Release | 2 of 12 teaching modules, receiver setup notes | The rest: see below |

Also in, though not in the original plan: radar analysis, scanning,
unattended monitoring, memories, the band plan, interference tools, the
ionosphere windows and the self-test.

## What is left, in order

The order of these five steps is decided.

1. **Finish the engine.** Sound, sample intake, monitoring and scanning have
   moved out of the interface code. Still to come: the same move for detections
   and carriers and for the live decoders, a sound mixer, and one station
   object that holds them together.
2. **Channels on one receiver.** Several listeners and decoders at once inside
   what the receiver hears. The screen design is not settled yet.
3. **Several receivers at once.**
4. **Channels across receivers.**
5. **Survey mode.** Runs without a window and keeps one signal log.

The new main window goes in alongside step 1: a toolbar, a details pane, five
menus and a sidebar you can hide. Its design is approved.

## Before the version 1 tag

- [ ] Steps 1 and 2 are in the main version. *Proposed*
- [ ] The phase 1 to 4 gates in the [Mac test checklist](mac-test-checklist.md)
  are signed off on the RSPduo. *Proposed*
- [ ] Every decoder has read a real signal, or its page says that it has not.
  *Proposed*
- [ ] Teaching modules 1 to 5 are written, and the other seven follow later.
  *Proposed*
- [ ] Sample recordings are synthetic only, because the privacy rules keep real
  ones out of the repository. *Proposed*
- [ ] Someone who has never built the app does it from the README alone.
  *Proposed*
- [ ] The main version is tagged, with a list of known limits. *Proposed*

## Proposed to move after version 1

| Item | Why |
|---|---|
| One signal log for everything | It comes with survey mode, step 5 |
| Automatic over-the-horizon radar sweeps | A box and Track Sweep measure them today |
| Map of mesh nodes | The node list does the job |
| FUNcube Dongle Pro+ driver | Most useful once several receivers can run |
| A signed app to download | Needs a paid Apple developer account; building from source works without it |

HFDL, the iPad and iPhone interfaces, direction finding and the modulation
classifier were already set for after version 1. They are in
[future features](future-features.md).
