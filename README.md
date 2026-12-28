# Panemia

macOS window manager where placed windows can overlap. Each app is a **Spot** (opens in a saved place), **Tile** (arranged by "Tile These") or **Float** (left alone, the default), per combination of displays.

Arrange windows by hand, then choose **Save Whole Layout** from the menu bar. `⌃⌥R` puts everything back.

Building needs [Blood](https://github.com/anomalyco/blood) 0.0.26 and an Apple Development certificate (free, from Xcode → Settings → Accounts).

```sh
blood test
./build.sh   # build/Panemia.app
```

Needs Accessibility permission. Layouts are in `~/Library/Application Support/Panemia/layouts.json`.
