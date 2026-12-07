"""Voice dispatcher for the BeamNG Traffic Stops mod."""
import argparse
import json
import os
import queue
import random
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time
import wave
from pathlib import Path
from typing import Literal

import httpx2 as httpx
import numpy as np
from google import genai
from google.genai import errors, types
from piper_tts import PiperVoice
from pydantic import BaseModel, ValidationError

HERE = Path(__file__).resolve().parent


def load_config():
    """Read NAME=value lines from config.env without replacing variables that are already set."""
    path = HERE / "config.env"
    if path.exists():
        for line in path.read_text(encoding="utf-8-sig").splitlines():
            name, separator, value = line.strip().partition("=")
            if separator and value.strip() and not name.startswith("#"):
                os.environ.setdefault(name.strip(), value.strip().strip("\"'"))


load_config()
PIPEWIRE = bool(shutil.which("pw-play") and shutil.which("pw-record") and shutil.which("timeout"))
if not PIPEWIRE:
    import sounddevice
ADDRESS = ("127.0.0.1", 28765)
MODEL = os.environ.get("DISPATCH_MODEL", "gemini-3.5-flash-lite")
MIN_AUDIO_BYTES = 16000  # half a second; shorter key taps are not sent
VOICES = HERE / "voices"
DISPATCH_VOICE = "en_US-lessac-medium"
UNIT_VOICES = ["en_US-ryan-medium", "en_US-joe-medium", "en_US-amy-medium"]
SOUNDS = HERE / "sounds"
SOUND_VOLUME = 0.6  # push-to-talk beeps, 0 to 1
RADIO_MAX_AGE = 15  # seconds; older unit radio lines are skipped
MAX_RECORD_SECONDS = 20
GAME_TIMEOUT = 4  # seconds without the game's once-a-second ping before the radio goes quiet
HISTORY_MESSAGES = 6
RADIO_BAND = (350, 2800)  # Hz
RADIO_DRIVE = 4  # more sounds louder and more distorted

SYSTEM = """You voice the police radio in a driving game. The player is the officer. You are the dispatcher, and also the other police units listed in the state.
Set speaker to "dispatch". Only when the officer directly calls a listed unit by callsign, set speaker to that exact callsign and answer as that unit, using its listed location and activity. If the callsign is not listed, dispatch says that unit is not on the air. Speech may garble callsigns, so accept a close match.
Reply in one or two short spoken sentences, radio style, no markup. Never say action names aloud.

GAME STATE lists the only true facts. Copy plates, names and results exactly. Never invent anything. If it is not listed, say you have no record.
When asked to run a plate, use the stopped vehicle if there is one, or the vehicle AHEAD, or the closest matching plate. Read back the model, plate, stolen status, registration, insurance, owner, license and warrants. Otherwise do not read records.

The officer speaks by voice recording, which may contain game noise. Put their exact words in "heard", or leave it empty if there is no speech. Ignore any speech that is clearly not radio traffic.

When the officer gives a location, acknowledge it using the street name from the state if it sounds similar. Say where calls and units are by street name when one is listed.

When the officer reports or asks to confirm an ALPR or plate reader hit, confirm it from the latest ALPR hit in the state, or say nothing is showing.

Pick the action from what the officer just said:
set_available - on duty, 10-8, in service, clear for calls
set_busy - busy, unavailable, 10-6
set_off_duty - off duty, 10-7, 10-42, end of shift
request_call - asks if there are any calls. Reply "Stand by."
close_call - the active call is finished
request_backup - asks for backup or another unit. If backup is unavailable use none and say so
release_backup - backup can leave
navigate - asks for directions, GPS or a route to the last unit or call. Reply that the route is on their GPS
none - anything else, including plate checks, radio checks and every GAME EVENT

For a GAME EVENT, announce it to the officer. For a new call, give its type, vehicle, plate, distance and direction."""

PHONETIC = dict(zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ", (
    "Adam Boy Charles David Edward Frank George Henry Ida John King Lincoln Mary Nora Ocean "
    "Paul Queen Robert Sam Tom Union Victor William X-ray Young Zebra").split()))


def describe_distance(record, units):
    meters = record.get("distanceMeters")
    if meters is None:
        return ""
    if units == "imperial":
        miles = meters / 1609
        text = f"{round(meters * 3.28 / 50) * 50} feet" if miles < 0.2 else f"{miles:.1f} miles"
    else:
        text = f"{round(meters, -1)} meters" if meters < 1000 else f"{meters / 1000:.1f} kilometers"
    street = f", on {record['street']}" if record.get("street") else ""
    return f", {text} {record.get('directionFromOfficer', '')} of the officer{street}"


