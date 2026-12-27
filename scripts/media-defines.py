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
    # Accept the new repository secrets as a pair. Preserve the Dart define
    # names used by the existing clients. Never read the old suggestion secret.
    primary = os.getenv("TRACE_GIPHY_ANDROID_MANUAL_API_KEY", "").strip()
    automatic = os.getenv("TRACE_GIPHY_ANDROID_AUTOMATIC_API_KEY", "").strip()
    sdk = os.getenv("TRACE_GIPHY_SDK_ANDROID_KEY", "").strip()
    checks = ("MANUAL_PRESENT", "AUTOMATIC_PRESENT", "PAIR_DISTINCT",
              "MANUAL_SEPARATE", "AUTOMATIC_SEPARATE")
    paired = (
        primary and automatic and primary != automatic
        and sdk not in (primary, automatic)
        and all(os.getenv(flag) == "true" for flag in checks)
    )
    if paired:
        manual = primary
    elif os.getenv("LEGACY_SEPARATE") == "false" or manual == sdk:
        manual = ""
    android_suggestions = automatic if paired else ""
    config["TRACE_GIPHY_API_KEY"] = manual
    config["TRACE_MEDIA_SEARCH_ENDPOINT"] = os.getenv("TRACE_MEDIA_SEARCH_ENDPOINT", "")

keys = {section: f"TRACE_GIPHY_{section}_{platform}_KEY" for section in ("SDK", "SUGGESTIONS")}
values = {
    keys["SDK"]: os.getenv(keys["SDK"], "").strip(),
    keys["SUGGESTIONS"]: (android_suggestions if platform == "ANDROID"
                          else os.getenv(keys["SUGGESTIONS"], "").strip()),
}
for section, name in keys.items():
    value = values[name]
    if (not value or value == manual or values[keys["SDK"]] == values[keys["SUGGESTIONS"]]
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
