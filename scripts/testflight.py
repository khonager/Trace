"""Read-only App Store Connect preflight and processing checks for Trace."""
import os
import sys
import time

import jwt
import requests


def fetch(path, **filters):
    now = int(time.time())
    token = jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600,
         "aud": "appstoreconnect-v1"},
        os.environ["ASC_PRIVATE_KEY"], algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"]},
    )
    response = requests.get(
        "https://api.appstoreconnect.apple.com/v1/" + path,
        headers={"Authorization": "Bearer " + token},
        params=filters, timeout=30,
    )
    response.raise_for_status()
    return response.json()["data"]


def audience(build):
    groups = fetch("betaGroups", **{"filter[builds]": build["id"], "limit": 200})
    if len(groups) >= 200 or any(not g["attributes"]["isInternalGroup"] for g in groups):
        sys.exit("Unexpected TestFlight group configuration.")
    return {g["id"] for g in groups}


def internal(build):
    path = "builds/" + build["id"] + "/buildBetaDetail"
    state = fetch(path)["attributes"]["internalBuildState"]
    count = len(audience(build))
    # This is public CI. Keep tester and group names private.
    print(f"Internal state {state}, linked internal groups {count}", flush=True)
    return state == "IN_BETA_TESTING" and count > 0


def main():
    apps = fetch("apps", **{"filter[bundleId]": "de.khonager.trace"})
    if len(apps) != 1:
        sys.exit("No unique accessible App Store Connect record for de.khonager.trace.")
    version = os.environ["BUILD_NAME"]
    filters = {"filter[app]": apps[0]["id"], "filter[preReleaseVersion.platform]": "IOS",
               "filter[preReleaseVersion.version]": version}
    previous, = fetch("builds", **filters, **{"filter[version]": "37.1"})
    target = audience(previous)
    if version != "0.1.0" or not target or previous["attributes"]["processingState"] != "VALID":
        sys.exit("Missing qualified prior internal distribution.")
    print("Confirmed previous 37.1 VALID and existing internal groups", len(target), flush=True)
    if sys.argv[1] == "check":
        builds = fetch("builds", **filters, sort="-uploadedDate", limit=200)
        for build in builds:
            attrs = build["attributes"]
            if attrs["expired"] or attrs["processingState"] not in ("VALID", "PROCESSING"):
                continue
            print(f"Existing Trace {version} ({attrs['version']}) {attrs['processingState']}")
            if attrs["processingState"] == "VALID" and int(attrs["version"].split(".")[0]) <= 37:
                continue
            if attrs["processingState"] == "VALID" and internal(build):
                print("An internal build is already available. Skipping upload.")
                return
            sys.exit("Review the current build in TestFlight before uploading another.")
        major = max([int(b["attributes"]["version"].split(".")[0]) for b in builds] + [0])
        number = max(38, major + 1, int(os.environ["GITHUB_RUN_NUMBER"]), int(os.environ["BASE"]))
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"number={number}.{os.environ['GITHUB_RUN_ATTEMPT']}", file=out)
        return

    number = os.environ["BUILD_NUMBER"]
    for _ in range(60):
        builds = fetch("builds", **filters, **{"filter[version]": number})
        if builds:
            build, = builds
            state = build["attributes"]["processingState"]
            print(f"Trace {version} ({number}) {state}", flush=True)
            if state == "VALID":
                if internal(build):
                    if audience(build) != target:
                        sys.exit("Review internal group assignment.")
                    print("Same internal group set confirmed.")
                    return
            if state in ("FAILED", "INVALID"):
                sys.exit("Apple could not process this build.")
        time.sleep(30)
    sys.exit("Apple has not confirmed processing within 30 minutes.")


if __name__ == "__main__":
    main()