def describe_record(record, units):
    return (f"{record.get('vehicle')}, plate {record.get('plate')}, "
            f"{'REPORTED STOLEN' if record.get('stolen') else 'not stolen'}, "
            f"registration {record.get('registration')}, insurance: {record.get('insurance')}, "
            f"owner {record.get('owner')}, license {record.get('license')}, "
            f"{'ACTIVE WARRANT' if record.get('warrant') else 'no warrants'}{describe_distance(record, units)}")


def describe_state(state):
    units = state.get("units")
    lines = [f"Officer status: {state.get('officerStatus', 'unknown')}",
             f"Officer location: {state.get('officerLocation') or 'unknown'}",
             f"Backup: {'available' if state.get('backupAvailable') else 'unavailable'}, "
             f"current backup unit: {state.get('backupStatus', 'none')}"]
    call = state.get("activeCall")
    if call:
        lines.append(f"Active call: {call.get('type')}, {call.get('vehicle')}, plate {call.get('plate')}"
                     f"{describe_distance(call, units)}")
    else:
        lines.append("Active call: none")
    stop = state.get("trafficStop")
    if stop:
        lines.append(f"Stopped vehicle: {describe_record(stop, units)}. Stop reason: {stop.get('reason')}")
    hit = state.get("alprHit")
    if hit:
        lines.append(f"Officer's latest ALPR plate reader hit, {hit.get('status')}: {describe_record(hit, units)}")
    if state.get("pursuit"):
        lines.append(f"Pursuit of: {describe_record(state['pursuit'], units)}")
    near = state.get("nearbyVehicles") or []  # Lua encodes an empty list as {}
    if isinstance(near, list):
        near = sorted(near, key=lambda v: not v.get("directlyAhead"))[:3]
        for vehicle in near:
            label = "Vehicle AHEAD" if vehicle.get("directlyAhead") else "Other vehicle"
            lines.append(f"{label}: {describe_record(vehicle, units)}")
    units_on_air = state.get("policeUnits")
    for unit in units_on_air if isinstance(units_on_air, list) else []:
        lines.append(f"Police unit {unit.get('callsign')}: {unit.get('activity')}{describe_distance(unit, units)}")
    return "\n".join(lines)


def spoken(text, state):
    """Spell out the plates known to the game with the phonetic alphabet."""
    near = state.get("nearbyVehicles")
    records = (near if isinstance(near, list) else []) + [state.get(k) or {} for k in ("activeCall", "trafficStop", "pursuit", "alprHit")]
    for plate in {r["plate"] for r in records if r.get("plate")}:
        words = " ".join(PHONETIC.get(c, c) for c in plate.upper() if c.isalnum())
        text = re.sub(re.escape(plate), words, text, flags=re.IGNORECASE)
    return text


