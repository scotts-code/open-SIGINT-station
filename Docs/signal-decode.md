# Decode in the inspector

**Decode** works out how the signal in an inspector is modulated, and then
decodes it if it can. It doesn't try every decoder: the modulation leaves only
a few that could fit.

## The answer, step by step

1. **Modulation**: how the carrier is varied, such as frequency shift keying
   (FSK), with its figures: "2-tone FSK, 1,000 Hz shift, 1,200 baud, on an FM
   carrier". Measured
   from the raw signal, with what shows it. When the evidence is thin, the
   answer is that it could not be told.
2. **Probable protocols**: the entries of the app's list whose figures agree
   with everything that was measured. Protocols that measure the same, such as
   FT8 and JS8, are all named.
3. **Confirmed protocol**: a decoder read something that the protocol's own
   checksum or error correction proves. Decoding stops there.

Text modes such as Morse, RTTY and PSK31, and SSTV pictures, carry no such proof. What they give
is shown as read, but not proven.

`IdentityLevel` in SIGINTIdentify names these steps in order. More exact ones,
such as the class of radio, can follow later.

When nothing is confirmed, **Try the Others** runs the remaining decoders that
are allowed on this frequency, over the whole box, in case the measurement was
wrong.

A decoder that reads nothing speaks against its protocol. When no protocol is
left, the answer still gives the modulation: "2-tone FSK, 850 Hz shift, 75
baud. The exact system is unknown." Protocols with the same figures stay
listed, with a note that their decoder read nothing.

For two-tone FSK the general FSK decoder runs last. It shows the bits, and it
confirms a system only when its published sync pattern is in them, such as
KW-46. Encrypted signals are named, never decrypted.

## Where it is not used

The privacy policy is checked before anything is demodulated. In a blocked band,
or when the frequency isn't known, Decode says so and does nothing else. Each
decoder is checked again when it runs.

## One list of modulations

`EncodingFamily` holds the kinds of modulation, with their names and
explanations. `encodings.json` lists the protocols under them, with the figures
that tell them apart, the decoder or recognizer that reads each, and the source
of the figures. The Decode button and the Decode Selection menu both group by
it. What a signal is used for is only a label in the list. How bits become
symbols (`line_code`) is kept apart from the modulation.

To add a protocol, add one line to `encodings.json`. Every decoder in the
Decode Selection menu must be in it; a test checks that.

| Key | Meaning |
|---|---|
| `family` | The modulation |
| `carrier_modulation` | `fm` or `am` when the data rides on a tone inside it, `""` for sent directly |
| `orders` | Number of tones or phases |
| `spacing` | Hertz between tones, or between OFDM carriers |
| `symbol_rate` | Symbols a second |
| `slopes`, `slope_range` | Hertz a second, for chirps |
| `looks_like` | Other families it can measure as: its decoder is tried, but it isn't named as probable |
| `width` | Least and greatest width, hertz |
| `framing` | `hdlc` for frames between HDLC flags |
| `bands`, `only_in_bands` | Where it is usually found, and whether nowhere else |
| `check` | `crc`, `code` (error correction) or `none`: what a successful decode proves |

Only what was measured counts against a protocol. A missing figure is not held
against it.

## How the modulation is measured

`EncodingAnalyzer` works in this order, and stops at the first clear answer.

1. Find the strongest signal in the box: its band and its strongest stretch.
2. **FSK.** Follow the strongest line through windows of many lengths, and look
   for the length at which it rests on a regular grid of tones. The moments at
   which the tone changes give the symbol rate. A run of seven symbols on one
   tone is an HDLC flag in NRZI.
   Two tones far apart, as in HF teletype with an 850 Hz shift, can be weak and
   fade separately, with more noise between them than signal. So each pair of
   narrow lines in the box is checked too: if one is on while the other is off,
   many times a second, they are one FSK signal. Two stations that answer each
   other change too slowly to pass.
3. **A line that stays**: on-off keying if it goes on and off, AM if the level
   varies with what lies beside it, otherwise an unmodulated carrier. A carrier
   is looked at again with 5 kHz either side, because a voice beside it is far
   weaker.
4. **Chirps.** The signal times a delayed copy of itself gives a line whose
   frequency grows with the delay.
5. **Tones inside FM.** The signal is demodulated as FM and step 2 is run on the
   audio. When both the carrier and the audio seem to hold tones, the one with the
   steadier clock wins.
6. **A symbol clock.** FSK if the level is steady, PSK if the phase at the middle
   of the symbols takes a few values.
7. **OFDM.** Each symbol starts with a copy of its end.
8. **Analog.** FM if the level is steady, or a voice on single sideband if it
   rises and falls a few times a second.

On simulated signals it named the modulation at 10 dB SNR in the signal's own
band for packet, D-STAR, P25, RS41, FT8, FT4, RTTY, MFSK16, WSPR, ALE, PSK31,
Morse, LoRa, DRM and others. At 5 dB it still names some, and leaves D-STAR,
P25, FT8 and FT4 undetermined. FT8 and FT4 decoders read weaker signals than that, so
when the modulation can't be told, the protocols usually found at that frequency
and width are tried.
