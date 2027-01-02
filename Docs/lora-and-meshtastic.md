# LoRa and Meshtastic: how the decoder works

This note explains, step by step, how open-SIGINT-station finds LoRa packets
in IQ samples and turns them into Meshtastic node IDs. The code is in
`Packages/OpenSIGINTKit/Sources/SIGINTLoRa` and `SIGINTMesh`; every step
below has tests that run on synthetic signals from `sigint-synth`.

## 1. The chirp

LoRa sends symbols as chirps: tones that sweep linearly across the channel
bandwidth B. A symbol of spreading factor SF lasts 2^SF chips of 1/B seconds,
so N = 2^SF and the symbol time is Ts = N / B. A symbol with value v starts
its sweep at -B/2 + v B / N, rises at B / Ts hertz per second and wraps from
+B/2 back to -B/2. Each symbol carries SF bits.

| Example | SF | B | Ts | Chirp rate |
|---------|----|---|----|------------|
| Meshtastic LongFast | 11 | 250 kHz | 8.192 ms | 30.5 GHz/s |
| LoRaWAN US, DR0 | 10 | 125 kHz | 8.192 ms | 15.3 GHz/s |
| SF7 at 125 kHz | 7 | 125 kHz | 1.024 ms | 122 GHz/s |

## 2. Dechirping

Sampled once per chip, the base upchirp is
x[k] = exp(j 2 pi (k^2 / 2N - k / 2)). Multiplying a received symbol by the
conjugate of the base upchirp cancels the sweep and leaves a pure tone whose
frequency is v B / N. An N-point FFT puts all the symbol's energy into bin v.
That is the whole demodulator: dechirp, FFT, pick the biggest bin.

The same trick concentrates the signal: noise spreads over N bins while the
chirp lands in one, a processing gain of 10 log10(N) dB (21 dB at SF7, 33 dB
at SF11). This is why LoRa decodes below the noise floor.

## 3. Finding the channel's SF and bandwidth (the externals)

Before decoding, the station measures what kind of chirp it sees, without
assuming a preset. For each candidate pair (SF, B) it channelizes to B,
dechirps with that chirp and asks how much of each window's power falls in
one peak and its two neighbors. The preamble's repeated upchirps give a
near-perfect score only for the right pair:

- a wrong SF leaves a residual chirp smeared over many bins;
- a wrong bandwidth with the same chirp rate (125 kHz SF7 and 250 kHz SF9
  share 122 GHz/s) wraps at the wrong frequency and splits the tone.

The symbol time and chirp rate then follow from SF and B.

## 4. Synchronization

A packet is a preamble of identical base upchirps (8 for LoRaWAN, 16 for
Meshtastic), two sync-word upchirps, 2.25 downchirps, then the payload.

The receiver does not know where symbols start (timing offset tau, in chips)
or how far the transmitter's crystal is off (frequency error c, in bins).
A window of upchirp that starts tau chips late peaks at bin tau + c; a window
of downchirp peaks at -tau + c. So:

- four or more windows in a row with the same peak bin are a preamble;
- the first clean downchirp window after it gives the second equation, and
  c = (up + down) / 2, tau = (up - down) / 2;
- both are refined to fractions of a bin (Jacobsen's three-bin estimator),
  then refined again on the aligned sync symbols and downchirps.

With tau and c known, the receiver re-channelizes from the exact input sample
where the sync word starts, with the frequency error removed, and every
symbol window lines up with a symbol. The sync word's two nibbles are sent
as symbol values 8 x nibble (Meshtastic uses 0x2B).

The frequency error is a measurement too: the station reports the packet's
center frequency with its Cramér-Rao uncertainty, ready to combine with the
receiver's tuning uncertainty.

## 5. From symbols to bytes

Semtech does not publish the coding, but it has been reverse engineered
(Knight and Seeber 2016; Tapparel et al. 2020). Transmit order:

1. **Whitening.** Payload bytes are XORed with an LFSR sequence
   (x^8 + x^6 + x^5 + x^4 + 1, seed 0xFF) so long runs of zeros do not
   produce long runs of identical chirps.
2. **Nibbles.** Each byte becomes two 4-bit nibbles, low first, followed by
   four CRC nibbles (CRC-16/CCITT over all but the last two bytes, XORed
   with those two).
3. **Header.** In explicit mode five nibbles go in front: payload length,
   coding rate, CRC flag and a 5-bit checksum.
4. **Hamming code.** Each nibble becomes a 5 to 8 bit codeword (coding rate
   4/5 to 4/8). 4/5 and 4/6 detect errors; 4/7 and 4/8 correct one bit.
5. **Diagonal interleaving.** SF codewords are spread across 4 + CR symbols
   so one bad symbol damages only one bit of each codeword.
6. **Gray mapping.** Each interleaved word is Gray-decoded and shifted by one,
   so a one-bin demodulation error flips a single bit, which the Hamming
   code can fix.

The first block (the header) always uses rate 4/8 and only SF - 2 bits per
symbol, which makes it the most robust part of the packet. With low data
rate optimization (symbols of 16 ms or more) every block uses SF - 2 bits.

The tests check this chain against vectors computed independently from
gr-lora_sdr's published transmit chain, which is validated against real
Semtech radios.

## 6. Meshtastic

Every Meshtastic packet starts with a 16-byte header that is never
encrypted: destination, sender and packet ID (32-bit little-endian), a flags
byte (hop limit, want-ack, via MQTT, hop start), a channel hash, and the last
byte of the next-hop and relay nodes. Reading it needs no key, so the station
lists every node in range with its ID (shown as `!` and eight hex digits),
hops taken (hop start minus hop limit) and preset.

The rest is a `Data` protobuf encrypted with AES-CTR. The counter block is
the packet ID (64-bit little-endian), the sender (32-bit little-endian) and
four zero bytes that count up.

**Decryption policy.** The station decrypts only channels you are a member of
(requirements, "Legal and privacy"). The keyring starts empty; you add your
own channels. The default public channel ("LongFast" with key `AQ==`) is a
channel like any other: add it if you use it. Packets on other channels, and
direct messages encrypted to a node's public key, stay identification only.

**Frequency slots.** Meshtastic divides a region into channels of the preset's
bandwidth. Unless a slot is set, it picks one from the djb2 hash of the
primary channel's name (the preset's name when blank). In the US, LongFast
lands in slot 20 at 906.875 MHz.

**Signal level.** The node list shows the level (dBFS) and SNR of packets
heard directly. A relayed packet's level belongs to the relay, so it is not
credited to the sender. Absolute dBm needs a receiver calibration.

## 7. Try it

```
Tools/sigint-synth --preset mesh --out Samples/synthetic_mesh
```

writes two synthetic Meshtastic packets from nodes `!00005157` and
`!00007e57`. `SIGINTMeshTests` decodes them, and so does the app: open the
recording (either of its two files) with Decode > Decode Recording and look in the
Decoders window's Messages and Meshtastic tabs (add the default LongFast
channel there first to read the bodies). See "In the app" in
[decoders.md](decoders.md).

## Limits

- SF 7 to 12 only (SF 5 and 6 use a different header arrangement).
- The input rate must be a whole multiple of the chirp bandwidth (for
  example 1 or 2 MS/s for 125, 250 and 500 kHz).
- Frequency errors up to a quarter of the bandwidth (31 kHz at 125 kHz).
- Sampling clock drift is not tracked; very long packets at SF12 may need it.
- Decoding works on a buffer; a streaming front end for live receivers comes
  with the Phase 3 receiver integration.
