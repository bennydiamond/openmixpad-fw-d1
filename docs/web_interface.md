# Web interface

The device serves its own web console: live readings and control of the dimmer, the settings, and the editor
for the pages on its screen. The pictures were taken from a real device, showing Home Assistant demo data,
with names and addresses of the network replaced. The exceptions are the dimmer, button, software update and
SSH access settings and the recovery page, taken on a PC with made-up data.

[The LCD UI editor](#the-lcd-ui-editor) · [The web console](#the-web-console) · [Recovery page](#recovery-page)

What the screen itself looks like is in the [screen gallery](gallery.md).

## The LCD UI editor

The web console's editor lays out the pages. It mirrors the screen live, and previews each card as the device draws it.
For most cards, the *Layout* menu changes how the icon and the text are arranged. The choices depend on the card's size, and
*Automatic* is what a new card has.

<p align="center"><img src="images/gallery/web_editor.webp" alt="The LCD UI editor: the screen mirror beside the list of pages and cards" width="800"></p>

<table>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_dialog_picker.webp" alt="Choosing what a card shows" width="390"><br><sub>Choosing what a card shows</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_dialog_colours.webp" alt="Colours by value, with the preview" width="390"><br><sub>Colours by value, with the preview</sub></td>
  </tr>
</table>
<table>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_dialog_light.webp" alt="The device's own light" width="390"><br><sub>The device's own light</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_dialog_weather.webp" alt="A weather card" width="390"><br><sub>A weather card</sub></td>
  </tr>
</table>

## The web console

<table>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_dimmer.webp" alt="Dimmer and curve" width="400"><br><sub>Dimmer and curve</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_ux.webp" alt="Button, backlight and night mode" width="400"><br><sub>Button, backlight and night mode</sub></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_homeassistant.webp" alt="Home Assistant" width="400"><br><sub>Home Assistant</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_voice.webp" alt="Voice satellite" width="400"><br><sub>Voice satellite</sub></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_thermal.webp" alt="Thermal watchdog" width="400"><br><sub>Thermal watchdog</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_system.webp" alt="Language and time" width="400"><br><sub>Language and time</sub></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="images/gallery/web_update.webp" alt="Software update: the beta channel and the periodic check" width="400"><br><sub>Software update: the beta channel and the periodic check</sub></td>
    <td align="center" valign="top"><img src="images/gallery/web_ssh.webp" alt="SSH access" width="400"><br><sub>SSH access, in System &amp; Time</sub></td>
  </tr>
</table>

## Recovery page

In Recovery Mode the device serves this page instead of the console: install a package from a file or a URL, read
crash reports, back up and restore the settings, or reset the device. This picture was taken from the same program
running on a PC with made-up data.

![Recovery page](images/gallery/web_recovery.webp)

## Taking the pictures again

With the dev Home Assistant running (`scripts/ha.sh up` in [openmixpad-ha](https://github.com/bennydiamond/openmixpad-ha)) and paired with your device:

```bash
python3 -I tools/gallery/web.py
python3 -I tools/gallery/settings.py   # dimmer, button, software update and SSH access: no device or Home Assistant needed
python3 -I tools/gallery/recovery.py   # the recovery page: no device or Home Assistant needed
```

It needs Python with `websockets`, Docker, ImageMagick, Chromium and SSH access to the device. It loads demo
pages and demo entities for the pictures, switches the dev Home Assistant and the screen to English, and puts
the pages and the exposed entities back when it ends.
