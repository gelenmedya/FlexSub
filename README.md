<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="FlexSub icon">

# FlexSub

**Turn a Bose SoundLink Flex into a subwoofer for your MacBook's speakers.**

FlexSub is a small menu bar app. Plug the speaker into your Mac with USB-C and it plays the low end
under the MacBook's own speakers, time-aligned and following your volume keys.

[![Download](https://img.shields.io/github/v/release/gelenmedya/FlexSub?label=Download&color=F58C21)](https://github.com/gelenmedya/FlexSub/releases/latest)
![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-333333)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-333333)
[![MIT license](https://img.shields.io/badge/license-MIT-333333)](LICENSE)

[![Sponsor on GitHub](https://img.shields.io/badge/Sponsor-GitHub-EA4AAA?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/gelenmedya)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/ozerguzel)

<img src="docs/screenshot.png" width="430" alt="The FlexSub panel: a crossover graph with the sub band in orange, level sliders, volume following and alignment controls">

</div>

> [!IMPORTANT]
> **FlexSub works only with the 1st-generation SoundLink Flex on firmware 1.0.20.**
> The USB audio mode it uses was found and verified on exactly that model and firmware.
> The 2nd-generation Flex and any other firmware are not supported: FlexSub
> checks the model and version first and refuses to send anything to an unknown device.
> 1.0.20 is the only firmware Bose has released for the 1st-gen Flex so far. If Bose ever ships a
> newer one, FlexSub will stop switching the speaker until that version is checked, so think twice
> before updating the speaker in the Bose app.

> [!WARNING]
> FlexSub is a personal project, shared as is. It talks to the speaker through an undocumented
> mode that Bose does not support. Use it at your own risk; the authors accept no responsibility
> for any damage, data loss or other problems. See [Disclaimer](#disclaimer).

## What it does

MacBook speakers sound wide and clear, but they can't move much air below about 150 Hz. The
SoundLink Flex can. FlexSub splits your Mac's sound between them:

- **Subwoofer mode.** The MacBook speakers keep playing everything they're good at. The Flex gets
  only the bass below the crossover, so the stereo image stays on the laptop and the low end fills in.
- **Speaker Only mode.** Everything plays on the Flex, and your Mac's volume keys control it.
- **MacBook Only mode.** The Flex stays connected but silent.

Unplug the speaker and FlexSub steps aside: no capture, no muting, your Mac sounds exactly as it
did before.

### Features

- **Drag the crossover graph** to set where the bass splits off (left and right) and how loud the
  sub plays (up and down). The orange band glows with the bass as it plays.
- **Time alignment.** USB audio arrives a little later than the built-in speakers. A click test
  and a millisecond slider line the two up so the bass hits with the music, not after it.
- **Follows your volume.** Set a reference volume once; the sub then rises and falls with the
  volume keys in proportion. The speaker's own volume is never touched.
- **Hold to compare** for instant A/B listening with and without the sub.
- **Switches the speaker to USB audio automatically** when you plug it in, and back to normal
  mode when you quit.
- Works with anything that plays on your Mac, including Apple Music with Dolby Atmos.

## Requirements

- A Mac with Apple silicon running **macOS 14.2** or later
- A **Bose SoundLink Flex (1st generation)** with firmware **1.0.20**. This is the hard requirement;
  see the note at the top.
- A USB-C cable that carries data, not only power

To check the firmware, open the Bose app, select the speaker and look under its settings for the
product or software version. If FlexSub finds another version it shows "Unsupported speaker
firmware" and changes nothing.

## Install

1. Download `FlexSub-<version>.zip` from the [latest release](https://github.com/gelenmedya/FlexSub/releases/latest)
   and move **FlexSub.app** to your Applications folder.
2. The app isn't notarized by Apple, so the first time, Control-click it and choose **Open**, then
   **Open** again.
3. Plug in the speaker. When macOS asks, allow **System Audio Recording**. FlexSub needs it to
   split the sound; nothing is recorded or saved.

### Build from source

You need the Xcode command line tools (Xcode 26 for the Liquid Glass icon; older versions use a
flat icon).

```
git clone https://github.com/gelenmedya/FlexSub.git
cd FlexSub
./build.sh install
```

`./build.sh` builds into `build/`, `./build.sh install` copies the app to `~/Applications`, and
`./build.sh zip` makes a release archive.

## First-time setup

1. Play some music and open FlexSub from the menu bar.
2. Choose the **Click** test under Alignment. If you hear a double click, move the slider until it
   becomes a single click: right if the sub is late, left if it's early. Switch the test off.
3. Set your usual listening volume with the volume keys and press **Set** next to Reference.
4. Drag the dot on the graph until the bass sounds even. Around 100 to 140 Hz usually works.
5. Use the speaker's own **+** and **–** buttons to set its maximum level once. FlexSub never
   changes it.

If the bass gets thinner when the sub comes in, turn on **Invert**.

## How it works

FlexSub captures the Mac's system audio with a Core Audio process tap, mutes the original, and
plays it back through a private aggregate device made of the MacBook speakers and the Flex. On the
way, a 4th-order Linkwitz-Riley low-pass (plus a 35 Hz subsonic filter) makes the sub feed, and
delay lines line up the two devices.

The Flex has a hidden USB audio mode. FlexSub turns it on with a few HID commands on every
connection; it does **not** modify the speaker's firmware, and the speaker behaves exactly as before
on other computers.

## Safety

- FlexSub never writes the speaker's hardware volume. The Flex's USB volume control is unreliable,
  and driving it can jump straight to full volume. All level changes happen digitally, with hard
  limiting and short fades.
- Unsupported models and firmware are refused before any command is sent.
- On quit, FlexSub returns the speaker to its normal mode.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| "Couldn't connect" | Unplug the speaker, plug it back in, then choose Try Again. Check that the cable carries data. |
| "Unsupported speaker firmware" | Only the 1st-gen Flex with firmware 1.0.20 works. Nothing was changed on the speaker. |
| "Needs System Audio Recording permission" | Choose Open Settings and turn FlexSub on under System Audio Recording. |
| No bass from the speaker | Check its own volume with its + button, and that Subwoofer mode is selected. |
| Bass sounds late or smeared | Run the Click test again and adjust Alignment until you hear a single click. |

Still stuck? Choose **Copy Diagnostics** from the gear menu and paste it into a
[new issue](https://github.com/gelenmedya/FlexSub/issues/new). It contains no serial numbers or
personal data.

## Credits

FlexSub stands on the work of **[bose-usb-bridge](https://github.com/coldwaterkimkim/bose-usb-bridge)**
by its contributors, who found the SoundLink Flex's hidden USB audio mode and wrote the safe,
narrowly scoped helper programs that switch it on. FlexSub bundles those helpers unchanged under
their MIT license (see [ThirdParty](ThirdParty)). If FlexSub is useful to you, please give that
project a star too.

## Support

FlexSub is free and open source. If it made your MacBook sound better, you can support its
development:

<a href="https://github.com/sponsors/gelenmedya"><img src="https://img.shields.io/badge/Sponsor%20on%20GitHub-EA4AAA?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor on GitHub"></a>
<a href="https://buymeacoffee.com/ozerguzel"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black" alt="Buy Me a Coffee"></a>

## Disclaimer

FlexSub is a hobby project made for our own use and shared in case it helps others. It is provided
"as is", without warranty of any kind, as stated in the [MIT license](LICENSE).

- It relies on an undocumented USB audio mode that Bose does not support or endorse. A firmware
  update from Bose could change or remove that mode at any time.
- Running it is your decision. The authors are not responsible for any damage to your speaker,
  your Mac, your hearing or anything else, nor for any loss arising from its use.
- There is no guaranteed support. Issues and pull requests are welcome and handled when time allows.

Keep the speaker's own volume at a comfortable level before you start, and turn it down if
anything sounds wrong.

## License

[MIT](LICENSE). The bundled bose-usb-bridge helpers are also MIT licensed.

Bose and SoundLink are trademarks of Bose Corporation. FlexSub is an independent project and is
not affiliated with or endorsed by Bose Corporation. MacBook and macOS are trademarks of Apple Inc.
