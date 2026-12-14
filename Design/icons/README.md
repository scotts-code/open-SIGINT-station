# App icon sources

Each `option-NN-*.svg` here is a complete app icon drawn on a 1024 x 1024
canvas with the macOS grid: an 824 x 824 tile at 100,100 with corner radius
185 (`rx="185"`) and a soft shadow. All artwork is original and uses only
paths, gradients and one blur, so any SVG renderer draws it the same way.

The current icon is named in `CURRENT`. To make one of them the app icon, run from the repository root:

    Tools/make-app-icon Design/icons/option-05-scope.svg

That renders every macOS size plus the iOS 1024 icon into
`App/Assets.xcassets/AppIcon.appiconset`, rewrites its `Contents.json`, and
writes the chosen file name to `Design/icons/CURRENT`. `Tools/make-app-icon
--list` shows the options with the current one starred.

The script needs one SVG renderer. On a Mac: `brew install librsvg` (gives
`rsvg-convert`). It also accepts the `cairosvg` Python package or Inkscape.

To add a new design, copy any option, keep the tile rect with `rx="185"` (the
script squares those corners for the full-bleed iOS icon) and draw inside the
`clip-path="url(#tile)"` group.
