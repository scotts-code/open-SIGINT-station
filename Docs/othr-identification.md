# Repeating HF sweeps: over-the-horizon radars and other sources

When a measured HF signal is a sweep that repeats at a steady rate, the
inspector ranks the over-the-horizon radars (OTHR) that could have sent it,
says what fits and what doesn't, and lists other explanations. "Unknown" is a
normal answer. Code: `SIGINTIdentify/OTHRRanking.swift`; data:
`SIGINTIdentify/Resources/signatures-othr.json`.

## How it ranks

| Result for one characteristic | Meaning |
|---|---|
| Fits | Agrees with a specific published figure, and was measured closely enough to say so |
| Possible | Inside a published range, or measured too coarsely |
| Counts against it | Not a published figure, but the lists may be incomplete |
| Does not fit | Outside the published range, or more than 1.5 times away from every figure |
| Not known | Not measured, or nobody was found to have published it |

- **Fits:** width and sweep rate both agree with published figures. The pause
  between bursts can stand in for the rate, if the rate is in the published
  range.
- **Partly fits:** one of the two does.
- **Not ruled out:** neither does, and nothing contradicts.
- **Does not fit:** something contradicts, or neither figure is a published one.

Listed figures and published ranges are kept apart on purpose. JORN is
published as sweeping 4 to 80 times a second, which includes most radars, so
being inside that range never names it. The order within a level is not a
probability. Distance is never counted against a radar, because these signals
can travel around the world.

## Where the measurement comes from

- **Identify** measures one sweep after another. It needs a signal well above
  the noise, and doesn't measure the pause between bursts.
- **Find Repeats** adds the sweeps together, so it also works under the noise.
  `RepeatFinding.sweepMeasurement` hands each burst over with the pause to the
  nearest burst on the same frequencies. The pause counts as confirmed only when
  both bursts were followed to a whole sweep and neither was cut off by the box.
  Bursts in a row with nearly equal pauses give their average, because a burst
  whose first path was too weak to see seems to begin a few milliseconds late.
  A recording that doesn't say where it was tuned gets no ranking.

## The burst pattern alone

`BurstSchedule` takes blocks read from a waterfall (start, length, frequency,
width) and needs no I/Q. It supports or counts against a radar, but never names
one: burst lengths are listed so densely that chance agreement is common.
`BurstFinder` finds such blocks in waterfall lines, and `HistoryBursts` feeds
it display history, live or saved. Nothing in the app calls it yet.

## What a signal could measure

`SweepCapability` works out distance detail (c / 2B), the distance where echoes
overlap (cT / 2), the speed where Doppler repeats, and the speed step from the
burst length. It assumes one site and one look per burst. These are limits of
the signal, not signs of what is being watched.

## Other explanations

Chirp sounders, ocean radars, data links made of sweeps, and local
interference are weighed with what was measured: the sweep rate, whether every
sweep is the same, and whether delayed copies arrive.

## What is published

"?" means nothing was found. Every value's source is in its `note` in the JSON
file. Read 2026-12-29.

| Radar | Sweep width, kHz | Per second | Direction | Gaps | On and off |
|---|---|---|---|---|---|
| ROTHR (US) | 4, 8, 16, 25, 48, 50, 100; range 4.17 to 100 | 5.2, 20.8, 25, 26, 31.25, 32, 41.7; range 5 to 60 | Up | None; gated also reported | Bursts of 32, 64 or 128 sweeps, often in pairs |
| JORN (Australia) | 3 to 60, ten figures; range 3 to 90 | 4, 5, 7, 67; range 4 to 80 | Up | None | Bursts; sounder mode 64 or 128 sweeps |
| PLUTO II (UK, Cyprus) | 20; 40 | 50, 25; 12.5 | ? | None | Steady |
| 29B6 Kontayner (Russia) | 3.5, 7, 12, 14, 28 | 40; also 20, 25, 50, 100 | ? | Yes | Steady |
| Kontayner sounder | 10 to 14 | 10 | Down | Yes | ? |
| Foghorn (China) | 10; 20 | 42, 47.7, 50, 66.7, 83.3; 66.7, 83.3 | ? | None | Bursts of a few seconds |
| China, 40 kHz | 40 | 10, 20 | ? | ? | ? |
| China, 160 kHz | 160 | 10 | ? | None | ? |
| OTH-SW (China) | 80; 60; 40 | 43, 86; 43; 86 | ? | None | ? |
| Sunflower (Russia) | 40 to 50 | 20, 29.4, 30, 32.25, 43.5, 87 | ? | Yes | ? |
| Ghadir (Iran) | 45, 60 | 150 to 870, seven figures | Up | Yes | ? |
| Nostradamus (France) | ? | 33.3, one observation | ? | Yes | ? |

ROTHR also has a pause of 234 to 235 ms between bursts (UDXF), and its listed
sweep lengths are all multiples of 0.8 ms, which is our own arithmetic.

Left out, because each rests on one old or unattributed report: a Turkish
radar with PLUTO's figures, Romania (25 kHz, 15.6 per second), an unnamed UK
site (20 kHz, 20 per second), Ukraine (10 kHz, 34.5 per second), and a French
burst system (20 kHz, 6 per second), all from a 2013 list; and three
unidentified signals in the IARU list.

Most figures come from listeners, not from the operators, and two of the
theses disagree with themselves on a bandwidth limit. Treat a match as a lead.
