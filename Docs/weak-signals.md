# Pulling weak signals out of noise

Each tool does its work on a copy: recordings, measurements and decoders use
the samples as they were received.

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
