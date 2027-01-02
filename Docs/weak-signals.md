# Pulling weak signals out of noise

Tools for signals near or under the noise. Each does its work on a copy:
recordings, measurements and decoders use the samples as they were received,
unless you choose otherwise.

## Which one helps

| What is in the way | Tool | What it needs |
| --- | --- | --- |
| Uneven background, steady carriers | Noise floor leveling | A signal that comes and goes |
| Random noise, and the signal repeats itself | Repeat finder | At least five repeats, no longer than half a second each |
| Short, strong clicks | Noise blanker (Listen) | Clicks shorter than about a millisecond |
| A steady whistle in the voice | Automatic notch (Listen) | A tone that holds its pitch for half a second |
| A steady line at a known radio frequency | My Notches (Listen) | A line narrower than the signal you want |

None of them recovers a signal that is one of a kind and spread as widely as
the noise. Averaging over the signal's own size (the inspector's Smoothing)
is the most that can be done there.

## Repeat finder

Code: `RepeatFinder` in `SIGINTDetect`, with `dsp_repeat` in `CDSPCore`.

Over-the-horizon radars, some sounders and many beacons send one waveform
again and again. The waveform may be far under the noise, but every repeat is
the same and the noise is not. Adding K repeats raises the signal over the
noise by 10 log10(K) dB: 15 dB for 32 of them. The repeat length need not be
known.

1. **Find the length.** Each overlapping window of 1.6 and 3.2 s (0.8 s if
   those find nothing) is compared with itself at every delay from 10 ms to
   half a second. A true repeat matches at its length and at multiples of it.
   Halves, quarters and eighths of the box are tried as well, because the
   noise beside a narrow signal hides it. Narrow lines are limited first: a
   carrier matches itself at any delay.
2. **Refine it** using repeats further and further apart. Four parts of the
   band give four answers, and their spread is the stated uncertainty.
3. **Add the repeats together.** The length and the slow phase turn from
   Doppler shift must both be right, or the last repeats cancel the first.
   Taking away every second repeat leaves the noise alone, which gives a
   fair noise level.
4. **Follow the burst to its ends** by comparing the sum with each part of
   the samples.
5. **Test for a sweep.** Undoing the right sweep rate gathers each repeat
   into one short pulse for each path. This gives the rate, the direction
   and the delays between paths, and the first and last whole sweep.

A find needs repeats that match at one and at two lengths, power over most of
its band (a carrier with hum on it repeats too, but on a few lines), and
either the shape of a sweep or a clear sum.

### In the app

**Find Repeats** is in the inspector, under the waterfall. It lists each burst
with the length of one repeat, the number of repeats, the pause since the burst
before it, the frequencies, the sweep rate and the strength before and after
adding. Two small waterfalls show one repeat as it was received and all of them
added, in the same colors (`RepeatFinding.pictures`). On HF, each burst of sweeps
also opens to the radars that could have sent it, with the pause between bursts
counted ([Repeating HF sweeps](othr-identification.md)). It searches boxes up to
100 kHz wide and their first 30 seconds.

### What it can do

In simulated white noise it finds 1.7 s of repeated sweeps at -11 dB, signal
to noise in the signal's own width, for repeats of 24 to 57 ms. Real signals
fade and arrive by several paths, which costs some of that.

### Limits

- One period only: a waveform that changes from repeat to repeat (voice,
  data) is not found, and neither is one whose repeat length drifts.
- Repeats must match in phase. Over the ionosphere that holds for a second or
  so, which limits the gain for long repeats.
- The first 30 s of a box, up to 100 kHz wide, are searched.
- Delays between paths are known only within one repeat.
- `snrDB` assumes even noise over the box.

## Noise floor leveling

Code: `NoiseLeveling` in `SIGINTDisplay`. For pictures only.

Takes each frequency's own usual level (its lower quartile over the picture)
away, and adds the picture's usual level back. What stays on for more than
about three quarters of the picture counts as background and fades, steady
carriers included. To see a burst, draw the box with some time before and
after it. Under 16 lines nothing is changed. Level first, then smooth.

## Noise blanker

Code: `NoiseBlanker` in `SIGINTAudio`, with `dsp_blanker` in `CDSPCore`.
For listening only, off to start with.

Fades the samples out for about 30 microseconds around any that rise more
than a set amount (12 dB to start with) above the average power. It works on the whole
capture before the channel filter, because a filter stretches a click to
about one over its width: a 5 microsecond click lasts 0.4 ms after a 2.7 kHz
filter. Anything strong for more than about a millisecond is a signal and is
let through. It can't help with noise that is continuous, and a strong
station that varies quickly anywhere in the capture can set it off.

## Automatic notch

Code: `AutomaticNotch` in `SIGINTAudio`. For listening only, off to start
with.

Looks at the audio in pieces of about 0.2 s and puts a 36 Hz wide notch on up
to five narrow tones that hold their pitch for half a second. Tones under
280 Hz are left alone, so CTCSS access tones still get through. Not used for
Morse, data or wide FM.

Whistles on shortwave fade and come back, and some stop and start, such as the
500 and 600 Hz tones of the time station WWV. So a notch stays for 10 s after
its tone was last there, and the pitch is remembered for 3 minutes more: if it
comes back, the notch is on again after about 0.2 s. With five notches in use,
one whose tone is gone makes room for a new tone. Moving the listening
frequency by 1 kHz or more, or changing the mode, forgets them all.

## My Notches

Code: `NotchFilter` and `PlacedNotch` in `SIGINTAudio`, `NotchController` in
`SIGINTUI`. On, but with an empty list, to start with.

Each notch has a radio frequency and a width (120 Hz to start with, 10 Hz to
20 kHz). It works on the channel before the demodulator, so it does the same
in every mode, CW included: the notch's middle is moved to 0 Hz, a
fourth-order Butterworth high-pass takes out half the width on either side,
and the channel is moved back. Up to 12 notches act on one channel at a time,
those nearest its middle first.

The list is kept for each receiver model in `notches.json`, beside the
session. **Receiver's own lines** adds a 200 Hz notch on each line saved as
made by the receiver (Check Signal, the birdie hunt, the site noise survey)
that falls in the capture as it is tuned now.

Live decoders filter their own copy of the signal the same way, if wanted.
Decoding a selection or a file, recordings, measurements and detections always
use the signal as it was received. Hiding notches covers them on the display
with a hatched gray gap; the spectrum is never filled in with a guess.

A notch also removes any real signal inside its width, and can't undo an
overloaded receiver.

## Tried and not used

In simulated tests of a faint burst, wavelet and non-local means smoothing
were no better than averaging over the signal's size. Looking for a hidden
symbol rate was worse than looking for repeats.
