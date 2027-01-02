# Band plan

`Packages/OpenSIGINTKit/Sources/SIGINTIdentify/Resources/band-plan-us.json`
says what to expect on a frequency in the United States. It is a guide, not a
record of what was received, and not the full rules.

It feeds the Band menu, the [band plan bars](controls.md#band-plan-bars) above
the waterfall, the [Band Plan window](controls.md#band-plan-window), and `BandPlan.usualListening(at:)`, which gives the usual
listening mode on a frequency.

## What is in it

| Part | Holds | Example |
|---|---|---|
| `bands` | A band and its main use, and its place in the Band menu | 144 to 148 MHz, 2 meter amateur |
| `rules` | What the FCC allows amateurs to send there | 14.000 to 14.150 MHz: CW, RTTY, data |
| `segments` | How a band is divided and the modes to expect | 14.070 to 14.095 MHz: RTTY, data |
| `channels` | Single frequencies with a known use | 146.520 MHz: FM simplex calling |
| `tags` | Every tag an entry may carry, and other words that should find it | Trains: railroad, railway, rail |
| `sources` | The title and link behind each entry's `source` | ARRL band plan |

Segments and channels carry a `basis`: `rule` when a rule or the service sets
the use, `plan` when it is a voluntary band plan or common practice, `log` when only
listeners' logs back it.

`family` sets the color: `cw`, `data`, `voice` (SSB and AM), `fm` (FM
and the digital voice used on the same channels),
`mixed` or `other`.

A channel with a `number` also names its `service`, such as CB channel 19.
`minor` channels get a mark and a number but no name on the bar. `boxed` puts
a box around the number, for GMRS channels that FRS does not share.

A channel's `MHz` is the frequency people quote. `widthkHz` is a width around
it. Data modes sent through an SSB radio give `signalkHz` instead: where the
signals sit above the dial frequency.

## Tags

Every band, segment and channel has `tags` that say what it is about, such as
"Aircraft", "Trains", "Emergency" or "Science project". They are for searching,
sorting and highlighting in the Band Plan window, and do not change the bars above the waterfall. An
entry can have several. A tag must be listed at the top of the file, so a
misspelled one fails the test.

"Science project" marks signals that volunteers record for research, such as
WWV (HamSCI), weather balloons (SondeHub), Jupiter (Radio JOVE) and Navy
VLF stations (solar flares).

## One place for each fact

- **Private bands** name a band of the privacy policy and take its limits.
  They never carry their own, and naming one lifts no block.
- **FT8 and WSPR** frequencies come from the decoders (`DecoderFrequencies`).
- **Allocated services** stay in `allocations-us.json`. A test checks that the
  amateur band edges in both files agree.

## Your own entries and changes

What you add or change in the Band Plan window is kept in a separate file,
`band-plan-edits.json`, beside the app's session file. The built-in plan never
changes, so an app update can improve it without touching your entries, and
Revert to Built-In brings back any entry. Export and Import use the same format:

- A changed entry carries the key of the built-in one, made from its limits and
  name. If an update moves or renames that entry, your version stays as an
  entry of your own.
- An added entry has a key that begins with `mine/`, which puts it on the Mine
  bar.
- Private bands cannot be changed, and an entry of yours inside one lifts no
  block.

A file the app cannot read is kept under another name, never overwritten.

## Changing the built-in plan

1. Check the entry against its source, and add the source if it is new.
2. Edit the file, one entry to a line, and set `checked` to today.
3. Run `swift test --filter BandPlan`.

Renaming a band that has a `menu`, or changing its limits, affects saved
sessions. `BandPlanTests` lists those bands so it cannot happen by accident.

Another country's plan would be another file in the same format.

## What was checked

On 2026-12-28 the amateur entries were checked against 47 CFR 97.305 (with the
60 m change of 2026-02-13), the ARRL band plan and the IARU Region 2 plan, and
the marine and GMRS channels and most of the VHF and UHF bands against their
sources. The US table's text for 225 to 399.9 MHz could not be read, so those
entries still need a check. On 2026-12-29 the CB, FRS, GMRS and MURS channels
were checked against 47 CFR part 95, and the marine and weather channels
against the Coast Guard's lists.

The signals added on 2026-12-29 for hobby listeners and science projects rest on
the pages in `sources`. The Navy VLF list has no date and says it may contain
errors; a second list agrees on those four stations. Left out: the NOAA 137 MHz
picture satellites, shut down in 2025; CHU, off the air since 2026-06-22; and
Coast Guard weather fax, which the Weather Service proposed ending in late 2026.

The MARS frequencies were added on 2026-12-30. MARSRADIO names 13.927 and 7.6335
MHz itself, and one of its operators named 4.457 and 11.407 MHz in 2024. The
MARS ALE frequencies rest only on listeners' logs compiled in 2019, and say so.
MARS publishes no full list. The frequencies of the yearly Armed Forces Day test
are left out, because they change and the newest list that could be read is from
2022.

On 2027-01-01 the modes were added across HF. The air route bands, and that their voice
is upper sideband with SELCAL and data beside it, are in Appendix 27 of the ITU Radio Regulations, and
the mostly military bands beside them in Appendix 26. The oceanic frequencies come from
47 CFR 87.263(d): North Atlantic, Caribbean and the four Pacific areas. They are carrier
frequencies, the ones to tune to. The rule lists what may be used, not what is in use
today. Left out: its South American and South Atlantic lists, and the frequencies of single
airlines. The ships' voice bands are those of Appendix 17, and the Coast Guard says they use
upper sideband. Broadcast bands say AM by custom; the rules also allow digital sound. Stretches
with no settled mode, such as those of fixed stations, say nothing.
