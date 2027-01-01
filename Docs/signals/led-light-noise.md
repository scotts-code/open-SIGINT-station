# LED light and power-supply noise

Evenly spaced fuzzy lines that wander together, often right across a shortwave band. It isn't a transmission. It is noise from a switching power supply, like those in LED lights, chargers and dimmers.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Nothing: it leaks out through wiring |
| Modulation | None: it is interference |
| Spacing between lines | Typically about 10 to 200 kHz, equal to how fast the supply switches |
| Line width | Fuzzy, and wider than a steady carrier |
| Length | As long as the device is on |
| Where | Strongest at low frequencies. Most reports are on the 160 m and 80 m amateur bands, but it can reach much higher |

## How to spot it

1. **On the waterfall:** look for a row of lines with equal gaps. This pattern is called a comb.
2. **Watch for a minute:** the lines drift, and they all drift together.
3. **By ear, in AM:** often a rough 120 Hz buzz (100 Hz where mains power is 50 Hz).
4. **Against a real station:** a station holds its frequency, and has no row of equally spaced partners.
5. **To confirm it:** switch the suspect off. If every line goes at once, and comes back with it, you have found the source.

![Simulated power-supply noise: evenly spaced lines that wander together beside one steady station, and a spectrum marked with the spacing](../../App/Assets.xcassets/SignalCatalog/signal-led-light-noise.imageset/signal-led-light-noise.png)

*Simulated noise, not a recording. The 100 kHz spacing is only an example. Time runs upward.*

## Why it looks that way

**Switching makes the comb.** The supply turns current on and off thousands of times a second. Anything that repeats at a steady rate puts energy at that rate and at every multiple of it. A supply that switches 100,000 times a second makes a line every 100 kHz.

**Cheap timing makes the drift.** A radio station's frequency comes from a crystal. Most of these supplies use a simple free-running circuit, so the rate moves with temperature and line voltage. All the lines come from one rate, so they move together. The higher ones move farther.

**Mains power makes the buzz.** The supply is fed from the power line, whose voltage peaks 120 times a second in the US.

**The wiring is the antenna.** The lamp is small, but the house wiring it connects to is long enough to radiate well on shortwave.

## Easily confused with

| Signal | How to tell it from supply noise |
|---|---|
| Broadcast stations | Also evenly spaced, every 5 or 10 kHz, but each one holds still and carries its own sound |
| Clock noise from computers and USB | Also a comb, but thin and steady, because a crystal sets the rate |
| Lines made inside the receiver | They stay when you unplug the antenna |
| [Over-the-horizon radar](rothr-oth.md) | One block a few seconds long, not a row of lines |

## How to find the source

1. Run the receiver from a battery, and turn off the breakers one at a time.
2. When the lines vanish, turn that breaker back on and unplug things on it one at a time.
3. Check again after each find. Several devices may be making noise at once.
4. Replace the device, or put a ferrite core on its cord, close to the device. Mix 31 is the usual choice for shortwave.

A lamp can meet the US limits for radio noise and still bother a nearby receiver.

## Try it in the app

1. In **Analysis > Interference**, turn on **Find Combs** and choose **Interference Window…**. The app lists each comb and its spacing.
2. Press **Set Reference**, then switch things off one at a time. The list shows what changed.

See [Finding local interference](../interference.md) for more.

## Reference note

- [ARRL, What is it?](https://arrl.org/files/file/RFI/WHAT%20IS%20IT.pdf): spacing, drift, the buzz and the breaker method.
- [ARRL, light bulbs and RFI](https://www.arrl.org/files/file/RFI/Light_Bulbs.pdf): wiring as the antenna, the bands most affected, dimmers and the US limits.
- [HF noise case study](https://hf-noise.readthedocs.io/en/main/strategies/case-study-4.html): finding sources one at a time, and mix 31 ferrite.
- The comparison table comes from general knowledge and from how each source works. It is not taken from a source.