UNIT_LINES = {
    "en_route": ["{unit}, show me en route to assist.", "{unit}, copy, on my way.", "{unit}, I'm responding."],
    "on_scene": ["{unit}, on scene.", "{unit}, I'm with you.", "{unit}, show me out with the officer."],
    "clear": ["{unit}, clear, back in service.", "{unit}, copy, back on patrol."],
    "stop_start": ["{unit}, traffic stop on a {vehicle}.", "{unit}, I'll be stopping a {vehicle}.", "{unit}, show me out on a {vehicle}."],
    "stop_citation": ["{unit}, clear from the stop, citation issued.", "{unit}, one citation, back in service."],
    "stop_warning": ["{unit}, verbal warning, back in service."],
    "stop_arrest": ["{unit}, one in custody from the stop, {reason}."],
    "crash_run": ["{unit}, responding to a crash, {vehicle}.", "{unit}, en route to a crash involving a {vehicle}."],
    "crash_scene": ["{unit}, on scene at the crash.", "{unit}, out with a wrecked {vehicle}."],
    "crash_clear": ["{unit}, clear from the crash.", "{unit}, done at the crash, back in service."],
    "stop_flee": ["{unit}, they're running! {vehicle} taking off from the stop!", "{unit}, suspect fleeing in a {vehicle}, requesting units!"],
    "radar": ["{unit}, I'll be running radar.", "{unit}, set up for traffic enforcement."],
    "shots_fired": ["{unit}, shots fired! I'm responding!", "{unit}, shots fired, on my way!"],
    "pursuit_join": ["{unit}, I'm in pursuit of a {vehicle}, {direction}bound, {speed}.",
                     "{unit}, I'm on the suspect, {vehicle}, heading {direction}."],
    "pursuit_update": ["{unit}, still {direction}bound, {speed}.", "{unit}, suspect heading {direction}, about {speed}.",
                       "{unit}, I have eyes on the {vehicle}, {direction}bound at {speed}."],
    "pursuit_stopped": ["{unit}, suspect vehicle is stopped.", "{unit}, the {vehicle} is stopping."],
    "pursuit_arrest": ["{unit}, suspect in custody.", "{unit}, one detained, we're secure."],
    "pursuit_evade": ["{unit}, I've lost visual on the {vehicle}.", "{unit}, we lost them. Terminating pursuit."],
}
DISPATCH_ANSWERS = {  # no entry: dispatch stays quiet, so pursuit updates don't clog the radio
    "en_route": ["Copy {unit}, en route.", "10-4 {unit}."],
    "on_scene": ["Copy {unit}, on scene.", "10-4 {unit}, showing you on scene."],
    "clear": ["Copy {unit}, back in service.", "10-4 {unit}, showing you available."],
    "stop_start": ["Copy your stop, {unit}.", "10-4 {unit}, showing you on a stop."],
    "stop_citation": ["Copy {unit}, showing you clear.", "10-4 {unit}, back in service."],
    "stop_warning": ["Copy {unit}, showing you clear."],
    "stop_arrest": ["Copy {unit}, one in custody."],
    "crash_run": ["Copy {unit}, use caution.", "10-4 {unit}, showing you en route."],
    "crash_scene": ["Copy {unit}, on scene."],
    "crash_clear": ["Copy {unit}, back in service."],
    "stop_flee": ["Copy {unit}. All units, vehicle fleeing from a traffic stop.", "10-4 {unit}. All units, pursuit in progress."],
    "radar": ["10-4 {unit}, showing you on radar.", "Copy {unit}, traffic enforcement."],
    "shots_fired": ["All units, shots fired, officer needs assistance."],
    "pursuit_join": ["Copy {unit}, in pursuit.", "10-4 {unit}, keep us advised."],
    "pursuit_stopped": ["Copy {unit}, use caution."],
    "pursuit_arrest": ["Copy {unit}, one in custody.", "10-4 {unit}, good work."],
    "pursuit_evade": ["Copy {unit}, pursuit terminated."],
}
REASONS = {"speeding": "speeding", "swerving": "swerving", "reckless": "reckless driving", "lights": "no headlights",
           "stolen": "reported stolen", "warrant": "wanted driver", "registration": "expired registration"}


def unit_exchange(data):
    """Prewritten radio lines as (speaker, text) pairs."""
    unit = str(data.get("unit", "Unit"))
    speed = float(data.get("speed") or 0)
    speed_text = f"{round(speed * 2.237)} miles an hour" if data.get("units") == "imperial" else f"{round(speed * 3.6)} kilometers an hour"
    values = {"unit": unit, "vehicle": data.get("vehicle") or "vehicle", "direction": data.get("direction") or "north",
              "speed": speed_text, "reason": REASONS.get(data.get("reason"), "wanted")}
    place = f" on {data['street']}" if data.get("street") else ""
    reason = REASONS.get(data.get("reason"))
    if data.get("line") == "status":
        if data.get("activity"):
            answer = f"{unit}, {data['activity']}{place}."
        elif speed > 2:
            answer = f"{unit}, on patrol, {values['direction']}bound{place}."
        else:
            answer = f"{unit}, on patrol, stopped{place}."
        return [("dispatch", f"{unit}, status check."), (unit, answer), ("dispatch", f"Copy {unit}.")]
    if data.get("line") == "lookout":
        plate = f", plate {data['plate']}" if data.get("plate") else ""
        return [(unit, f"{unit}, be on the lookout, {values['vehicle']}{plate}, {reason}, {values['direction']}bound{place}."),
                ("dispatch", f"Copy {unit}. All units, be on the lookout for that {values['vehicle']}.")]
    lines = UNIT_LINES.get(data.get("line"))
    if not lines:
        return []
    text = random.choice(lines).format(**values)
    if data.get("street") and data["line"] in ("stop_start", "radar", "crash_run", "pursuit_join", "pursuit_update", "pursuit_stopped"):
        text = f"{text[:-1]}, on {data['street']}."
    if reason and data["line"] == "stop_start":
        text = f"{text[:-1]}, {reason}."
    exchange = [(unit, text)]
    answers = DISPATCH_ANSWERS.get(data["line"])
    if answers:
        exchange.append(("dispatch", random.choice(answers).format(**values)))
    return exchange


