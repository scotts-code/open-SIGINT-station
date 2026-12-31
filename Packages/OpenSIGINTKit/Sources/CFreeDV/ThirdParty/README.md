# Code from the FreeDV project and Opus

These files make up a receiver for RADE, the way FreeDV sends voice. They are
other people's work under their own licenses, copied by
`Tools/vendor_freedv.py`, which lists every change it makes.

| Folder | From | License |
|--------|------|---------|
| `rade_c` | https://github.com/freedv/rade_c, commit 5f4b682 (December 28, 2026), receive side only | BSD 2-Clause (`rade_c/LICENSE`) |
| `opus` | [Opus](https://opus-codec.org) 1.6.1, the neural network code and the FARGAN voice | BSD 3-Clause (`opus/COPYING`) |
| `freedv-backend` | https://github.com/freedv/freedv-backend, commit 04d8bed, the call sign code | BSD 2-Clause (`freedv-backend/LICENSE`) |

The trained models are in `Sources/SIGINTFreeDV/Resources`, under the same
licenses: `rade-*.weights` from rade_c, `fargan.weights` from Opus.

`freedv-backend/pipeline/rade_text.cpp` can also turn a call sign into bits.
Nothing in this project calls that part, and the transmitter is not here.
