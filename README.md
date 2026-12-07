# BeamNG Police Sim

Police gameplay for BeamNG.drive, made on version 0.40.6.

- **Traffic stops:** pull over AI drivers, run plates and licenses, then warn, cite or arrest. Some run.
- **Violations:** some AI traffic speeds, swerves, drives recklessly or has no headlights.
- **AI police:** units make their own stops, run radar, respond to crashes and come as your backup.
- **Plate reader (ALPR):** front and rear cameras flag stolen cars, warrants and bad registrations.
- **Street names and GPS:** every road gets a name, and you can route to the last radio location.
- **Pistol and spike strips:** shoot out tires, disable engines and end pursuits.
- **Voice dispatch (optional):** talk to an AI dispatcher with your microphone.

## Install

Close BeamNG first. The installer finds your mods folder, installs the mod and adds a launcher.

**Windows 10 or 11:** open Command Prompt and run:

```bat
cd /d "%TEMP%" && curl -fLO https://raw.githubusercontent.com/arcbaseproject/BeamngPolice/main/install.bat && install.bat
```

**Linux and macOS:** open a terminal and run:

```sh
cd /tmp && curl -fLO https://raw.githubusercontent.com/arcbaseproject/BeamngPolice/main/install.sh && sh install.sh
```

BeamNG has no Mac version. On macOS, the installer looks for it in CrossOver, Whisky or Wine.

Then start BeamNG, spawn a police car and turn on AI traffic, including police vehicles.

### Automatic updates

Start the game with **BeamNG Police Sim** in your Start menu (Windows) or app menu (Linux). It installs the newest mod,
then starts BeamNG through Steam. On macOS, open **BeamNG Police Sim** on your desktop, then start BeamNG yourself.
Nothing runs in the background. The launcher doesn't update itself or the voice helper.

### Uninstall

- **Windows Command Prompt:** `"%LOCALAPPDATA%\BeamNGPoliceSim\install.bat" uninstall`
- **Linux and macOS:** `sh ~/.local/share/beamng-police-sim/install.sh --uninstall`

### Install by hand

Put [`police_sim.zip`](https://github.com/arcbaseproject/BeamngPolice/raw/main/dist/police_sim.zip) in the `mods` folder
of your BeamNG user folder. Don't unzip it. This doesn't update itself.

## Set your keys

Nothing is bound by default. Open **Options > Controls** and search for "Traffic Stops".

| Action | Suggested key |
|---|---|
| Initiate stop | `Alt+1` |
| Release / cancel stop | `Alt+2` |
| Show / hide stop menu | `Alt+3` |
| Draw / holster pistol | `Alt+4` |
| Spike strip | `Alt+5` |
| GPS to last radio location | `Alt+6` |
| Fire pistol | Mouse side button |
| Radio push-to-talk | `T` |

You can also bind toggles for the ALPR, street names and radio chatter.

## Make a traffic stop

1. Get behind a car and turn on your lightbar.
2. Press **Initiate stop** and wait for it to pull over.
3. Park behind it and use the Traffic Stop window.

## Voice dispatch (optional)

The helper is a separate program that provides the dispatcher, unit voices and gunshot sounds. Without it, everything
else works, but the radio is silent and you can't call for backup by voice.

You need Python 3.11 or newer, a microphone and a free [Gemini API key](https://aistudio.google.com/apikey).
The install downloads about 250 MB of voices, plus Python packages.

1. Download [`police_sim_helper.zip`](https://github.com/arcbaseproject/BeamngPolice/raw/main/dist/police_sim_helper.zip) and unzip it.
2. In that folder, run `install.bat` (Windows) or `sh install.sh` (Linux and macOS).
3. Put your key after `GEMINI_API_KEY=` in `config.env`. **Never share that file.**
4. Run `start.bat` or `sh start.sh` and leave it open while you play.

On Linux it uses PipeWire's `pw-play` and `pw-record`, or PortAudio if those are missing.

Hold your radio key and try:

- "Dispatch, show me 10-8." (Go on duty to receive calls.)
- "Run that plate."
- "Requesting additional units."
- "Backup can clear."
- "Give me a route to that call."

**Privacy:** while you hold the radio key, your microphone is recorded and sent to Google's Gemini API along with the
game state. Google's free tier may use that data to improve its products. Voices are generated on your PC.

## Siren controls (optional)

"Cycle siren tone" needs Improved Siren Mod, which is not included.
"Rumbler on/off" also needs Whelen CenCom Sapphire presets, which are not included either.

## Known limits

- The pistol has no visible model and leaves no bullet holes. AI drivers have no bodies.
- Backup may appear suddenly behind you if it can't drive there within 30 seconds.
- Street names are generated, so they don't match signs on the map.
- The installer and voice dispatch have not been tested on Windows or macOS yet.

## Build

`python3 build.py` writes the downloads to `dist/`. Pushing them to `main` publishes the update.

## License

[MIT](LICENSE). The helper downloads its voices and packages separately, and those have their own licenses.

The gunshot is from [The Free Firearm Sound Library](https://opengameart.org/content/the-free-firearm-sound-library) (CC0).