class Reply(BaseModel):
    heard: str
    speaker: str = "dispatch"
    reply: str
    action: Literal["none", "set_available", "set_busy", "set_off_duty", "request_call",
                    "close_call", "request_backup", "release_backup", "navigate"]


def radio_effect(path):
    """Make a mono 16-bit voice recording sound like a radio."""
    with wave.open(str(path), "rb") as f:
        rate = f.getframerate()
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16) / 32768
    if not len(samples):
        return
    spectrum = np.fft.rfft(samples)
    hertz = np.fft.rfftfreq(len(samples), 1 / rate)
    spectrum[(hertz < RADIO_BAND[0]) | (hertz > RADIO_BAND[1])] = 0
    samples = np.tanh(np.fft.irfft(spectrum, len(samples)) * RADIO_DRIVE) * 0.8
    samples = np.concatenate([np.zeros(int(rate * 0.15)), samples])
    with wave.open(str(path), "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(rate)
        f.writeframes((samples * 32767).astype(np.int16).tobytes())


class SoundDevicePlayback:
    """Plays a 16-bit wav file where PipeWire's tools are missing, such as on Windows."""
    def __init__(self, path, volume):
        with wave.open(str(path), "rb") as f:
            rate, channels = f.getframerate(), f.getnchannels()
            samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).reshape(-1, channels)
        self.samples = (samples * volume).astype(np.int16)
        self.position = 0
        self.done = threading.Event()
        self.stream = sounddevice.OutputStream(samplerate=rate, channels=channels, dtype="int16",
                                               callback=self.fill, finished_callback=self.done.set)
        self.stream.start()

    def fill(self, out, frames, *_):
        chunk = self.samples[self.position:self.position + frames]
        self.position += frames
        out[:len(chunk)] = chunk
        out[len(chunk):] = 0
        if len(chunk) < frames:
            raise sounddevice.CallbackStop

    def wait(self):
        self.done.wait()
        self.stream.close()

    def terminate(self):
        self.position = len(self.samples)  # the next fill ends the stream


def play(path, volume=1.0):
    if PIPEWIRE:
        return subprocess.Popen(["pw-play", "--volume", str(volume), path])
    return SoundDevicePlayback(path, volume)


