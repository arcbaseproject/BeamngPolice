"""Build dist/police_sim.zip (the BeamNG mod) and dist/police_sim_helper.zip (voice dispatch)."""
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
HELPER_FILES = ["dispatch.py", "requirements.txt", "config.example.env", "install.sh", "start.sh",
                "install.bat", "start.bat", "sounds/*.wav"]  # listed so a key in config.env is never packed


def build(name, folder, patterns, prefix=""):
    with zipfile.ZipFile(ROOT / "dist" / name, "w", zipfile.ZIP_DEFLATED) as z:
        for pattern in patterns:
            for path in sorted(folder.glob(pattern)):
                if path.is_file():
                    z.write(path, prefix + path.relative_to(folder).as_posix())
        z.write(ROOT / "LICENSE", prefix + "LICENSE")


(ROOT / "dist").mkdir(exist_ok=True)
build("police_sim.zip", ROOT / "mod", ["lua/**/*", "scripts/**/*"])
build("police_sim_helper.zip", ROOT / "helper", HELPER_FILES, "police_sim_helper/")
