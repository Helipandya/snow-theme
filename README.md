# ❄︎ WinterIsComing ❄︎

A little snowfall for your desktop, on Mac and Windows ☃️

Snow drifts down and settles on your windows, the Dock and the taskbar. Roll it into snowballs, stack them into a snowman, dress it up, and hang some fairy lights while you're at it.

<!-- ![demo](docs/demo.gif) -->

> 👋 Came here from the reel? Pick the easiest option below: **Option 1** if you just want it to snow, **Option 2** if you'd like to build it yourself.

---

## 🍎 Mac

Works on macOS 12 (Monterey) or newer, on both Apple silicon (M1/M2/M3/M4) and Intel Macs.

### Option 1: Download the app (easiest, no coding)

1. Go to the **[Releases page](https://github.com/Helipandya/snow-theme/releases/latest)**.
2. Under **Assets**, download **`WinterIsComing-mac-v1.1.zip`** (not the "Source code" files).
3. Double-click the zip to unzip it. You'll get **WinterIsComing.app**.
4. Drag **WinterIsComing.app** into your **Applications** folder.
5. Open it. A **❄︎** icon appears in the menu bar at the top of your screen, and it starts snowing.

**"Apple could not verify…" / "can't be opened" the first time?**
The app isn't signed with a paid Apple developer account, so macOS is careful the first time. Either:

- Click **Done**, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only have to do this once.
- Or paste this into **Terminal** and press Enter, then open the app again:

  ```bash
  xattr -dr com.apple.quarantine /Applications/WinterIsComing.app
  ```

### Option 2: Build it yourself from this repo

You need Apple's free command line tools. If you've never installed them, open **Terminal** and run this (a window pops up, click **Install**, takes a few minutes):

```bash
xcode-select --install
```

Then download the code:

```bash
git clone https://github.com/Helipandya/snow-theme.git
```

```bash
cd snow-theme
```

**Just try it** (runs it straight from Terminal; close Terminal or press `Ctrl + C` to stop):

```bash
zsh build.sh
```

**Or turn it into a real app** you can keep in Applications:

```bash
zsh make_app.sh 1.1
```

```bash
cp -R dist/WinterIsComing.app /Applications/
```

```bash
open /Applications/WinterIsComing.app
```

### Snow on the Dock too (optional)

Open **System Settings → Privacy & Security → Accessibility** and switch on **WinterIsComing**. Then quit and reopen the app from the ❄︎ menu.

### Start it automatically (optional)

**System Settings → General → Login Items → +** and pick **WinterIsComing**.

---

## 🪟 Windows (beta)

Windows 10 or 11.

### Option 1: Download the app

If there's a Windows zip on the **[Releases page](https://github.com/Helipandya/snow-theme/releases)**, download it, unzip it and open **`WinterIsComing.exe`**.
If Windows shows "Windows protected your PC", click **More info → Run anyway**.

### Option 2: Run it from this repo

1. Install the free **[.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)**.
2. Download this repo: click the green **Code** button above → **Download ZIP**, and unzip it (or use `git clone`).
3. Open **PowerShell** in the unzipped folder and run:

   ```powershell
   cd windows
   dotnet run -c Release
   ```

To make a single `.exe` you can share or keep:

```powershell
cd windows
dotnet publish -c Release -r win-x64 --self-contained -p:PublishSingleFile=true
```

The `.exe` ends up in `windows\bin\Release\net8.0\win-x64\publish\`. (Use `win-arm64` instead of `win-x64` on ARM laptops.)

A **❄** icon shows up in the system tray at the bottom right (click **^** if you don't see it).

---

## ✨ What you can do

- **Watch it snow**: flakes drift down in three soft layers and pile up on your windows
- **Drag a window**: the snow on top slides right off
- **Roll a snowball**: move your mouse sideways over the snow, no clicking needed
- **Push it**: roll one snowball into another and give it a nudge
- **Carry it**: hold the left mouse button on a snowball and take it anywhere
- **Build a snowman**: stack three snowballs (or pick **Build a Snowman** from the menu, Mac) ⛄
- **Dress it up** (Mac): click a snowman to change its hat, face, arms and clothes
- **Snowplow** (Mac): a little yellow plow drives along the bottom of the screen; switch it off in the menu
- **Hang fairy lights**: turn them on from the menu and watch them swing into place

Everything else lives in the ❄︎ menu (menu bar on Mac, system tray on Windows): pause, change how much snow falls, clear it, see how to play, or **Quit**.

## ❓ Troubleshooting

| Problem | Fix |
|---|---|
| Nothing happens when I open it (Mac) | Look for the ❄︎ in the menu bar at the top right. There's no Dock icon on purpose. |
| "App is damaged" or "can't be opened" (Mac) | Run the `xattr` command from Option 1 above. |
| `xcrun: error: invalid active developer path` | Run `xcode-select --install` first. |
| `swiftc: command not found` | Same: run `xcode-select --install`. |
| No snow on the Dock | Allow it under Privacy & Security → Accessibility, then restart the app. |
| How do I stop it? | ❄︎ menu → **Quit**. |

Don't worry, the app never connects to the internet, and all of its code is right here 💙

## 🎨 Make it yours

Every setting lives at the top of `WinterIsComing.swift` (Mac) and `windows/Program.cs` (Windows): how much snow falls, how fast, how big a snowball can grow. Change a number and run `zsh build.sh` again.

## 📁 What's in here

```
WinterIsComing.swift   the whole Mac app (one file)
build.sh               build and run it on Mac
make_app.sh            package it as WinterIsComing.app + a zip
windows/               the Windows version (C# / .NET 8)
assets/icon.png        the app icon
```

## 💙 Credits & license

Based on [WINTER_IS_COMING](https://github.com/yike-shi/WINTER_IS_COMING) by Shi Yike. Released under the [MIT License](LICENSE).
