# Memories

A memory is a saved frequency with its settings, as on a ham radio. Memories
are in the Memories section of the sidebar's Radio tab and in the Memories menu. They are kept
in `memories.json` in the app's folder in Application Support and never leave
your Mac unless you export them.

## Save one

Listen to something, then choose Save Memory (⌘D).

- **Always saved:** frequency, mode, filter, squelch and AGC, and in NFM the tone
  squelch, which is off unless you choose a tone.
- **If you tick it:** antenna input (ticked at first), sample rate, gain, zoom,
  and a decoder to start.
- **Never saved:** volume, mute, and power to the antenna (bias-T and the
  HackRF's antenna power).

What a memory doesn't hold stays as it is when you jump there.

To save a signal the app has found, go to Detections in the sidebar's Signals
tab. In the Carriers list, open the signal's ⋯ menu and choose Save as Memory. In the
Events list, right-click the signal. It is saved with the mode and filter Listen
would use for it, and Listen stays where it is.

A memory that came from a file says which one, in its details on the Memory bar
and when you edit it.

## Jump

Click a memory, press a quick button, or step with the arrows above the
sidebar's tabs.

| What | Shortcut |
| --- | --- |
| Save Memory | ⌘D |
| Quick buttons 1 to 6 | ⌃⌘1 to ⌃⌘6 |
| Previous and next memory in the chosen bank | ⌃⌘↑ and ⌃⌘↓ |

- A jump changes as little as it can. If the receiver already covers the
  frequency, only Listen moves. Otherwise the receiver retunes, and it changes
  the antenna input if the present one can't take that frequency.
- A bar above the spectrum says what changed. **Go Back** puts all of it back.
- A memory the receiver can't hear is gray and says why. Previous and Next skip
  it.
- An I/Q recording goes on through a jump. The sample rate then stays as it is,
  because changing it would end the recording.
- A saved gain is used only on the same receiver model.
- A decoder a memory started stops with the next jump. One you switched on
  yourself stays on.
- When you tune away, **Return** goes back to the memory. Tuning never changes
  a memory.

## Change

Right-click a memory and choose Edit. To give it another frequency or mode, tune
there first, then press **Use Current Settings** in the sheet. Nothing is saved until you
press Save.

Edit > Undo (⌘Z) takes back the last change to your memories, banks or lists,
also a deleted memory, and Redo (⇧⌘Z) makes it again. It works until you quit
the app.

## Tone squelch

With tone squelch, Listen stays silent until one access tone (CTCSS) is under the
sound, as on a ham radio. Choose the tone when you save or edit an NFM memory, or under
Listen for the present frequency. It opens in about half a second. A memory
without one turns it off.

Not every repeater sends a tone. If Access tone, under Listen, shows none while you hear
the station, leave tone squelch off. An imported memory has it off, whatever
its file says, until you choose it.

## Banks

A bank is a named group, such as Ham or Travel. A memory can be in several
banks or in none. Pick a bank to list only its memories and step through them.
Deleting a bank keeps its memories.

## Lists

A list holds stations someone else publishes, such as a repeater directory or
the file a club gives its members. It is read-only and apart from your
memories. Importing a newer file can replace it as a whole. Open a list to
search it, jump to a station, or copy one to your memories. Previous, Next and
the quick buttons skip lists.

## Memory bar

The Memory bar lies under the band plan bars and shows when the receiver's span
has a memory. Tick the banks it shows in the Memories section, and the lists in
the Lists section. Lists are off at first and are green with a dashed edge. The
memory in use is orange.

- Close together, names shorten to numbers, then to "2 here".
- Point at a flag for details. Click it to keep them open, with Recall.
- Double-click a flag to jump.

## Import and export

Import reads:

- **CHIRP** files (.csv), and other CSV files with a Name and a Frequency
  column in MHz.
- **RT Systems** radio files. The app was checked with files for the Yaesu VX-8,
  Icom ID-51 and ID-5100, and Kenwood TM-D710G. It reads another radio's file if
  its layout is the same, and says that it wasn't checked.

Before anything is added, a window lists the stations. Choose a list or your
memories, and untick what you don't want.

- Stations you already have start unticked when they go to your memories.
- An unusual mode, such as FM on an aircraft channel, is pointed out. It stays
  as it is unless you choose the other one.
- CHIRP's FM is NFM in this app.
- Tones, offsets, power and D-STAR call signs are kept and go back out with an
  export, but Listen doesn't use them by itself. A station's details say which tone it sends
  and which one it opens on.
- From RT Systems files, only the setting that sends a tone is known. A station with
  tone squelch or DCS keeps both tone frequencies, and its details say that the setting was
  not read. An ID-5100 file's bank names and the
  D-STAR call signs in RT Systems files are not read.

Export writes the chosen bank as a CHIRP file. CHIRP files have no banks, so
each bank is a file of its own. Filter, squelch, antenna input and the other
settings of this app have no place in a CHIRP file.
