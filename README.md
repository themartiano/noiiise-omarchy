# Noiiise for Omarchy

Procedural noise for focus and sleep, from deep brown to bright white, with a
field of sand that moves with it, in the app's own colors; the panel around
it follows your theme. The
[Noiiise iPhone app](https://apps.martiano.me/noiiise), as an Omarchy shell plugin.

![The Noiiise panel open under its mark in the Omarchy bar, noise playing](preview.png)

## Install

```sh
omarchy plugin add https://github.com/themartiano/noiiise-omarchy --enable
```

Needs Omarchy 4 and PipeWire (`pw-cat`), which Omarchy ships with. The engine
is prebuilt for x86_64 and aarch64. The mark joins the right side of the bar;
move it like any other widget.

Settings, in the widget's settings:

- **Mono**: the same noise in both ears, for one earbud or a mono speaker.
- **Show volume beside the icon**: the volume next to the mark while noise plays.

To remove it: `omarchy plugin remove martiano.noiiise`.

## Use

| Where | What | Does |
| --- | --- | --- |
| Bar | click | open the field |
| | right or middle click | play or pause |
| | scroll | volume |
| Field | click | play or pause |
| | drag | up and down for volume, sideways from deep to bright |
| | scroll | the same: vertical, horizontal (or Shift) |
| Panel | buttons | play or pause, mono, full screen |
| | sliders | volume, tone (deep to bright), as in Omarchy's audio panel |
| Full screen | move the pointer | the panel's controls, at the bottom until it rests |
| Media keys | play/pause, headset buttons | play or pause, like a music player (MPRIS: `playerctl -p noiiise`) |
| Keys | `Space` `Enter` | play or pause |
| | `↑` `↓` `k` `j` | volume (`Shift` for finer steps) |
| | `←` `→` `h` `l` | deeper, brighter |
| | `f` | full screen |
| | `m` | mono |
| | `Esc` / `Tab` | close / next panel |

Everything is reachable from the shell:

```sh
omarchy-shell martiano.noiiise toggle          # or play, pause
omarchy-shell martiano.noiiise volume 40       # percent; +5 and -5 are relative
omarchy-shell martiano.noiiise brightness 30   # 0 deep ... 100 bright
omarchy-shell martiano.noiiise open            # or close
omarchy-shell martiano.noiiise immersive       # full screen field
omarchy-shell martiano.noiiise status          # {"playing":true,"volume":60,...}
```

For example, in `~/.config/hypr/bindings.conf`:

```
bindd = SUPER ALT, N, Noiiise, exec, omarchy-shell martiano.noiiise toggle
bindd = SUPER ALT SHIFT, N, Noiiise full screen, exec, omarchy-shell martiano.noiiise immersive
```

## How it works

```
core/      the noise generator in C, ported from the iPhone app's NoiseDSP.swift
engine/    noiiise-engine: core → raw float audio → pw-cat (PipeWire)
shaders/   field.glsl, the app's NoiseField.metal in GLSL; .qsb for Qt
site/      the website: the same core as WebAssembly, the same shaders in WebGL 2
*.qml      the plugin: Service (one engine, IPC), Widget (mark, panel), Overlay (full screen)
```

**Sound.** White noise through eight fixed filters that tilt it from brown
through pink to white, with loudness matched across the range, an infrasound
high-pass, S-curve fades and a 40 dB volume taper. `tests/dsp_test.c` checks
the C against output recorded from the Swift, sample for sample.

**Engine.** The service starts one `noiiise-engine` and sends it one command
per line (`play`, `pause`, `volume 0.6`, `brightness 0.1`, `mono 1`); the
engine answers with JSON events. It renders 48 kHz stereo and feeds `pw-cat`,
which it opens on play and closes once a pause has faded to silence, so
nothing holds the audio device while paused.

**Media keys.** The engine is also an MPRIS player on the session bus
(`org.mpris.MediaPlayer2.noiiise`, track name "Deep noise" and so on), through
a small D-Bus client of its own, so the binary stays static. Media keys,
headset buttons, `playerctl` and Omarchy's media controls reach it like any
music player; their requests go to the shell, which decides what plays.

**Field.** Two passes, as on the phone: broad clouds at half resolution, then
grain at full resolution, in the app's own colors: amber and rose sand at the
deep end, steel and lavender at the bright end, whatever the theme. The noise
is brown, pink or white, not the desktop's palette; the panel and controls
around it follow the theme.

**Long sessions.** The field is drawn only while it is open: paused, its sand
drifts on slowly, as on the phone, and nothing is drawn while it is closed.
As in the app, reduced motion does not still the sand: it is the interface.
The full-screen field only exists while it is open. Closed and paused, the
plugin uses no CPU at all, and while playing the engine needs a fraction of
a percent of one core. The clouds' drift is worked out on the CPU in double
precision and handed to the shader wrapped, so the sand is as fine after a
night as in its first minute. Audio that drops out (a device change, a
resume) comes back; only failures in a row give up.

## Building

The engine binaries, the `.qsb` shaders and the WebAssembly are committed, so
`omarchy plugin add` needs no compiler. All of them are built reproducibly in
a pinned container, and CI rebuilds them and fails if anything committed
differs:

```sh
make build     # rebuild bin/, shaders/*.qsb, site/noiiise.wasm (Docker)
make check     # fail if a generated file is out of date with its source
make test      # DSP tests anywhere; engine protocol tests on Linux
make install   # copy into ~/.config/omarchy/plugins and enable
make site      # serve the website on http://localhost:8040
```

`scripts/build-site.py [omarchy-checkout]` regenerates `site/playback.js` from
`Playback.js` and, given an Omarchy checkout, `site/themes.json`.

## License

MIT. Theme palettes in `site/themes.json` come from
[Omarchy](https://omarchy.org) (MIT).
