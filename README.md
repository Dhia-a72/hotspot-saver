# Hotspot Saver

A small menu bar app that counts the data you use on a hotspot, warns you at a limit, and offers to close the apps you choose. It also shows which apps use the most RAM.

## Install it
You need a Mac with Apple silicon, macOS 14 or later, and Apple's Command Line Tools (`xcode-select --install`).
1. Download this project and open Terminal in its folder.
2. Run `./build.sh`. It makes `build/Hotspot Saver.app`.

## Use it
- Open `build/Hotspot Saver.app`. Its icon appears in the menu bar; click it to open the window.
- **Data:** what you've used on this hotspot, today and this month, and the top apps.
- **RAM:** memory and swap in use, a green, yellow and red graph of the last 30 minutes, and the biggest apps. Click **Quit** twice to close one. When memory turns red, a card tells you and the menu bar icon turns red.
- **Settings:** your limit, the apps it offers to close, and opening at login.

## Good to know
- It never closes anything without your click, and never forces an app to quit, so you can save your work first.
- A break of less than 30 minutes continues the same count. Click **Start from zero** when you switch to another friend's hotspot, because all iPhone hotspots look the same to it.
- If a hotspot isn't recognized (some Android phones), tick **Treat this network as a hotspot**.
- With a VPN, the total is right, but most data may appear under the VPN app.
- It sends nothing online. It needs no Accessibility permission.

## Change it
- `./build.sh` builds the app. `./test.sh` checks the counting. `./test.sh live` also opens and closes Calculator to check the real steps.
- `Core.swift` counts, `System.swift` reads from macOS, `Model.swift` decides, `Views.swift` draws, `main.swift` starts it.

To remove it: quit it from Settings, then delete this folder.
