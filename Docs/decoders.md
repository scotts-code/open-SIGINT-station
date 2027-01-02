# Decoders and the privacy gate

Decoders go further than identification: once the measurements say "this
is FT8", a decoder reads the message. They live in
`Packages/OpenSIGINTKit/Sources/SIGINTDecode`.

## The privacy gate comes first (N-12)

Every decoder is a `SignalDecoder` plug-in with a `DecoderDescriptor` (its
id, name and mode tags). Decoders are only ever run through
`DecoderRegistry.run(_:on:)`, which checks the `PrivacyPolicy` first, every
time:

* a decoder whose mode tag is blocked never runs, anywhere (cellular,
  cordless phones, paging, Bluetooth and Wi-Fi payloads, encrypted voice);
* a decoder never runs on a band that touches a blocked band (US cellular
  and PCS, DECT 6.0, 46/49 MHz cordless phones, 900 MHz paging);
* a band with no known RF frequency is refused, because it cannot be
  checked;
* a decoder that names its own bands (`allowedBands`) runs only inside
  them. D-STAR and System Fusion run in the US amateur bands, and in the MARS and CAP bands
  when that switch is on; APRS only in the US amateur bands; HD Radio only in the FM broadcast band; ADS-B only
  at 1089-1091 MHz; weather balloons only at 400-406 MHz.

This is enforced in code, not by convention: `decode` takes a
`DecodeClearance`, and only the registry can create one. A blocked signal
is still detected, measured and identified ("ID only"); its content is
never demodulated.

### Recording and listening

The same policy (`SIGINTCore/PrivacyPolicy.swift`) covers recording and
listening in the blocked bands. Each is checked in the one place everything
goes through, so a new button or schedule cannot miss it:

| What | Checked in | What counts | When it touches a blocked band |
| --- | --- | --- | --- |
| Raw IQ to disk: recordings, saved regions, auto-saves, carrier saves | `IQRecorder` | The whole width of the file | Refused before a file is made. A retune into one stops the recording and keeps what came before |
| Audio: speakers and WAV files | `AudioDemodulator` | The filter's passband only | Silence of the same length; nothing is demodulated |

* **A wide recording that only partly overlaps** is refused, because the
  file would hold the blocked part too. The message gives the nearest center
  frequency that stays clear at the same sample rate.
* **The IQ buffer** still holds everything in memory, since detection and
  measurement work from it. It is never written out: a recording from the
  buffer starts after the last stretch in a blocked band.
* **The waterfall, Listen Zoom and measurements** work everywhere.
* **A recording with no known frequency** can be listened to and saved.
  Decoders still refuse it.

Saving a labeled radar clip writes its file directly, so it asks the policy
itself. Code that writes IQ any other way must call
`PrivacyPolicy.requireRecordable(centerFrequency:sampleRate:)` first.

**Changing it:** `blocksRecording` and `blocksListening` in
`PrivacyPolicy.usDefault` turn each block off for every band, in one line
each. Removing a band from `blockedBands` lifts everything for that band,
decoding included. There is no switch in the app.

The policy is a JSON file the user can edit. `PrivacyPolicy.usDefault` is
the default and is on in every build. The 902-928 MHz band stays open for
LoRa and Meshtastic.

## FT8

