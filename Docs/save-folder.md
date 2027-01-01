# Save folder

The first time you save something, the app asks where your files should go. It
saves first and asks afterwards, so the question never delays a recording. Pick
a folder and the file you just saved moves there; everything you save later
follows. The app then says where the file is, with a Show in Finder button.
The Raw Signal section, in the sidebar's Signals tab, has one for the last recording too. Change it at any time in Settings > Files (⌘,).

## What goes where

| In your save folder | |
|---|---|
| `Recordings` | I/Q recordings, saved regions, auto-saved events, radar results |
| `Recordings/Audio` | Audio recordings |
| `Recordings/Carriers` | Saved carrier data |
| `Recordings/Reports` | Monitoring reports |
| `Analyses` | Saved analyses |
| `Signal Catalog` | Catalog entries you write yourself |

These stay in `~/Library/Application Support/open-SIGINT-station`, because the
app needs them at every launch, whether or not a disk is connected:

- settings, and what was open last time (including "Last session (not saved)")
- receiver and antenna profiles and calibrations, which can hold serial numbers
- logs, the carrier history, scan results and background surveys

## Files you already have

Nothing already saved is moved or deleted when you choose or change the folder.
The one exception is the file the question is about. Settings > Files > Change… >
Show Older Files in Library opens the old place. Saved analyses and your own
catalog entries are listed from both places, and saving over an older one
replaces it where it is.

The disk limit for saved carrier data (Settings > Files) deletes the oldest
files in `Recordings/Carriers` of the folder in use. It only touches files
whose names start with `carrier_`.

## When the folder isn't there

If the folder is on a disk that isn't connected, has been deleted, or can't be
written, files go to the app's folder in Library and a message says so. The app
looks again before each save, so it goes back to your folder by itself. It never
makes a missing folder again. Files saved meanwhile stay in Library. If you
rename or move the folder in Finder, the app follows it.

## Scheduled recording

A scheduled session never asks anything. With no folder chosen it records in
Library. With the folder away it does the same, and the session's report says so. If the
disk goes away during a scheduled recording, a new recording starts in Library.
A recording you started by hand stops with a message instead.

## Which drives work

Settings > Files > Change… rates the drive for two uses:

- **Recording** writes without a break, at a speed set by the sample rate:
  16 MB/s at 2 MS/s, 80 MB/s at 10 MS/s, 160 MB/s at 20 MS/s. The rating is OK
  when the drive wrote at least twice that, Tight down to about what is
  needed, and Too slow below it. Hard disks get slower as they fill up.
- **Other files** (saved regions, audio, reports, analyses) work on any drive.

The app measures the speed when you choose a folder: it writes a temporary
file for about two seconds and deletes it. Press Measure to do it again. It
doesn't measure folders that sync to the internet, because the file would be
uploaded. When the drive is too slow, a note beside Record says so. You can
still record.

If a disk pauses, for example while it spins up, the recording waits in memory
for up to 10 seconds, or less at high sample rates. If the disk stays behind
longer than that, the recording has a gap. The sidebar shows how much is
missing, and the file's metadata marks the place.

A FAT32 drive holds files up to 4 GB, about 4 minutes at 2 MS/s. The app says
so and stops the recording there. A scheduled session goes on in a new file.

## When the drive fills up

The Raw Signal section, in the Signals tab, shows how long the drive has room for at the current
sample rate. Recording stops by itself, with the file complete, while there is
still space left: 5 GB on the drive your home folder is on, and on others 2 GB
or a tenth of the drive, whichever is less. A recording doesn't start when
there is less than that.

## Folders that sync to the internet

The app warns before it uses a folder that iCloud Drive, Dropbox, Google Drive,
OneDrive, Box or a similar service copies to the internet, and uses it only if
you say so. That includes Desktop and Documents when iCloud syncs them. If the
folder starts syncing later, the app stops saving there until you choose it
again. It recognizes services by where they keep their folders, so it can miss
one you have set up in an unusual place.

It also warns about a folder inside a Git repository, where a recording could be
published by mistake.

The choice is kept in `Session/save-folder.json`.
