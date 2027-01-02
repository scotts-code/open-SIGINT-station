# Settings window

Choose the app menu > Settings… (⌘,). Choices made once are here. What you
change while watching a signal, such as gain, FFT size, colors and detection
thresholds, stays in the main window.

| Tab | What is in it |
|---|---|
| General | Keep the Mac awake, the question about saving the analysis, the timers in the status bar, resetting to defaults, the list of private bands |
| Receivers | [What is saved for each receiver](receiver-files.md), its name and notes, copies to keep or share |
| Files | The [save folder](save-folder.md), the storage limits for kept signal and carrier data, and whether decoded bits may be saved |
| Display | Snapping clicks and markers, how the waterfall follows a retune, tints and filter shading |
| Decoders | [Where each live decoder looks](decoders.md), the MARS and CAP bands, the Meshtastic region, and the add-in decoders: HD Radio (nrsc5) and digital voice (DSD-neo), with the steps to add each |
| Online Data | [Propagation data](propagation-context.md): off until you turn it on |

The private bands are a list to read. It is built in and has no switch.

Some settings also have a switch where they are used, such as Snap clicks on
Listen Zoom. Both are the same setting.

In the code, a tab's rows are in `StationSettingsWindow.swift`, and
`OpenSettingsButton` opens the window at a tab.
