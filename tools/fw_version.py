# PlatformIO pre-script: FW_BUILD = commit time of the last firmware change (BLE_PROTOCOL 1.39, CAPS:fw:<n>).
# CI writes the same number next to the firmware it puts in the app, so the app knows which one is newer.
Import("env")  # noqa: F821
import subprocess

try:
    build = subprocess.check_output(
        ["git", "log", "-1", "--format=%ct", "--", "src", "tools/fw_version.py",
         "SpotifyDisplay.swiftpm/Sources/TransitionsCore"],
        cwd=env["PROJECT_DIR"]).decode().strip()  # noqa: F821
except Exception:
    build = ""
env.Append(CPPDEFINES=[("FW_BUILD", build or "0")])  # noqa: F821
