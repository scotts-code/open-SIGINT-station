# One file for each receiver

The app keeps one file for each receiver you own, under a name you choose,
such as "Shack RSPduo". Two receivers of the same model each have their own.
The file is used by itself when that receiver is opened.

## What is in it

- birdies (lines the receiver makes itself) and saved clock patterns
- the frequency reference and its ppm correction
- level calibrations, and the roll-off at the edges of the span
- the notches you placed (My Notches)
- the last frequency, gain, input and sample rate, for both tuners
- which antenna and signal chain is on each input
- its name and your notes

Antennas, cables and filters have files of their own, because they can move to
another receiver. Noise sources belong to the place, and memories and remembered
carriers to the signals, so they are not in it either.

## Which receiver is it?

The first time a receiver is opened, the app asks which one it is: a new one, or
one it has a file for. **Ask Later** keeps everything measured until then, and the
question comes back at the next launch. To rename a receiver or to correct the
answer, choose Receiver > Receiver Name….

From then on the receiver is recognized by its serial number. The number itself
is not saved: the file holds a code made from it and from a random key on this
Mac. If a receiver gives no serial number, or two attached ones give the same,
the app asks at each launch instead of guessing.

The simulated receiver has a file of its own and never asks.

## Settings > Receivers

This tab (⌘,) lists the receivers by name. Open one to see each part that is
saved, and when it was measured or last changed.

- **Name and Notes…** renames it and keeps a note with it.
- **Forget…** removes one part, after a question. The other parts stay.
- **Save a Copy…** writes a file that you can keep or give to someone. It leaves
  out the code, your notes, and the last frequency and settings.
- **Load a Copy…** lists what is in a copy, and you pick what to load. It replaces
  the same part in this receiver's file. From a copy of another receiver only the
  clock patterns are checked at first: they probably fit any receiver of the
  model, while the rest was measured on that one receiver. A copy of another
  model is refused. An antenna or signal chain that this Mac doesn't have is
  left out.

## What older versions saved

They kept all this for each model, in several files. The question offers it to
the first receiver of that model. The old files are only read, never changed, so
they remain as a backup. A second receiver of the model starts empty.

## Where the files are

In `~/Library/Application Support/open-SIGINT-station/Profiles/Receivers`, as
readable text (JSON), named after the receiver: `shack-rspduo.receiver-file.json`.
`receiver-code-key` beside them is the random key. Keep it with the files when you
move to another Mac, or the app asks once more which receiver is which.

A file that can't be read, or that a newer version wrote, is left as it is. The
session log says so.

For developers: `ReceiverFile`, `ReceiverFileStore` and `ReceiverCode` are in
SIGINTStation, without an interface, as is `ReceiverFilePart`, which lists the
parts. `ReceiverDesk` in SIGINTUI holds the open
one and the question.
