# Monitor Master

A small Windows tray app that controls each of your monitors separately. Black out one screen while you keep working on another, dim it, switch its input, or have it go dark on a timer.

<img src="assets/icon.png" width="128" alt="Monitor Master icon">

## Features

For each monitor:

- **Black out**: covers the screen in pure black. Windows still sees the monitor, so your open windows stay where they are.
- **Standby**: puts the monitor itself to sleep to save power.
- **Brightness and contrast**: changes the monitor's own settings. Where that isn't possible, brightness falls back to software dimming.
- **Blue light filter**: per-monitor strength, with an optional daily schedule.
- **Input switching**: HDMI, DisplayPort, USB-C and so on.
- **Refresh rate and HDR**: see and change them. A new refresh rate undoes itself after 15 seconds unless you confirm it.
- **Two timers**: go dark after the monitor has been unused for a while, or once after a countdown.
- **Details**: model, resolution, refresh rate, scaling, connection, color depth, color format and HDR status.

The panel has light and dark modes. Drag its edges to resize it: the monitor sections rearrange to fit, and it remembers the size.

## Install

1. Download `MonitorMaster.exe` from the **Releases** page.
2. Run it. There is no installer. The app opens its panel and stays in the system tray.
3. To open it at sign-in, tick **Start with Windows**.

Windows may show a "Windows protected your PC" message because the app isn't code-signed. If you'd rather not run the `.exe`, use the source instead: install [AutoHotkey v2](https://www.autohotkey.com/) and double-click `MonitorMaster.ahk`.

**To remove it:** untick **Start with Windows**, choose **Quit** from the tray icon, then delete the `.exe` and the `%AppData%\MonitorMaster` folder.

## Shortcuts

| Keys | Action |
|---|---|
| Win+Ctrl+Shift+Q | Black out every monitor, or restore them all |
| Ctrl+Alt+1 to 9 | Black out or restore that monitor |
| Ctrl+Alt+B | Black out or restore the monitor under the mouse |
| Ctrl+Alt+0 | Restore every monitor |
| Ctrl+Alt+M | Open the panel |

Clicking a black screen also restores it.

## Requirements

- Windows 10 or 11, 64-bit.
- Hardware brightness, contrast, input switching and standby need a monitor that supports **DDC/CI**. Most desktop monitors do, but it may be turned off in the monitor's own menu. Laptop screens usually don't support it, and some docks and adapters block it.

## Known limits

- Black out does not cut power. On an LCD the backlight stays on, so use Standby to save power.
- Some monitors can't be woken from standby by the PC, and need their power button.
- Some monitors disconnect in standby, and Windows then moves windows to the other screens.
- After you switch a monitor's input, some monitors ignore the PC until you switch back with their own buttons.
- The blue light filter may have no effect while HDR is on, and can clash with Windows Night light.
- The unused timer only notices mouse and keyboard use, so it can black out a screen that is playing a video.
- Games in exclusive fullscreen may draw over the black cover.
- Settings are stored by monitor number, so they can swap if Windows renumbers your monitors.

## Privacy

The app makes no network connections. Its settings are saved in `%AppData%\MonitorMaster\settings.ini`.

## Build it yourself

Every push is compiled by the GitHub Actions workflow in `.github/workflows/build.yml`. To build locally, open `MonitorMaster.ahk` in Ahk2Exe, choose the AutoHotkey v2 64-bit base file and `assets/icon.ico`, and press Convert.

To publish a release, update the version number in both places at the top of `MonitorMaster.ahk`, then create a release on GitHub with a new tag such as `v0.9.5`. The workflow builds the `.exe` and attaches it a few minutes later.

## Reporting a problem

Please include your Windows version, the monitor model, how it is connected (HDMI, DisplayPort, dock), and what you expected to happen.

## License

The source code is under the [MIT License](LICENSE). The compiled `.exe` also contains the [AutoHotkey](https://github.com/AutoHotkey/AutoHotkey) v2.0.18 runtime, which is licensed under the GNU GPL v2.
