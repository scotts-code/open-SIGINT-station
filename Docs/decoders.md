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
  checked.

This is enforced in code, not by convention: `decode` takes a
`DecodeClearance`, and only the registry can create one. A blocked signal
is still detected, measured and identified ("ID only"); its content is
never demodulated. Recorders should call
`PrivacyPolicy.checkRecording(lowerHz:upperHz:)` before writing IQ.

The policy is a JSON file the user can edit. `PrivacyPolicy.usDefault` is
the default and is on in every build. The 902-928 MHz band stays open for
LoRa and Meshtastic.

## FT8

`FT8Decoder` is written for this project from the protocol description (S.
Franke, B. Somerville and J. Taylor, "The FT4 and FT8 Communication
Protocols", QEX, July/August 2020). Only the LDPC code's tables are reused,
from ft8_lib (MIT licence, see THIRD_PARTY_NOTICES.md).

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
   squares, reports, RRR/RR73/73) and free text (i3 = 0, n3 = 0) are
   decoded. Other types are reported by type, with their raw bits.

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
