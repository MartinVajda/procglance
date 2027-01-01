# ProcGlance

**See what your Mac is really doing.**

A fast, native task manager for macOS with a familiar Windows 11-style layout. Free and open source.

![Processes grouped by type and sorted by name](docs/processes.png)

![Performance page in dark mode: processor use and temperature](docs/performance-dark.png)

![Battery in dark mode: power use, temperature and the apps that drain it the most](docs/battery-dark.png)

## Features

- **Processes**: CPU, memory, disk, network and GPU for every app, with helper processes grouped under the app they belong to. Sort by any resource to bring the heaviest processes to the top.
- **Performance**: live graphs for the CPU (overall or per core), memory, disks, network and GPU, with the temperature of the CPU, GPU, built-in SSD and Wi-Fi, and fan speeds. On a MacBook also the battery: power use in watts, time left, temperature, capacity, charge cycles and the apps that drain it the most.
- **App history**: processor time, network and disk use of every app for today, 7 or 30 days. It is recorded while ProcGlance runs and stays in a file on your Mac.
- **Startup apps, Users, Details and Services** pages, including launchd agents and services.
- **Ports**: see which process listens on a TCP port. Type `:3000` in the search box to find who holds it, or just `:` to list everything that listens.
- **Control**: end, force quit, suspend or resume a process, or move it to efficiency mode.
- **Administrator mode** (optional): disk activity and control of system processes.
- **Menu bar** (optional, in Settings): CPU and memory load at a glance, with the heaviest processes one click away, and optionally the CPU temperature. With the window closed the app measures only the total load, and twice a minute the processes for the app history.
- **Columns**: in Processes and Details, drag a header to move it, drag its right edge to resize it (double-click to restore), right-click to show or hide columns. The layout is remembered.
- **Window buttons**: the standard ones of macOS, or as in Windows if you choose so in Settings.
- **New versions**: the app tells you when a newer release is out and installs it with one click. You can turn the notice off in Settings.
- Light and dark theme.
- **15 languages**: English, Arabic, Bengali, Chinese (Simplified), Czech, French, German, Hindi, Indonesian, Japanese, Polish, Portuguese, Russian, Slovak and Spanish. The app follows the language of your Mac.
- No account and no tracking.

## Install

Requires macOS 14 or later, on Apple silicon or Intel.

1. Download the `.dmg` from [Releases](https://github.com/MartinVajda/procglance/releases).
2. Open it and drag **ProcGlance** to **Applications**.
3. Open ProcGlance. It is not notarized by Apple yet, so macOS blocks the first launch. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

## Keyboard

| Key | Action |
| --- | --- |
| ↑ ↓, Page Up, Page Down, Home, End | Move in the list, with Shift select a range |
| → ← | Expand or collapse a task |
| Delete | End the selected tasks |
| ⌥⌘Delete, Shift+Delete | Force quit |
| ⌘P | Suspend or resume |
| ⌘E | Efficiency mode |
| ⌘F | Search, then ↓ to go to the list |
| ⌘N | Run new task |
| ⌘1 to ⌘7, ⌘, | Switch pages, open Settings |

⌘-click and Shift-click select several tasks.

## Administrator mode

Without administrator rights, macOS does not show the disk activity of processes owned by other users and does not let you end them. **Administrator mode** asks for your password and starts a helper with root rights.

- You type the password into the macOS dialog. The app never sees it.
- Nothing is installed permanently. A temporary copy of the helper in `/private/var/root` is deleted when the app quits.
- The helper talks to the app over a private socket, both sides verify each other, and it accepts only three commands: measure, signal a process, and set efficiency mode.
- If you already allow Touch ID for `sudo`, ProcGlance uses it instead of the password.

## Good to know

- 100% CPU means the whole processor, as in Windows. To count 100% per core like Activity Monitor, change **CPU usage of processes** in Settings.
- Processes that belong to macOS cannot be suspended, because that could freeze your Mac.
- Without administrator mode, memory and threads of other users' processes and all `kernel_task` values refresh every 5 seconds, and disk activity of other users' processes is not shown.
- Listening ports of other users' processes are visible only in administrator mode.
- Once a day the app asks GitHub for the number of the latest release. It sends no data about you or your processes, and it never downloads or installs anything by itself. Turn off **Notify about new versions** in Settings to stop it.
- **Update** downloads the new version from this repository and replaces the app only if the file is signed with the maintainer's key. If anything fails, your current version stays.
- Temperature is the value of the hottest sensor of the CPU, GPU, SSD, Wi-Fi or battery. It needs no administrator rights, and ProcGlance only reads the sensors, it never controls the fans. Apple does not document them, so on some Macs a value may be missing. Macs without a fan show no fan speed.
- The energy use of apps is an estimate by macOS (the tool `top`) from the activity of processes. It shows their shares, not watts, and does not include the display.
- Search online opens a Google search for the process name, only when you click it.

## Build from source

You need the Command Line Tools (`xcode-select --install`). Xcode is not required. The script uses the macOS 26 SDK when it is installed; with SDK 27 you need full Xcode.

```bash
./build.sh          # app for this Mac, in build/
./build.sh --dmg    # universal app in a disk image
./build.sh --release    # the same, signed for the built-in update (maintainer only)
build/ProcGlance.app/Contents/MacOS/ProcGlance --selftest
```

## Translations

Apart from English and Slovak, the translations were drafted with AI and not yet checked by native speakers. Corrections are welcome: edit `Resources/<language>.lproj/Localizable.strings` and open a pull request.

To add a language, use the English file as a template:

1. Copy the folder `Resources/en.lproj` to `Resources/<language code>.lproj`, for example `it.lproj` for Italian.
2. In `Localizable.strings`, translate only the text to the right of `=`. The left side must stay as it is.
3. Keep every `%@`, the app puts a name or a number there. If two of them have to swap places, write `%1$@` and `%2$@`.
4. Build the app and check the file. The test lists texts that are missing or have a wrong `%@`:

   ```bash
   ./build.sh
   build/ProcGlance.app/Contents/MacOS/ProcGlance --selftest
   ```

5. See it in the app without changing the language of your Mac:

   ```bash
   open -n build/ProcGlance.app --args -AppleLanguages "(it)"
   ```

6. Open a pull request.

A text that is missing in a translation is shown in English.

## License

[MIT](LICENSE). Windows is a trademark of Microsoft. ProcGlance is not affiliated with Microsoft or Apple.
