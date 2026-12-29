# Teaching guide: externals first

This guide teaches the analysis method open-SIGINT-station is built on:
**measure how a signal behaves, with an honest uncertainty, before you try
to say what it is.** It is written for students working alone, for
instructors who build courses from it, and for practitioners who want to
sharpen their own routine.

Every lesson starts on a synthetic recording made by `Tools/sigint-synth`.
Because the tool knows the exact truth of every signal it renders, you can
check your own answers, and see whether your error bars were honest. Each
lesson then suggests an on-air follow-up for when you have a receiver.

## How the guide is organized

The pages follow the [Diátaxis](https://diataxis.fr/) idea of four kinds of
documentation:

- **Tutorials** are the modules below: lessons you work through in order.
- **How-to guides** will be practitioners' playbooks, added later as
  workflows the app can step through.
- **Reference** and **explanation** are the existing pages in `Docs/`, such
  as [measuring signal externals](../phase2-measurement.md) and
  [identifying signals](../phase4-identification.md). The modules link to
  them instead of repeating them.

## Modules

| # | Module | Status |
|---|---|---|
| **A** | **Foundations** | |
| 1 | Spectrum, I/Q and sampling | planned |
| 2 | Decibels, noise and the noise floor | planned |
| 3 | Know your receiver | planned |
| **B** | **Measuring externals** | |
| 4 | [Detecting signals](04-detecting-signals.md) | written |
| 5 | [Frequency, bandwidth and level](05-frequency-bandwidth-level.md) | written |
| 6 | Pulses: PW, PRI and PRF | planned |
| 7 | Sweeps, chirps and scan | planned |
| 8 | Digital modulation from the outside | planned |
| **C** | **Context and identification** | |
| 9 | Allocations, band plans and context | planned |
| 10 | From measurements to a name | planned |
| 11 | Decoding, legally and privately | planned |
| **D** | **Practice** | |
| 12 | Unattended work and reporting | planned |

Modules 4 and 5 come first because they use the most mature parts of the
app. Modules 1 to 3 cover background that 4 and 5 summarize in a few lines.
If those lines are new to you, read the linked free sources first.

## Before you start

You need the app built on a Mac (see the [README](../../README.md)) and the
synthetic scenes. In Terminal, from your clone of the repository:

```
mkdir -p lessons
Tools/sigint-synth --preset basic --out lessons/basic
Tools/sigint-synth --preset comms --out lessons/comms
```

Each command writes a SigMF recording (`.sigmf-meta` and `.sigmf-data`).
Open one with File > Open Recording (⌘O).

**Hide the answers first.** A synthetic recording carries its ground truth
as SigMF annotations, drawn as thin orange boxes on the waterfall. Turn
them off with Analysis > Detection > Show Recording Annotations on Waterfall
before you begin. Turn them back on to check your work.

`Tools/sigint-synth --list-presets` lists every scene. `--seed N` gives a
different random noise pattern with the same signals, and `--noise-dbfs DB`
changes the total noise power. Instructors can use both to make a variant of
an exercise.

## How each module is laid out

1. **Objectives**: what you can do after the lesson.
2. **Time and materials**: how long it takes and the scenes it uses.
3. **Ideas**: the few concepts the exercises need, with free readings.
4. **Exercises**: steps in the app, each ending in a value you write down
   with its uncertainty.
5. **Check yourself**: the answers, in a folded section.
6. **On air**: the same skill on a real receiver.
7. **Workflow steps**: the exercise written as numbered steps. These steps
   will become the lesson's workflow file once the app can step through
   workflows.

## Free sources used throughout

- [PySDR](https://pysdr.org/) by Marc Lichtman: an online textbook on SDR and
  DSP. It is licensed CC BY-NC-SA 4.0, so this guide links to it and does not
  copy from it.
- [Software Defined Radio with HackRF](https://greatscottgadgets.com/sdr/) by
  Michael Ossmann: eleven video lessons under CC BY.
- [ITU-R Recommendation SM.443](https://www.itu.int/rec/R-REC-SM.443):
  bandwidth measurement at monitoring stations.
- [JCGM 100:2008 (the GUM)](https://www.bipm.org/doi/10.59161/JCGM100-2008E):
  how to express measurement uncertainty.
- [SigMF](https://github.com/sigmf/SigMF/blob/sigmf-v1.x/sigmf-spec.md): the
  recording format the app reads and writes.

For deeper study, the modules cite *ELINT: The Interception and Analysis of
Radar Signals* (R. G. Wiley, Artech House), *Fundamentals of Radar Signal
Processing* (M. A. Richards, McGraw Hill) and the ITU *Handbook on Spectrum
Monitoring* (2026 edition).

## Licence

The text of this guide (everything in `Docs/teaching/`) is licensed under
[Creative Commons Attribution-NonCommercial 4.0 International (CC BY-NC 4.0)](LICENSE.md).
You may copy and adapt it for noncommercial use, such as a club or school
course. Credit "open-SIGINT-station contributors" and link to the original.
Commercial use, such as a paid training course, needs a
[paid license](../../COMMERCIAL-LICENSE.md). The app's code
has its own license, for noncommercial use (see [LICENSE](../../LICENSE)).
