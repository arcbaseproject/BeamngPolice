# BeamNG Police Sim

Police gameplay for BeamNG.drive, made on version 0.40.6.

- **Traffic stops:** pull over AI drivers, run plates and licenses, then warn, cite or arrest. Some run.
- **Violations:** some AI traffic speeds, swerves, drives recklessly or has no headlights.
- **AI police:** units make their own stops, run radar, respond to crashes and come as your backup.
- **Plate reader (ALPR):** front and rear cameras flag stolen cars, warrants and bad registrations.
- **Street names and GPS:** every road gets a name, and you can route to the last radio location.
- **Pistol and spike strips:** shoot out tires, disable engines and end pursuits.
- **Voice dispatch (optional):** talk to an AI dispatcher with your microphone.

## Install the mod

1. Download [`police_sim.zip`](https://github.com/arcbaseproject/BeamngPolice/raw/main/dist/police_sim.zip). Don't unzip it.
2. In the BeamNG launcher, open **Manage User Folder > Open in Explorer** and put the zip in `mods`.
3. Start BeamNG, load a map and spawn a police car.
4. Turn on AI traffic, including police vehicles.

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
2. Run `install.bat` (Windows) or `./install.sh` (Linux).
3. Put your key after `GEMINI_API_KEY=` in `config.env`. **Never share that file.**
4. Run `start.bat` or `./start.sh` and leave it open while you play.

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
- Windows support for voice dispatch has not been tested yet.

## Build

`python3 build.py` writes both zips to `dist/`.

## License

[MIT](LICENSE). The helper downloads its voices and packages separately, and those have their own licenses.
