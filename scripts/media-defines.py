"""Prepare mobile client configuration without logging provider keys."""
import base64
import json
import os
import sys

platform = sys.argv[1]
if platform not in ("ANDROID", "IOS"):
    raise SystemExit("Expected ANDROID or IOS")

os.umask(0o077)
manual = os.getenv("TRACE_GIPHY_API_KEY", "").strip()
config = {}
if platform == "ANDROID":
    config["TRACE_GIPHY_API_KEY"] = manual
    config["TRACE_MEDIA_SEARCH_ENDPOINT"] = os.getenv("TRACE_MEDIA_SEARCH_ENDPOINT", "")

keys = {section: f"TRACE_GIPHY_{section}_{platform}_KEY" for section in ("SDK", "SUGGESTIONS")}
values = [os.getenv(name, "").strip() for name in keys.values()]
for section, name in keys.items():
    value = os.getenv(name, "").strip()
    if (not value or value == manual or values.count(value) != 1
            or os.getenv(section + "_REUSED") == "true"):
        print(f"{platform} GIPHY {section} disabled (missing or reused key)")
        continue
    config[name] = value
    print(f"{platform} GIPHY {section} configured")

# Flutter can include base64-encoded build settings in native error output.
if os.getenv("GITHUB_ACTIONS") == "true":
    for key, value in config.items():
        if value:
            print("::add-mask::" + base64.b64encode(f"{key}={value}".encode()).decode())
with open(".github-build-defines.json", "w", encoding="utf-8") as output:
    json.dump(config, output)