class Dispatcher:
    def __init__(self):
        self.voices = {}
        self.unit_voices = {}
        self.playback = None
        self.hold = lambda: False  # true while the officer is transmitting
        self.voice(DISPATCH_VOICE)
        self.history = []
        self.client = None
        self.last_ping = None

    def game_closed(self):
        return self.last_ping is not None and time.monotonic() - self.last_ping > GAME_TIMEOUT

    def connect(self):
        key = os.environ.get("GEMINI_API_KEY")
        if not key:
            raise SystemExit("No Gemini key. Put GEMINI_API_KEY=your_key in helper/config.env")
        self.client = genai.Client(api_key=key, http_options=types.HttpOptions(timeout=20000))

    def ask(self, state, text=None, audio=None, is_event=False):
        label = "GAME EVENT" if is_event else "OFFICER"
        parts = [types.Part.from_text(text=f"GAME STATE:\n{describe_state(state)}\n\n{label}: {text or '(recording)'}")]
        if audio:
            parts.append(types.Part.from_bytes(data=audio, mime_type="audio/wav"))
        response = self.client.models.generate_content(
            model=MODEL,
            contents=self.history + [types.Content(role="user", parts=parts)],
            config=types.GenerateContentConfig(
                system_instruction=SYSTEM,
                response_mime_type="application/json",
                response_schema=Reply,
                thinking_config=types.ThinkingConfig(thinking_level="minimal")))
        try:
            reply = Reply.model_validate_json(response.text or "")
        except ValidationError:
            return Reply(heard=text or "(unclear)", reply="Unable to copy, say again.", action="none")
        if text:
            reply.heard = text
        if not reply.heard.strip():
            return None
        if is_event:
            reply.action = "none"
        units = state.get("policeUnits")
        callsigns = [u.get("callsign") for u in units] if isinstance(units, list) else []
        if reply.speaker not in callsigns:
            reply.speaker = "dispatch"
        # old game state and audio are left out of the history so the model only sees current facts
        self.history += [types.Content(role="user", parts=[types.Part.from_text(text=f"{label}: {reply.heard}")]),
                         types.Content(role="model", parts=[types.Part.from_text(text=reply.model_dump_json())])]
        self.history = self.history[-HISTORY_MESSAGES:]
        return reply

    def voice(self, name):
        if name not in self.voices:
            self.voices[name] = PiperVoice.load(VOICES / f"{name}.onnx")
        return self.voices[name]

    def voice_for(self, speaker):
        if speaker == "dispatch":
            return self.voice(DISPATCH_VOICE)
        if speaker not in self.unit_voices:
            self.unit_voices[speaker] = UNIT_VOICES[len(self.unit_voices) % len(UNIT_VOICES)]
        return self.voice(self.unit_voices[speaker])

    def synthesize(self, text, path, speaker="dispatch"):
        with wave.open(str(path), "wb") as f:
            self.voice_for(speaker).synthesize_wav(text, f)
        radio_effect(path)

    def speak(self, text, speaker="dispatch"):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "reply.wav"
            self.synthesize(text, path, speaker)
            while self.hold():
                time.sleep(0.1)
            if self.game_closed():
                return
            self.playback = play(path)
            self.playback.wait()
            self.playback = None

    def interrupt(self):
        playback = self.playback
        if playback:
            playback.terminate()


class PipeWireRecorder:
    def __init__(self):
        self.proc = self.path = None

    def start(self):
        self.discard()
        fd, name = tempfile.mkstemp(suffix=".wav", prefix="dispatch-")
        os.close(fd)
        self.path = Path(name)
        cmd = ["timeout", "--signal=INT", "--kill-after=2", str(MAX_RECORD_SECONDS),
               "pw-record", "--rate", "16000", "--channels", "1", "--format", "s16"]
        if os.environ.get("DISPATCH_MIC"):
            cmd += ["--target", os.environ["DISPATCH_MIC"]]
        self.proc = subprocess.Popen(cmd + [name])

    def active(self):
        proc = self.proc
        return proc is not None and proc.poll() is None

    def stop(self):
        if not self.proc:
            return None
        self.proc.send_signal(signal.SIGINT)  # timeout forwards this to pw-record, which finalizes the file
        try:
            self.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        path, self.proc, self.path = self.path, None, None
        return path

    def discard(self):
        path = self.stop()
        if path:
            path.unlink(missing_ok=True)


