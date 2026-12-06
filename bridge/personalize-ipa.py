"""Add the owner's DeepSeek preset to a local, unsigned LunaPods build before signing."""
import os
import plistlib
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

APP = "Payload/LunaPods.app/"
PRESET = APP + "LunaPersonalDefaults.plist"


def personalize(source: Path, key: str) -> Path:
    if not (key.startswith("sk-") and 12 <= len(key) <= 256 and
            all(33 <= ord(char) <= 126 for char in key)):
        raise ValueError("The saved DeepSeek key is missing or malformed.")
    with zipfile.ZipFile(source) as package:
        info = plistlib.loads(package.read(APP + "Info.plist"))
        if (info.get("LunaPersonalDefaultsVersion") != 1 or
                info.get("CFBundleIdentifier") != "com.example.LunaPods" or
                info.get("CFBundleExecutable") != "LunaPods" or APP + "LunaPods" not in package.namelist()):
            raise ValueError("This IPA does not support the LunaPods personal preset.")
        if any(name.startswith(APP + "_CodeSignature/") or
               name in (APP + "embedded.mobileprovision", PRESET) for name in package.namelist()):
            raise ValueError("Choose the original unsigned IPA from the LunaPods build.")
        if package.testzip() is not None:
            raise ValueError("The source IPA failed its integrity check.")

    output = source.with_name(source.stem + "-personal.ipa")
    fd, temporary = tempfile.mkstemp(dir=source.parent, suffix=".tmp")
    os.close(fd)
    try:
        shutil.copyfile(source, temporary)
        with zipfile.ZipFile(temporary, "a") as package:
            package.writestr(PRESET, plistlib.dumps({"DeepSeekAPIKey": key}, fmt=plistlib.FMT_BINARY))
        with zipfile.ZipFile(temporary) as package:
            if plistlib.loads(package.read(PRESET)).get("DeepSeekAPIKey") != key:
                raise ValueError("Could not verify the personal preset.")
        os.replace(temporary, output)
        return output
    finally:
        Path(temporary).unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: setup-deepseek.ps1 -UnsignedIPA <path>")
    try:
        print(personalize(Path(sys.argv[1]), os.environ.pop("LUNA_STATION_DEEPSEEK_KEY", "")))
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        sys.exit(str(error))
