#!/bin/sh
set -e
cd "$(dirname "$0")"
python3 -m venv venv
venv/bin/python -m pip install -r requirements.txt
mkdir -p voices
venv/bin/python -m piper_tts.download_voices --download-dir voices en_US-lessac-medium en_US-ryan-medium en_US-joe-medium en_US-amy-medium
[ -f config.env ] || (umask 077; cp config.example.env config.env)
echo "Done. Put your Gemini key in $(pwd)/config.env, then run ./start.sh"