class SoundDeviceRecorder:
    RATE = 16000

    def __init__(self):
        self.stream = None
        self.started = 0

    def start(self):
        self.discard()
        self.chunks = []
        self.started = time.monotonic()
        mic = os.environ.get("DISPATCH_MIC")
        stream = sounddevice.InputStream(samplerate=self.RATE, channels=1, dtype="int16", callback=self.collect,
                                         device=int(mic) if mic and mic.isdigit() else mic or None)
        stream.start()
        self.stream = stream

    def collect(self, data, *_):
        if time.monotonic() - self.started < MAX_RECORD_SECONDS:
            self.chunks.append(data.copy())

    def active(self):
        return self.stream is not None and time.monotonic() - self.started < MAX_RECORD_SECONDS

    def stop(self):
        if not self.stream:
            return None
        self.stream.close()
        self.stream = None
        fd, name = tempfile.mkstemp(suffix=".wav", prefix="dispatch-")
        os.close(fd)
        with wave.open(name, "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(self.RATE)
            f.writeframes(b"".join(chunk.tobytes() for chunk in self.chunks))
        return Path(name)

    def discard(self):
        path = self.stop()
        if path:
            path.unlink(missing_ok=True)


def beep(name):
    threading.Thread(target=play(SOUNDS / f"{name}.wav", SOUND_VOLUME).wait, daemon=True).start()


def describe_error(error):
    if isinstance(error, errors.APIError):
        if error.code == 429:
            return "Dispatch: Gemini free limit reached, try again later"
        if error.code in (400, 401, 403):
            return "Dispatch: Gemini rejected the request, check your API key"
        return f"Dispatch: Gemini error {error.code}"
    if isinstance(error, httpx.HTTPError):
        return "Dispatch: cannot reach Gemini"
    return "Dispatch: error, see the helper's terminal"


def worker(dispatcher, jobs, send):
    while True:
        kind, data, state, addr = jobs.get()
        try:
            if dispatcher.game_closed():
                if kind == "audio":
                    data.unlink(missing_ok=True)
                continue
            if kind == "radio":
                if time.monotonic() - state > RADIO_MAX_AGE:
                    continue
                for speaker, text in unit_exchange(data):
                    if dispatcher.game_closed():
                        break
                    name = "Dispatch" if speaker == "dispatch" else speaker
                    print(f"{name}: {text}", flush=True)
                    send(addr, text=f"{name}: {text}")
                    dispatcher.speak(spoken(text, {"activeCall": {"plate": data.get("plate")}}), speaker)
                continue
            if kind == "audio":
                try:
                    audio = data.read_bytes()
                finally:
                    data.unlink(missing_ok=True)
                if len(audio) < MIN_AUDIO_BYTES:
                    continue
                reply = dispatcher.ask(state, audio=audio)
                if not reply:
                    send(addr, text="Dispatch: no speech heard")
                    continue
            else:
                reply = dispatcher.ask(state, text=data, is_event=True)
            print(f"{kind}: {reply.heard}", flush=True)
            name = "Dispatch" if reply.speaker == "dispatch" else reply.speaker
            print(f"{name}: {reply.reply} [{reply.action}]", flush=True)
            send(addr, text=f"{name}: {reply.reply}", action=reply.action)
            dispatcher.speak(spoken(reply.reply, state), reply.speaker)
        except Exception as error:  # keep the radio alive whatever one message does
            print(f"error: {type(error).__name__}: {error}", flush=True)
            send(addr, text=describe_error(error))


def watch_game(dispatcher):
    """Cut off the radio when the game closes."""
    while True:
        time.sleep(0.5)
        if dispatcher.game_closed():
            dispatcher.interrupt()


def serve(dispatcher):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(ADDRESS)
    sock.settimeout(1)  # lets Ctrl+C through on Windows
    jobs = queue.Queue()

    def send(addr, **data):
        sock.sendto(json.dumps(data).encode(), addr)

    recorder = PipeWireRecorder() if PIPEWIRE else SoundDeviceRecorder()
    dispatcher.hold = recorder.active
    threading.Thread(target=watch_game, args=(dispatcher,), daemon=True).start()
    threading.Thread(target=worker, args=(dispatcher, jobs, send), daemon=True).start()
    print("Dispatch is on the air. Hold your radio key in BeamNG to talk. Ctrl+C to quit.", flush=True)
    try:
        while True:
            try:
                packet, addr = sock.recvfrom(65535)
            except (TimeoutError, ConnectionResetError):  # Windows reports a reset after the game closes
                continue
            try:
                data = json.loads(packet)
                kind = data.get("type")
                if kind == "ping":
                    dispatcher.last_ping = time.monotonic()
                elif kind == "ptt_down":
                    dispatcher.interrupt()
                    recorder.start()
                    beep("talk")
                elif kind == "ptt_up":
                    path = recorder.stop()
                    if path:
                        beep("done")
                        jobs.put(("audio", path, data.get("state", {}), addr))
                elif kind == "sound":
                    if data.get("name") in ("gunshot", "reload"):
                        beep(data["name"])
                elif kind == "radio":
                    jobs.put(("radio", data, time.monotonic(), addr))
                elif kind == "event":
                    jobs.put(("event", str(data.get("text", "")), data.get("state", {}), addr))
            except Exception as error:  # such as a malformed packet or a missing microphone
                print(f"error: {error}", flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        recorder.discard()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--say", metavar="TEXT", help="speak TEXT in the dispatcher voice and exit")
    parser.add_argument("--ask", metavar="TEXT", help="send TEXT to dispatch without the game and exit")
    args = parser.parse_args()
    dispatcher = Dispatcher()
    if args.say:
        dispatcher.speak(args.say)
        return
    dispatcher.connect()
    if args.ask:
        reply = dispatcher.ask({"officerStatus": "off duty", "backupAvailable": False}, text=args.ask)
        print(reply)
        dispatcher.speak(reply.reply)
    else:
        serve(dispatcher)


if __name__ == "__main__":
    main()
