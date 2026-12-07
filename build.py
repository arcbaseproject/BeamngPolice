"""Build the downloads in dist/. Players get the new mod the next time they use the launcher after a push."""
import hashlib
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
HELPER_FILES = ["dispatch.py", "requirements.txt", "config.example.env", "install.sh", "start.sh",
                "install.bat", "start.bat", "sounds/*.wav"]  # listed so a key in config.env is never packed


def add(z, path, name):
    info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))  # fixed, so unchanged files build an identical zip
    info.external_attr = (0o755 if path.suffix == ".sh" else 0o644) << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    z.writestr(info, path.read_bytes())


def build(name, folder, patterns, prefix=""):
    with zipfile.ZipFile(ROOT / "dist" / name, "w", zipfile.ZIP_DEFLATED) as z:
        for pattern in patterns:
            for path in sorted(folder.glob(pattern)):
                if path.is_file():
                    add(z, path, prefix + path.relative_to(folder).as_posix())
        add(z, ROOT / "LICENSE", prefix + "LICENSE")


(ROOT / "dist").mkdir(exist_ok=True)
build("police_sim.zip", ROOT / "mod", ["lua/**/*", "scripts/**/*"])
build("police_sim_helper.zip", ROOT / "helper", HELPER_FILES, "police_sim_helper/")
digest = hashlib.sha256((ROOT / "dist/police_sim.zip").read_bytes()).hexdigest()
(ROOT / "dist/police_sim.zip.sha256").write_bytes(f"{digest}\n".encode())