`FT8Decoder` is written for this project from the protocol description (S.
Franke, B. Somerville and J. Taylor, "The FT4 and FT8 Communication
Protocols", QEX, July/August 2020). Only the LDPC code's tables are reused,
from ft8_lib (MIT license, see THIRD_PARTY_NOTICES.md).

How it works:

1. **Shift and resample.** The band is cut into slices of up to 4 kHz.
   Each slice is shifted to 0 Hz and resampled to 6400 samples/s, so one
   0.16 s symbol is 1024 samples. The input is complex IQ, so no
   sideband demodulation is needed, and frequencies are read directly as
   RF.
2. **Symbol-matched spectrogram.** One symbol per FFT (rectangular window,
   which suits orthogonal tones), half-symbol steps, zero-padded to give
   3.125 Hz bins, two per tone.
3. **Sync.** The three 7-symbol Costas arrays are searched at every time
   step and bin. The score is the power of the expected tone over the mean
   of the other seven. The best 150 local maxima become candidates.
4. **Soft bits.** For each data symbol, each of the 3 Gray-coded bits gets
   a log-likelihood ratio: the strongest tone with that bit 0, against the
   strongest with it 1.
5. **LDPC and CRC.** The (174,91) code is decoded by belief propagation
   (sum-product, up to 30 iterations), and the 14-bit CRC must hold.
6. **Unpack.** Standard messages (i3 = 1 and 2: calls, CQ forms, grid
   squares, reports, RRR/RR73/73), messages with a long or special call
   (i3 = 4) and free text (i3 = 0, n3 = 0) are decoded. Other types are
   reported by type, with their raw bits.

**Long and special calls.** A call with a prefix or suffix, such as PJ4/K1ABC,
or a special event call does not fit a standard message. Only one is sent in
full; the other station, or the long call itself in a standard message, is sent
as a hash of 12 or 22 bits (`HashedCalls.swift`). The log puts a call in its
place, in angle brackets, if exactly one call heard on that band within an hour
has that hash, and `<...>` if none or several do. The brackets mean it was
worked out, not received: each call heard has a 1 in 4,096 chance of fitting the
12-bit hash of a station that was not. The rules come from the public-domain programs published with
the QEX paper, and WSJT-X 3.0.2 reads the test messages the same way.

The reported SNR follows the FT8 convention (in 2500 Hz). The noise is the
median spectrogram bin over the slice.

Tests (`SIGINTDecodeTests`) check the codec (the generator and parity
tables agree, the CRC catches errors, messages round-trip, BP corrects
noise) and decode synthetic captures through the registry. Every seed
decodes at -17 dB SNR in 2500 Hz. When written, all 5 seeds decoded at
-18 dB, 2 of 5 at -19 dB and none at -20 dB. WSJT-X reaches about -21 dB
with extra passes such as a posteriori decoding and signal subtraction,
which could be added later.

**Not yet checked against WSJT-X on the air.** The tables and the
encoding agree with each other and with the published description. A
real recording decoded side by side with WSJT-X is the next check, on the
Mac with the RSPduo.

## FT4

FT4 carries the same messages as FT8, faster: transmissions of 5 s in slots of
7.5 s, with four tones 20.8 Hz apart. `FT4Decoder` is written for this project
from the same QEX paper. It uses a receiver of its own (`SlotReceiver`, with
`dsp_slots.cpp` in the C++ core), which looks harder for weak and fading
signals than FT8's:

1. **Search.** The four 4-symbol sync blocks are compared with the signal at
   steps of a quarter symbol and a quarter tone, each block with its phase.
   The first or the last block may be missing. The best 120 places are tried.
2. **Settle.** Time and frequency are refined for each place, and at least 43%
   of the sync symbols must have the right tone as the strongest.
3. **Soft bits.** Four symbols at a time are read as one, then two, then one:
   long runs help with weak steady signals, short ones with fast fading. The
   strength is followed over about 10 symbols.
4. **Correction.** The tones and the error-correcting code are read in turns,
   up to 4 times. If that does not settle, the likeliest codeword is searched
   among those that change up to 2 of the most reliable bits.
5. **Refusal.** The CRC must hold. The tones that were sent must also stand
   out over the others (2.5 times their power, 2.95 after a search), and after
   a search at most 27% of the bits may have been wrong.
6. **Again.** Each transmission read is taken out of the signal, and the band
   is searched again, up to three times, for weaker ones under it.

Measured when written, of 100 signals each, SNR in 2500 Hz: in steady noise all
were read at -15 dB, about 90 at -16.5 and 70 at -17; with two paths fading at
1 Hz, about 90 at -13 dB. Nothing was read from 1,430 stretches of 8 s of loud voice-like
sound, and 130 each of noise, FT8, RTTY, PSK31, MFSK16, Morse, drifting
carriers and clicks, all made by computer.

Checked with WSJT-X 3.0.2 both ways: it reads the test signals made here, and
on three published recordings this decoder reads every message WSJT-X reads.
Live on 20 m it read signals from -6 to -15 dB.

Not handled: Field Day and RTTY contest messages, which are left out.

## WSPR

`WSPRDecoder` is written from the published protocol description (J.
Taylor's WSPR documentation and A. Talbot (G4JNT), "The WSPR Coding
Process"). Type 1 messages carry a call, a 4-character locator and power
in dBm in 50 bits. The bits go through a K = 32, rate 1/2 convolutional
code (polynomials 0xF2D05351 and 0xE4613C47), bit-reversal interleaving,
and a 162-bit sync vector. The result is 162 symbols of 4-FSK with
1.4648 Hz tone spacing and 0.683 s symbols.

The receiver:

1. resamples each slice of up to 300 Hz to 375 samples/s, which gives 256
   samples per symbol;
2. builds a symbol-matched spectrogram with half-symbol steps and
   quarter-tone bins;
3. normalizes each frame by its median bin, the noise;
4. correlates the sync vector over time and frequency;
5. turns each candidate into soft bits, where each data bit chooses
   between tone `sync` and `sync + 2`;
6. de-interleaves and decodes with the Fano sequential algorithm (a
   Viterbi decoder is impractical for K = 32);
7. accepts a decode only if re-encoding it matches the strongest tone in
   at least 60 of the 162 symbols.

Tests decode two beacons at -20 and -24 dB SNR in 2500 Hz through the
registry. Every seed decodes at -26 dB. When written, all 5 seeds decoded
at -28 dB with no frequency drift.

Not yet handled:

* frequency drift, which WSJT-X searches;
* type 2 and 3 messages (compound calls, 6-character locators);
* a check against WSJT-X on the air.

## ALE

Automatic link establishment, second generation (MIL-STD-188-141 Appendix A,
FED-STD-1045A). HF stations sound to say they are there, and call each other,
with addresses of up to 15 characters sent in the clear.

* **What it reads:** who sounds and who calls whom ("Sounding from ALPHA1",
  "Call to BRAVO2 from ALPHA1"). Commands and text messages in the same
  transmission are noted as being there but never shown.
* **Where:** the inspector reads the addresses by itself once it has confirmed
  that a boxed signal is ALE. Decode Selection also offers ALE. It is not a
  live decoder yet.
* **How:** the three copies of each word are added up, then the Golay (24,12)
  code corrects up to three wrong bits in each half. A word needing more than
  four corrections in all is dropped. "…" after an address means the next word
  was lost, so there may be more of it. "Start not read" means the
  transmission did not open with the sender's address, so it may be a call.
* **Not readable:** linking protection scrambles whole words. They still
  arrive intact, but hold no valid address, and the result says so.
* **Limits**, from synthetic soundings of six words (SNR in 2500 Hz, 10 of
  each): all read at -6 dB in steady noise. Over two fading paths 2 ms apart,
  all at 0 dB, 8 of 10 at -3 dB. Below that, addresses were cut short but none
  was wrong. A public sample recording of a real call was read too.

## CW (Morse code)

`CWDecoder` reads keyed carriers as text, from 5 to 60 words a minute. It is
written for this project; the code table is Recommendation ITU-R M.1677-1.

1. **Find the carriers.** Peaks of the averaged spectrum in the band,
   compared with the noise beside them. Weak peaks close to a strong one are
   its keying clicks and are left out. A box may hold up to 12 signals.
2. **Read the keying and the timing together.** Each signal is shifted to
   0 Hz at 1000 samples/s. For each speed, dynamic programming finds the most
   likely sequence of dots, dashes and gaps from the level at each instant
   (key down or only noise) and from how long each part should last. The
   level follows fading. The speed that fits best wins, and the dots, dashes
   and short gaps found then measure it more closely.
3. **Spacing.** Practice transmissions send quick characters with longer gaps
   between them; gaps stretched up to about 3 times are read as such.
4. **Refuse what is not Morse.** Noise, voice and data signals give dots and
   dashes too. Text is shown only if there are at least 3 characters, the
   lengths fit, at least 8 in 10 patterns exist, and at most half the
   characters are single dots or dashes. So a lone "K" or "R" with a long
   pause around it is not shown, nor is very uneven hand keying.

A pattern that is no character shows as `*`. Procedural signals sent as one
character show as `<AR>`, `<SK>`, `<KN>`, `<AS>` and `<BK>`; `=` is the break
sign. "SNR" is for the key-down level in 2500 Hz, as for FT8.

On synthetic signals at 20 words a minute it makes no errors at -6 dB SNR and
about one character error in 20 at -9 dB. Not handled yet: two signals less than about
100 Hz apart, and fading much faster than once in 5 s.

## RTTY (radioteletype)

`RTTYDecoder` reads start-stop Baudot text sent with two tones: 45.45, 50, 75
and 100 baud, with tones 85, 170, 200, 425, 450 or 850 Hz apart. It is
written for this project; the code is Recommendation ITU-T S.1 (ITA2), with
the American figures for amateur signals.

1. **Find the tones.** Pairs of peaks in the averaged spectrum that are one
   of the usual shifts apart. 85 Hz is tried only when it is chosen.
2. **Measure both tones.** The power of each is taken over one bit, at 16
   places in every bit. Each tone's level is followed separately, because
   fading often takes one and leaves the other; each bit is judged by
   whichever tone tells more.
3. **Fit characters.** Dynamic programming finds the start elements, five
   bits and stop elements that fit the whole stretch best, with 1, 1.5 or 2
   stop bits, or any wait between characters typed by hand.
4. **Speed and sense.** Every speed is tried with either tone as mark. The
   reading that explains the most signal wins.
5. **Refuse what is not RTTY.** Start and stop must be in place nearly
   everywhere, exactly one tone must be on, and little may be sent between
   the tones, which tells RTTY from MFSK16 and its 16 tones. If two tones are there but no
   text, the app says that: the signal may be encrypted or use another code.

Signals of about 45 baud with a narrow shift are taken as amateur ones: a
space brings the letters back, and the figures are the American ones. All
others keep the figures shift until letters are sent, as weather stations
expect. The frequency shown is the mark tone. "SNR" is in 2500 Hz.

On synthetic signals it makes about 2 errors in 100 characters at -5 dB SNR,
and about 3 in 100 when each tone fades by 26 dB in turn. It reads signals made by the
program minimodem, and minimodem reads the test signals made here. Off the air it
has read W1AW's bulletins on 80 m, live and from saved boxes. Not handled: RTTY sent as audio tones on an FM channel, and
speeds or shifts outside the list. Those the FSK decoder below describes.

## FSK (any two-tone signal)

`FSKDecoder` describes a two-tone signal whatever it carries: its shift, its
speed and its raw bits, and the name of the system when the bits hold a published sync
pattern. It gives no text, and it never decrypts anything. It is written for this project.

1. **Tones far apart.** Pairs of peaks in the averaged spectrum, smoothed by several
   widths because the speed is not known yet. Each tone is measured by itself, as for RTTY, so
   fading may take either one. The moments at which the signal changes tone fall on a clock,
   which shows as a line in their spectrum: that is the speed. The pair with the clearest clock is the signal.
2. **Tones close together.** With a shift of about the speed or less the two peaks run
   into one. Then the frequency is followed over time, and read as two levels.
3. **Refuse the rest.** When one tone is there the other must not be, bit by bit. That
   tells one signal from two beside each other, such as two Morse senders. The level of close
   tones must be steady, which tells FSK from PSK and voice.
4. **Two speeds.** Some modems send 50 baud data on a 75 baud clock. Both are given.
5. **Patterns.** See the table. Without one, the app says that the system is unknown; bits that
   repeat, or a frame in which one place never changes, are mentioned.

| Found in the bits | Named | Source |
| --- | --- | --- |
| Every 7th bit follows x^31 + x^3 + 1 | KW-46 sync pattern (US Navy and NATO fleet broadcasts, encrypted) | Published analyses by i56578-swl |
| A 64-bit sync sequence, up to 6 bits wrong | KG-84 sync pattern (military teletype links, encrypted) | Published analyses by i56578-swl |
| Seven-bit characters with four of one tone, 100 baud | SITOR or NAVTEX | ITU-R M.476 |
| Ten-bit characters, the last three counting zeros, 100 baud | Digital selective calling (DSC) | ITU-R M.493 |
| Frame sync of POCSAG or FLEX | Pager. Paging messages are private: the bits are not shown | Published formats |

Bits are 1 for the upper tone, 0 for the lower one and ? where fading or noise hides it,
32 to a line, or in whole frames when the frame is known. "SNR" is in 2500 Hz, as for RTTY. RTTY text is pointed to the RTTY decoder.

It reads 20 to 20,000 baud, shifts from 40 Hz, and needs at least 60 bits. KW-46 needs about 15 s
of a good signal, more of a weak one. On synthetic signals from 85 Hz shift at 50 baud to
20 kHz at 10,000 baud, 15 dB over the noise in a width of the speed, every one is measured within 2% and fewer
than 1 bit in 100 is wrong. Nothing is found in noise, FT8, PSK31, MFSK16, Morse, drifting carriers,
voice-like sound and clicks. Off the air it has named KW-46 on two frequencies, from saved boxes. Not
handled: signals with four or more tones, and two tones sent as sound on an FM channel.

## PSK31

`PSK31Decoder` reads two-phase PSK31 (BPSK31) keyboard text. It is written
for this project; the code table is Recommendation ITU-R M.2034.

1. **Find the signals.** Peaks about 40 Hz wide in the averaged spectrum,
   compared with the noise beside them. A box may hold up to 12 signals.
2. **Frequency and timing.** Squaring a two-phase signal leaves a steady line
   at twice its frequency error. The timing comes from the dips in amplitude
   where the phase turns over.
3. **Bits.** A filter shaped like one symbol takes the noise off. The phase of
   each symbol is compared with that of the 10 on each side, which follows
   slow drift. The most likely whole sequence is chosen, because symbols
   overlap a little. A phase that stays is a one; a phase that turns is a zero.
4. **Refuse what is not PSK31.** The phase must fit, the signal must stand
   above the noise, at least 85% of the bits must be in codes that exist, and
   there must be 5 characters or more.

On synthetic signals it makes under 1 error in 100 characters at -8 dB SNR (in
2500 Hz) and about 15 in 100 at -12 dB. It has read a bulletin from W1AW off the
air. Not handled: QPSK31, PSK63 and
faster, and PSK31 sent as audio tones on an FM channel.

## MFSK16

`MFSK16Decoder` reads MFSK16 keyboard text: one of 16 tones at a time,
15.625 a second and 15.625 Hz apart, with error correction. It is written for
this project from the description and code table its authors published.

1. **Find the tones.** The place, timing and fine frequency where one of 16
   neighboring tones stands out most, all the time.
2. **Soft bits.** Each tone carries four bits (Gray coded). How much stronger
   one tone is than the others says how sure each bit is.
3. **Undo the spreading.** Each character is spread over 30 tones (about 2 s),
   so a short fade or crash of static takes only a part of it.
4. **Correct errors.** A soft Viterbi decoder finds the bits that fit the rate
   1/2, length 7 convolutional code best. Either order of the tones is tried.
5. **Refuse what is not MFSK16.** Nearly everything received must fit the
   code; noise and other signals fit to about 80%.

On synthetic signals it makes no errors at -8 dB SNR and under 1 in 100
characters at -12 dB; at -16 dB it shows nothing. It has read a bulletin from W1AW
off the air at about -3 dB. Not handled: MFSK8, MFSK32,
Olivia and other modes with many tones, and pictures.

Both show the lowest frequency they use: PSK31's carrier and MFSK16's lowest
tone. A backspace takes the last character away. Long signals are read in
pieces of 20 s, so slow drift does no harm.

## APRS

`APRSDecoder` reads APRS packets: positions, messages, weather, objects and
telemetry that stations send on FM, 1200 bits a second as two tones, in AX.25 frames.
The tones are usually 1200 and 2200 Hz (Bell 202). Some modems send 1300 and
2100 Hz (V.23) instead, and those are read too. It is written for this project from the
AX.25 2.2 and APRS 1.0 protocol documents. It only receives: nothing is sent to
APRS-IS or anywhere else.

Two receivers work on each burst, and a packet both find is listed once:

1. **The usual way.** FM is turned into sound and the strengths of the two tones
   are compared, with five different balances between them, because some radios
   weaken the higher tone and some do not. It keeps up with a sender whose bit
   clock is off.
2. **For weak signals.** FM turned into sound falls apart below about 10 dB. This
   receiver follows the phase of the radio signal itself and finds the row of
   bits that fits it best, while it narrows down the tuning, the deviation and
   the tones. Real transmitters hum and swing by tens of hertz while they send, so
   it measures the swings, takes them out and reads the packet again. It runs
   only where something looks like a packet.
3. **Repair a few bits.** When the check fails, up to three of the least certain
   bits are tried the other way. With so many tries the check alone could pass
   by chance, so a repaired packet counts only when two different readings of
   it give the very same one.
4. **Refuse what is not a packet.** The 16-bit check at the end of the frame must
   be right, and the addresses must be real AX.25 addresses.

Positions are read in plain, compressed and Mic-E form and from raw GPS
sentences, with symbol, course, speed and altitude. Impossible ones are refused.
Bytes that name the radio's make are left out of the comment, and so are bytes
that cannot be read and an altitude the sender garbled. "Repeated by" names the
last repeater in the path by its call sign; a shared address such as WIDE2 names
no station, and the message says so when nothing else is given. A fixed station's
power, antenna height, gain and direction (a code such as PHG5132) are shown
in words beside the code, in blue italics: the app's own words, not the sender's.

On synthetic packets the weak-signal receiver read 59 of 60 at -2 dB SNR (in 12.5 kHz),
52 at -3 dB and 60 at 3 dB. With 1300 and 2100 Hz tones and 5 kHz deviation it read 46 of 60 at -2 dB
and 58 at 0 dB. With fading five times a second at 25 dB it read 40 of 40. Of eight
real packets between -2.4 and -0.1 dB, all sent on by one station with these tones, that deviation and an
unsteady carrier, it read four. It found no packet in 25 minutes of noise, 5 minutes
of random tones and 5 minutes of synthetic voice. Known limits: the weak-signal
receiver needs the sender's bit clock within about 0.5%, and 9600 baud and
300 baud (HF) packet are not read.

## SSTV

`SSTVDecoder` reads slow-scan TV: still pictures sent as sound, where the pitch
(1500 to 2300 Hz) is the brightness. It is written for this project from
published descriptions of the modes: Martin M1 and M2, Scottie S1, S2 and DX,
Robot 36 and 72, PD50 to PD290, Wraase SC2-180 and Pasokon P3, P5 and P7, on
either sideband and on FM.

1. **Find the start.** A header of tones names the mode. When it was missed, the
   steady beat of the line pulses names it, and the picture starts partway down.
2. **Follow the pitch** through each line, over a longer stretch when the signal
   is weak.
3. **Straighten the picture.** The line pulses show how far the sender's clock is
   from ours; the lines are read again with that corrected, so the picture does
   not lean.
4. **Stop** when the line pulses have gone.

On synthetic signals it finds the header down to -7 dB SNR (2500 Hz, Robot 36)
and a picture without a header down to about 0 dB. It found no picture in 3 hours
of noise and 3.9 hours of other signals and voice. Known limits: one picture at a time
in each band; a picture joined late is drawn from the top; Martin M3 and M4,
Scottie S3 and S4, black and white modes, AVT and the call sign some programs send
after a picture are not read. The MIT-licensed
program [pySSTV](https://github.com/dnet/pySSTV) made test pictures to check it
against; it is not part of the app.

## SELCAL

`SELCALDecoder` reads selective calls: two pairs of steady tones that a ground
station sends to ring one aircraft, so that its crew need not listen all the time. It shows
the four-letter code that was called, such as AB-CD, with its time and frequency. The
code names an aircraft only in a registry that the app does not have.

It is written for this project from the published tone table (ICAO Annex 10, Volume III),
with the 16 tones that were added in 2022.

1. **Find carriers.** A call is sent with its carrier, even on upper sideband. Every
   line in the band with two tones above it is looked at closely, so a whole route
   band is searched at once, and the receiver need not be tuned exactly.
2. **Read the tones** above that carrier. Two must stand out with nothing else near
   them, which rules out voice and music.
3. **Check the timing.** Each pair must last about 1 s, with a gap of about 0.2 s, and
   all four tones must differ.

On synthetic calls it reads nearly all down to -16 dB SNR (2500 Hz, for each tone). It found no
call in 6 hours of noise, nor in synthetic voice, music and steady lines. Known limits:
a call without a carrier is not read, and two calls at once on one channel are not told apart.

## D-STAR

`DStarDecoder` is written from the published standard ("Technical
Requirements for Wireless System of D-STAR", Japan Amateur Radio League,
version 6.0). It reads the digital voice (DV) mode: 4800 bit/s GMSK in a
channel about 6 kHz wide. It shows who is calling whom and through which
repeaters, the 20-character message, and the slow data sent beside the
voice. **The voice itself is not decoded.**

The receiver:

1. moves the band to 48 kHz, 10 samples a bit; a box wider than 15 kHz is
   first narrowed to its strongest 6 kHz;
2. takes the frequency of each sample and looks for the header's sync
   pattern, either way up (an inverted spectrum works too). The sync also
   gives the carrier offset and the deviation;
3. undoes the header's scrambler and interleaver and decodes its rate 1/2
   convolutional code with a soft Viterbi decoder;
4. shows a header only if its CRC holds;
5. follows the voice frames from one data sync (every 0.42 s) to the next
   and reads the slow data between them, until the sync is lost;
6. starts from two data syncs 0.42 s apart when the start was missed, and
   takes the callsigns from the slow data, where radios repeat them
   ("joined after the start");
7. then tries again for transmissions too weak for that
   (`DStarWeakReceiver`), from the carrier's phase instead of its frequency.
   Squaring the signal leaves two steady lines 4800 Hz apart, which give the
   carrier; the bits come from a matched filter and a phase followed over 25
   ms. The header must still pass its CRC. A message that repeats through the
   transmission is added up from its copies; a letter that is still in doubt
   shows as `?`.

Slow data has no error correction, so on a weak signal a message or data
line can hold wrong characters. A header repeated in slow data still has
to pass its CRC.

Tests decode made-up signals with 25 dB SNR in 6.25 kHz, off tune by 1.5
kHz, with an inverted spectrum, with the start missing and from an 80 kHz
wide box; at 10 dB at least 5 of 6 headers decode, and at 3 dB
at least 5 of 6 with the weak-signal receiver (at most 1 without it). By hand it was also run on
three recordings of real transmissions, one of them weak (not kept here): callsigns, a
message and position lines came out of them.

The SNR is in 6.25 kHz, over the header: the signal's level is steady and
noise makes it vary, which tells the two apart. The header's corrected bits
are in the CSV export as `bitErrorRate`.

Bands: the US amateur bands. **Settings > Decoders > Include MARS and CAP bands** adds
138-144 and 148-149.9 MHz, where NTIA's [federal spectrum use
summary](https://www.ntia.gov/files/ntia/Spectrum_Use_Summary_Master-06212010.pdf)
(2010) lists the Military Auxiliary Radio System and the Civil Air Patrol.
It is off by default.

Not yet handled:

* the 128 kbit/s data mode on 1.2 GHz (DD) and fast data in the voice
  frames;
* Decode Recording, because D-STAR has no standard frequency to look on:
  open the recording and use Live D-STAR or Decode Selection.
* slow data and late joining on signals that only the weak-signal receiver
  can read: those give the header and the message.

## P25 Phase 1

`P25Decoder` reads who is talking on a P25 Phase 1 channel (4800 symbols a
second, C4FM or CQPSK, 12.5 kHz wide): the calling radio's number, the
talkgroup or radio it calls, the network code (NAC), whether the emergency
flag is set, and whether the call is encrypted. **The voice and packet data
are not decoded, and nothing is ever decrypted.**

The receiver (`FourLevelReceiver`, shared with System Fusion):

1. moves the channel to 48 kHz, 10 samples a symbol, and finds the frame
   sync in the signal's frequency, either way up. The sync also gives the
   carrier offset and the size of the four frequency steps;
2. filters again around that carrier and reads the symbols;
3. corrects the network identifier (BCH), which says what kind of frame it
   is, and refuses it past 8 wrong bits;
4. corrects the words of the header and voice frames (Golay or Hamming, then
   Reed-Solomon);
5. puts the frames of a call together. What a badly damaged frame says counts
   only if a second frame agrees.

Encryption goes by the marker sent in the header and in every second voice
frame: 80 means not encrypted. Any other number is shown as sent, with the
cipher's name where it is certain and the key's number. The key itself is
never sent. If no marker could be read, the line says "encryption not read"
and never "not encrypted". `DecodedMessage.encryption` holds the same facts
for other code.

A control channel and packet data are listed as such, one line each.

Tests use made-up signals: group, radio to radio, emergency and encrypted
calls, 1.2 kHz off tune, inverted, and from a 100 kHz wide box. At 8 dB SNR in
6.25 kHz ten of ten calls were read, at 7 dB nine, at 6 dB four. By hand it
was also run on four recordings of real transmissions (not kept here), one of
them CQPSK: every call in them was read. All of those were unencrypted, so
encrypted calls have been tried only on made-up signals.

It has no band limit beyond the privacy policy's blocked bands. Not handled: Phase 2 (TDMA), following calls on a
trunked system, and calls whose link control is itself encrypted or in a
maker's own format.

## System Fusion

`FusionDecoder` is written from Yaesu's published "Amateur Radio Digital
Standards" (version 1V01). It shows the caller, whom they call, and the
repeaters' call signs. **The voice is not decoded.** The signal has the same
speed and levels as P25's; each frame of 0.1 s starts with a sync and its
frame information (Golay and convolutional code, CRC), and the call signs come
in the header, the terminator and, a field a frame, beside the voice. Each
block must pass its CRC. Call signs are read in the two modes that send voice
with data, so a call joined late is named within a second; in full-rate voice and data
modes they come from the start or the end.

System Fusion has no encryption marker, so the app says nothing about it.

Tests use made-up signals in the wide and narrow setting, 1 kHz off tune and
joined late. At 8 dB SNR in 6.25 kHz ten of ten were read, at 7 dB nine, at
6 dB two. By hand it was also run on one recording of a real repeater. The
bands are D-STAR's. Not handled: position and the other data beside the voice.

## ADS-B

Aircraft say where they are twice a second on 1090 MHz, in the clear.
`ADSBDecoder` reads those messages (ADS-B) and the other replies of the same
kind (Mode S) that aircraft send when a radar asks. It is written from the
public description of the signal (J. Sun, ["The 1090 Megahertz
Riddle"](https://mode-s.org/1090mhz/), 2nd edition), not from another
program's code.

What it shows for each aircraft: flight, US registration, type, altitude,
climb, speed, direction, position, squawk and when it was last heard. The
registration is worked out from the aircraft's address, because the FAA
hands both out in the same order. Nothing is looked up on, or sent to, the
internet.

The receiver (`dsp_modes.cpp`):

1. cuts out 2.4 MHz around 1090 MHz and interpolates it to about 8 MS/s, so
   that a message can be read at the right moment whatever the receiver's
   sample timing;
2. looks for the preamble, four 0.5 microsecond pulses;
3. reads each bit as the stronger half of its microsecond, at a few start
   moments, until the 24-bit parity check holds;
4. puts one wrong bit right, but only for an aircraft already heard.

Most replies hide the aircraft's address in the parity check, so noise could
pass for one. They count only for addresses heard openly in the last minute,
and an aircraft is listed only after its second message.

`AircraftTracker` puts the messages together. A position is sent in two
halves, even and odd; the first position must come up twice, and a jump
faster than 1,500 knots is not believed until it repeats. A squawk is shown,
or changed, once it is heard twice in a row, whatever the code. A first
altitude, or one the aircraft could not have reached since the last, must
repeat too, however high or low it is. An aircraft leaves the list 5 minutes after its last message.

**Send to map programs on this Mac**, at the bottom of the Aircraft tab,
gives other programs what the receiver hears:

| Port (can be changed) | Format | Read by |
| --- | --- | --- |
| 30005 | Beast, binary: the messages as received, with time and level | readsb and most feeders |
| 30003 | BaseStation (SBS), text: what the messages say, with positions worked out | most map programs |

The app listens on 127.0.0.1, so only programs on the same computer can
connect. It connects to nothing itself, and it is off at every launch.
Recordings are not sent, so that old messages never pass for live ones. In
the text format an aircraft appears after its second message, a squawk
or an altitude once it is believed, and speed through the air is left out, because the
format has no place for it. Checked with readsb 3.16.23 reading each port:
it gave the same positions, altitude, squawk, flight and speeds. A map or
feeder program may use the internet itself; that is up to the person who
sets it up.

One such map program is AirBear, free in the Mac App Store: add an ADS-B
(SBS) source with host 127.0.0.1 and port 30003. If its map opens on an
empty area, zoom out and go to your own area first. Its Follow button does
nothing for an aircraft that has sent no position.

**The sample rate matters.** The pulses need about 2 MHz of clean bandwidth.
The share of messages read in simulated signals, by signal-to-noise ratio in
2 MHz:

| Capture | 10 dB | 12 dB | 15 dB | 20 dB | 30 dB |
| --- | --- | --- | --- | --- | --- |
| 2.4 MHz wide, 3 MS/s | 52% | 97% | 100% | 100% | 100% |
| 1.5 MHz wide, 2 MS/s (RSPduo at 2 MS/s) | 0% | 1% | 3% | 9% | 25% |

So use 5 MS/s or more with an RSPduo, where its filter opens to 5 MHz, and
8 MS/s or more with a HackRF. The app says so when the band is too narrow.

Checks: the worked examples in the book; 9,000 random messages gave the
same fields as pyModeS 3.7; and on the same simulated file at 2.4 MS/s it
read 89% of the messages at 12 dB where dump1090-mutability 1.15 read 39%
(both without repairing bits). It has read real
aircraft with an RSPduo at 6 MS/s.

Not yet handled:

* 978 MHz (UAT), which many small US aircraft use instead. Ground stations
  repeat most of those on 1090 MHz near busy airspace, and they are listed;
* positions of aircraft first heard on the ground, and the distance to an
  aircraft: both need the station's location, which the app does not ask for;
* a map.

## Weather balloons (radiosondes)

A weather balloon carries a radiosonde: a small transmitter that reports its
position and the air around it, in the clear, between 400 and 406 MHz.
`RadiosondeDecoder` reads the two kinds the US National Weather Service
flies ([its list of stations](https://www.weather.gov/media/upperair/Documents/Upper%20Air%20Sites%20Ground%20Equipment%20and%20Radiosonde%20Types.pdf)),
which are common in the rest of the world too:

| | Vaisala RS41 | GRAW DFM-09 and DFM-17 |
| --- | --- | --- |
| Signal | two tones, 2.4 kHz either side, 4,800 bits/s | two tones, 1,250 bits/s, each bit sent as two halves |
| Sent | one frame a second, 0.6 s long | without a pause, a frame every 0.224 s |
| Errors | Reed-Solomon code and check sums | Hamming code only |
| Shown | position, height, climb, speed, direction, temperature, humidity, battery, and pressure from an RS41-SGP | position, height, climb, speed, direction and temperature |

US stations [release balloons twice a day](https://www.weather.gov/upperair/factsheet),
up to an hour before 00:00 and 12:00 UTC, and more often in severe weather. A flight takes about two
hours. Each station uses a frequency of its own, so the live decoder
searches all of the band that the capture holds.

It is our own code. The layout of the frames comes from
[bazjo's description of the RS41](https://github.com/bazjo/RS41_Decoding) and
from two openly licensed receivers,
[sondedump](https://github.com/dbdexter-dev/sondedump) (MIT) and
[ra-firmware](https://github.com/einergehtnochrein/ra-firmware) (BSD),
which agree with each other except where noted below.

The receiver (`SondeReceiver`, `dsp_fsk.cpp`):

1. looks for signals about 9 kHz wide that stand out from the noise, and passes over steady tones;
2. cuts 12 kHz around each, and searches it for the bits that start a frame of either
   kind, with the tones either way around;
3. measures the middle, the distance of the tones and the clock from those bits, then reads each bit
   together with the two on either side, by the phase of the signal. If that gives no
   valid frame, it goes by the frequency alone;
4. repairs the frame, and drops every part that fails its check. A DFM has
   no check sum, so a block is used only if each of its words is clear.

On simulated signals it reads nearly every RS41 frame at a signal-to-noise
ratio of 5 dB in 10 kHz and about 8 in 10 at 4 dB, and about 7 in 10 DFM frames at 1 dB.

`SondeTracker` puts the frames together. Some things take time or are limited:

* **RS41 temperature and humidity.** The sonde sends its calibration in 51 pieces, one a
  second, over and over. Temperature needs 5 of them in a row, humidity 23,
  so the values can take up to 51 seconds to appear, longer when frames are lost.
  Humidity is brought from the heated sensor's temperature to the air's
  with Hyland and Wexler's formula.
* **DFM temperature and humidity.** The DFM-17 uses another thermistor and another
  resistor beside it than the older kinds. The app takes both from
  [dfm17-temperature](https://github.com/h3lix1/dfm17-temperature) (CC0), which was checked
  against the US weather service's own soundings, and from the thermistor's data
  sheet. A DFM-09 can send its serial number the way a DFM-17 does: it would
  then be listed as a DFM-17 and read about 10 degrees off. How
  humidity is sent is not described in any source we can use, so it is not shown.
* **DFM serial number.** It comes in two halves without a check, so it shows after the
  first two and is put right if later ones differ.
* **Height** is by GPS. A DFM gives it above sea level, an RS41 above the
  WGS 84 ellipsoid, which lies up to 100 m from sea level; the difference is not
  corrected.

The military RS41-SGM encrypts its data. It is listed with its serial number
and the word "encrypted", and nothing more is tried.

Checks: 41 of 41 frames of a published recording of an RS41-SGM came out
exactly as published with it, and two published RS41 frames passed every check.
The sensor formulas were worked out a second time in another language, with
the same result, and with the calibration of two real RS41 the humidity came
within 0.3 percentage points of the reference at 8 points between 2 and 32 km.
Real recordings of both kinds from
[libsonde](https://github.com/SondeFox/libsonde)'s tests gave the serial numbers, positions and heights
listed there, and the DFM-17's temperature within a degree. No balloon has been received with this app yet.

Not yet handled: other makes (Meteomodem, Lockheed Martin, Meisei and others), the
measurements of extra instruments such as ozone sondes, and a map. Nothing is sent to,
or looked up on, the internet.

## In the app

Live text shows in the **Decode** panel under the waterfall (see
[the panel](controls.md#decode-panel)), and what was found in a box shows beside the box.
Everything is also in the **Decode** menu and the **Decoders**
window (⇧⌘K), which keeps the whole log. Every decode goes through `DecoderRegistry`, so the privacy
policy is checked before any band is cut out or demodulated; a refused
band is listed in the window and the system log, and nothing else happens
to it.

**Live decoding** (Decode > Live FT8 / Live FT4 / Live WSPR / Live Meshtastic /
Live D-STAR / Live P25 / Live System Fusion / Live CW to Text / Live RTTY to Text / Live FSK Shift, Speed and Bits /
Live PSK31 to Text / Live MFSK16 to Text / Live APRS / Live SSTV Pictures / Live SELCAL Aircraft Calls / Live ADS-B Aircraft /
Live Weather Balloons, all off by default) works while a receiver streams; turning
one on shows its tab in the Decode panel, which says what it is doing. What the panel
lists and says is worked out in `DecodePanel.swift`, apart from its views; Add Decoder asks
`DecoderPlan.make` where each decoder would read. Live
Meshtastic, Live D-STAR, Live P25, Live System Fusion, Live CW to Text, Live RTTY to Text, Live FSK, Live PSK31 to Text,
Live MFSK16 to Text, Live APRS, Live SSTV Pictures, Live SELCAL Aircraft Calls, Live ADS-B and Live Weather Balloons also work on a recording being played, with the
recording's own times; a recording that loops is listed once. For every standard frequency
inside the clean part of the capture (FT8 and FT4 dial + 100 to 3100 Hz, WSPR dial
+ 1390 to 1610 Hz; Meshtastic on the chosen presets' channels) the app cuts
a narrow band out of the raw IQ buffer once a second (`NarrowbandTap`:
filtered and decimated by the C++ core in overlapping chunks, with the
mixer phase carried over, so it is the same as filtering the whole stream).
FT8 is decoded at the end of each 15 s UTC slot, FT4 about 1 s before the end
of each 7.5 s slot, and WSPR at the end of each even-minute slot, all from a window starting 1 s before the slot.
Meshtastic is decoded continuously in windows that overlap by the longest
packet, and each packet is kept once. D-STAR is decoded the same way on the
Listen frequency, in a 12.5 kHz channel; a header or message repeated
within 10 s is listed once, and slow data grows on one line. P25 and System
Fusion work the same way, and each call is one line that fills in as more of it is
read (`DigitalCallLines`). Morse is read from the strongest signal within
250 Hz of the Listen frequency, about 5 s behind; its text grows on one line,
and a pause of 3 s starts a new one. RTTY is read from the strongest signal inside the
Listen filter (at least 600 Hz and at most 3 kHz of it), 2 to 3 s behind; the lines
are those that were sent. PSK31 and MFSK16 are read the same way (at least 200 and
500 Hz of the filter), about 2 s and 5 s behind. With several PSK31 signals in the filter
the strongest is read; narrow the filter to choose one. FSK looks for the clearest two-tone signal in
the filter (at least 1.5 and at most 16 kHz of it) every 5 s, in the last 30 s. It describes the signal once, again when it finds
more, such as a sync pattern, and lists the bits as they come, each once. Times come from the wall clock at
the newest sample. At most 8 bands run at once; FT4's are left out
first, and the window names those left out. Changing frequency or
sample rate makes a new plan; the bands in use are written to the event
log. Moving the Listen frequency or filter a little does the same, but live
Morse and RTTY then go on after the last character, on the same line.

Live decoders run side by side, so a slow one holds up no other. At most half of the
Mac's processor cores work on them at once. An APRS packet is listed as soon as its
checksum shows that it is whole, usually within a second of its end.

APRS is read on 144.390 MHz (North America) and 145.825 MHz (satellites and the
space station) whenever the capture holds them, and on the Listen frequency above
28 MHz unless **Where it looks** below says otherwise. Each packet is a line; the same packet again within 30 s, passed on by
a relay station, is not listed again.

SSTV is looked for inside the Listen filter (an FM filter means FM, and at least
2.6 kHz is searched on sideband; below 28 MHz a wide filter means the usual sideband,
upper from 10 MHz up). It is also always looked for on the usual frequencies the capture
holds, wherever Listen is: 3.845 and 7.171 MHz (lower sideband), 14.230, 21.340 and
28.680 MHz (upper sideband) and 145.800 MHz (FM, the space station). On sideband a sender
may be about 1 kHz off. With Listen on one of these, the picture goes on when Listen moves. Pictures go in the **Pictures** tab
and grow line by line. A picture that has started goes on where it is, even when
the Listen frequency moves. The newest 100 are kept in memory until you save
them with Save Picture….

SELCAL is looked for on every channel of the HF air route bands that the capture holds,
wherever Listen is: 2.85 to 3.025, 3.4 to 3.5, 4.65 to 4.7, 5.45 to 5.68, 6.525 to 6.685, 8.815 to
8.965, 10.005 to 10.1, 11.275 to 11.4, 13.26 to 13.36, 17.9 to 17.97 and 21.924 to 22 MHz.
For one channel, such as a VHF one, let it look at the Listen frequency: that is the carrier,
in USB and in AM. A call is listed 2 to 4 s after it ends.

**Where it looks:** set it in Settings > Decoders. The top
of the Messages tab names the live decoders and where each looks, in one line. Click its
disclosure triangle to open the list: a line for each, with a **Looks in** pop-up button,
the exact frequencies it reads now and what it is doing. Each decoder has its own choice,
kept when the app quits:

| Looks in | What is searched |
| --- | --- |
| Standard frequencies | FT8, FT4 and WSPR: every standard frequency inside the capture, wherever Listen is. This is their usual choice. APRS can be kept to 144.390 and 145.825 MHz this way, and SSTV to 3.845, 7.171, 14.230, 21.340, 28.680 and 145.800 MHz. For SELCAL these are the HF air route bands, its usual choice |
| Standard frequencies and Listen | APRS and SSTV: theirs, and the Listen frequency. Their usual choice |
| Listen filter, or Listen frequency | Only there, whether Listen is on or off. The usual choice of the others |
| Analysis band | Only between the two yellow lines |

In a Listen filter or analysis band up to 6 kHz wide, FT8, FT4 and WSPR search all of
it, so they also read signals off the standard frequencies; in a wider one they read
the standard frequencies in it. The text decoders and SSTV on sideband search 3 kHz at
most, FSK 16 kHz, D-STAR, P25 and System Fusion 25 kHz, a packet or FM channel 30 kHz and SELCAL 250 kHz: with a wider analysis
band they wait, and the window says so. A filter or band too narrow for the
signal is widened to what the decoder needs, around its middle. ADS-B and Meshtastic have frequencies of
their own and no choice. The code is in `DecoderPlace.swift`.

**Where it is decoding:** every running decoder is marked in violet
(`DecoderMarks.swift`), whether Listen is on or not. Its name is on the Decode
bar above the waterfall, and lines on the spectrum, the waterfall and the
Listen Zoom show the edges of the band it reads. Filled name and solid lines:
it is reading a signal. Outlined name and dashed lines: it is waiting for one.
A pause of up to 5 s still counts as reading. An arrow beside a name means the
band lies outside the view. Point at a name on the bar for the frequency and width; click it
to see its text in the Decode panel. HD Radio and
a channel sent to another program ("Outside") are marked the same way; a click on
"Outside" opens the Decoders window.

ADS-B runs on 1090 MHz whenever the capture holds it. Its messages, up to
thousands a minute, go in the **Aircraft** tab, one row per aircraft, and not
in the message log. The list is kept in memory only, until you export it.

Weather balloons are looked for in all of 400 to 406 MHz that the capture holds, and go in the
**Balloons** tab, one row per balloon, for 4 hours after the last
message. Each second the decoder reads the balloons it knows and tries up to three other
signals, in turn.

**Decode Selection**, and **Decode** in the box's tool bar, run one decoder on the box drawn with ⇧-drag, from
its raw signal: the box's band and time. For Meshtastic the box's center
is taken as the channel. For ADS-B only the box's time counts, and the log
gets one line per aircraft; for weather balloons, one line per balloon. The result shows under the box's tool bar, stays with
that box until you close it, and always says how it
went: what was read, that nothing was found, that a D-STAR signal is there
but cannot be read, or that the raw signal has left memory.

**Decode Recording** decodes a whole SigMF recording with every decoder
whose standard frequency it covers, in UTC slots from the recording's
`core:datetime` (from the start of the file without one). Only the first
capture segment of a retuned recording is used. There is no limit of 8 bands
here. Pick either file of the recording, `.sigmf-meta` or `.sigmf-data`; the app finds
the other beside it, and says which one is missing if it is not there. A recording of 125,000 samples a second or
less, such as a saved box, is also searched for two-tone signals with the FSK decoder.

**Send Channel to Another Program** opens the Outside Decoder tab. Its
switch sends the 30 kHz around the Listen frequency, as raw I/Q, to a
decoder you installed yourself; the app includes none. That is how to hear
digital voice (D-STAR, DMR, System Fusion, P25, NXDN, TETRA): the app does
not decode the voice itself.

* The app listens on 127.0.0.1, port 7355 by default, so only programs on
  the same computer can connect. It is off at every launch.
* The stream has no header: interleaved I and Q as 32-bit floats,
  little-endian. The rate is the receiver's rate divided by a whole number,
  at least 48,000 samples a second and a whole number itself (2 MS/s gives
  50,000).
* The privacy policy is checked ten times a second. In a blocked band, or
  with the Listen frequency outside the capture, nothing is sent and the tab
  says why.
* A program that falls about 10 s behind is disconnected.

The tab builds the Terminal command for
[DSD-neo](https://github.com/arancormonk/dsd-neo), from its documentation
of `iqtcp` input. Other programs that read raw I/Q over TCP should work with
the same rate, format and port. The app never gives a program a
decryption key. You start these programs yourself, so the app cannot confine
them as it does nrsc5.

**D-STAR as a Listen mode.** Digital > D-STAR in the Listen section, or
⌥⌘7, sets the filter to the 12.5 kHz the decoder reads, runs Live D-STAR
while Listen is on, and shows the last callsigns, message and data. It is
silent, since the voice is not decoded, and it cannot be recorded as audio.
Picking AM to WFM ends it. `ListenMode` holds both kinds of mode.

**Live HD Radio** (macOS) shows and plays the HD Radio programs of the FM
station at the Listen frequency. The app has no HD Radio decoder in it: it
runs [nrsc5](https://github.com/theori-io/nrsc5), which you install, as a
separate program. Until nrsc5 is found, the menus, the Listen section and
Settings say that HD Radio needs an add-in. It is off at every launch.

* The app looks for nrsc5 in `/opt/homebrew/bin`, `/usr/local/bin`,
  `/opt/local/bin` and the search path; Choose… in its setup dialog
  (Settings > Decoders > Set Up…, `AddInDecoderViews.swift`) picks
  another place. Install nrsc5 runs the lines that install it with
  Homebrew, which the dialog shows, in a Terminal window (`HDRadioInstaller`), where
  the user answers Homebrew's question about trusting the recipe. The app
  only waits for the result. The lines can be pasted by hand too: a
  recipe in a local tap (Homebrew no longer installs from a file) that names
  the exact commits of nrsc5 and its sound library that were tested.
* nrsc5 reads whatever is transmitted, so it runs confined
  (`ConfinedProgram`). macOS's sandbox lets it read itself, the system's
  libraries and the Homebrew or MacPorts library folders, and refuses the
  network, all writing, the user's files and starting other programs. It
  gets a bare environment. It is ended when it uses more than 300 MB or
  falls 2 s behind, by force if it does not quit within 2 s. If the sandbox
  is not there, it is not started.
* The station is the US FM channel (87.9 to 107.9 MHz, every 0.2 MHz)
  nearest the Listen frequency. The receiver must hear 200 kHz each side of
  it. The privacy policy is checked ten times a second.
* It looks only while the Listen mode is WFM and the Listen frequency is in
  the FM broadcast band. Otherwise it is paused: nrsc5 is stopped, the
  sound is left alone, and the switch stays on, dimmed, with the reason.
  After 5 s of signal without a digital one it says that no HD signal was
  found, and still takes one that turns up later.
* 420 kHz around the station is cut out of the raw IQ buffer
  (`NarrowbandTap`), brought to nrsc5's 744,187.5 samples a second
  (`StreamResampler`) and written to its standard input as 32-bit floats.
  Text comes from its log, sound from its standard output. Nothing goes over
  a network. It works on an open recording too.
* The tab shows the name, slogan, message, title and artist, the programs,
  the modulation error ratio (MER) below and above the station, and the bits
  received wrong.
* With "Play it in Listen" on, the program's sound (mixed to mono, 48 kHz)
  replaces the FM sound in Listen and in audio recordings. FM plays until
  0.4 s of digital sound is held, and again when it runs out, with a short
  fade each way.
* The Listen section has the same switch on an FM station in WFM, with the
  program and a label that says whether HD or FM is heard. While HD sound
  plays, filter and squelch are dimmed: they act on the FM signal only.
* Changing the station or the program starts nrsc5 again, which takes about
  5 seconds. If it quits, the tab shows its last log line and tries again
  every 5 seconds.

`HDRadioTests.testARecordingWithTheRealDecoder` runs the whole path on a
SigMF recording when `HDRADIO_NRSC5`, `HDRADIO_RECORDING` and
`HDRADIO_LISTEN_MHZ` are set. On a 2 MS/s off-air recording it gave the
same MER and bit errors as nrsc5 on a file converted offline.

**Meshtastic** needs a sample rate that is a whole multiple of the
preset's bandwidth (2 MS/s works for every preset; 2.048 MS/s does not).
Each packet's header is listed (sender, destination, hops, channel hash,
level); the body is read only for channels added in the Meshtastic tab,
which starts empty. "Add Default LongFast Channel" adds the public channel
(the preset name with key `AQ==`). Keys are saved in `mesh-channels.json`
in Application Support with owner-only permissions. Direct messages
encrypted to a node's key are never read. The node list is built from the
packets heard.

**Import Flipper Marauder Scan** reads a Marauder pcap or serial log and
lists the access points (network, BSSID, channel, security, strongest
level) in the Wi-Fi tab. Probing devices are counted but not listed,
because their addresses identify people's phones.

Decoded messages stay in memory (the newest 5000) until you clear them or
export them with Export CSV; nothing is written to disk on its own.

Times are in UTC and, beside it, in the Mac's time zone. Where the two fall
on different days, as in the evening in the Americas, both show their date.
A help tag on either gives both in full. The CSV files have both too: the
local ones end in `_local` and carry their distance from UTC
(`2026-12-30T21:49:12-05:00`).

## Next

* HFDL: the plan was to reuse dumphfdl (GPLv3). GPL code can't be
  built in, so either dumphfdl runs as a separate program the user installs,
  or we write our own decoder.
* A synthetic FT8 and WSPR emitter in SIGINTSynthesis, so the full
  pipeline (detect, measure, identify, decode) runs end to end on one
  scene.
