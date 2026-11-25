#!/usr/bin/env python3
"""Package the generated BitChord artwork into Apple's icon sizes."""
import json
import pathlib
import subprocess
import struct

root = pathlib.Path(__file__).resolve().parents[1]
assets = root / "Resources/Assets.xcassets"
appicon = assets / "AppIcon.appiconset"
iconset = root / ".build/BitChord.iconset"
appicon.mkdir(parents=True, exist_ok=True)
iconset.mkdir(parents=True, exist_ok=True)

def resize(source, destination, pixels):
    subprocess.run(["sips", "-z", str(pixels), str(pixels), str(source), "--out", str(destination)], check=True, stdout=subprocess.DEVNULL)

ios_source = root / "Resources/Brand/BitChord-Icon-Source.png"
mac_source = root / "Resources/Brand/BitChord-Icon-macOS-Source.png"
resize(ios_source, appicon / "AppIcon-iOS.png", 1024)
images = [{"filename": "AppIcon-iOS.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
for points in [16, 32, 128, 256, 512]:
    for scale in [1, 2]:
        suffix = "@2x" if scale == 2 else ""
        filename = f"icon_{points}x{points}{suffix}.png"
        resize(mac_source, iconset / filename, points * scale)
        (appicon / filename).write_bytes((iconset / filename).read_bytes())
        images.append({"filename": filename, "idiom": "mac", "size": f"{points}x{points}", "scale": f"{scale}x"})
info = {"author": "xcode", "version": 1}
(assets / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
(appicon / "Contents.json").write_text(json.dumps({"images": images, "info": info}, indent=2) + "\n")
# ICNS embeds PNG renditions without modifying the artwork. Writing its simple
# container also works in build sandboxes where iconutil's image service fails.
renditions = [
    (b"icp4", "icon_16x16.png"), (b"icp5", "icon_32x32.png"),
    (b"icp6", "icon_32x32@2x.png"), (b"ic07", "icon_128x128.png"),
    (b"ic08", "icon_256x256.png"), (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"), (b"ic11", "icon_16x16@2x.png"),
    (b"ic12", "icon_32x32@2x.png"), (b"ic13", "icon_128x128@2x.png"),
    (b"ic14", "icon_256x256@2x.png"),
]
chunks = []
for code, filename in renditions:
    data = (iconset / filename).read_bytes()
    chunks.append(code + struct.pack(">I", len(data) + 8) + data)
payload = b"".join(chunks)
(root / "Resources/BitChord.icns").write_bytes(b"icns" + struct.pack(">I", len(payload) + 8) + payload)
print("Prepared iOS asset catalog and macOS ICNS.")
