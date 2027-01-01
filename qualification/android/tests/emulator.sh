set -euo pipefail
export CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0 TRACE_LAB_EMULATOR=1
export PATH="$RUNNER_TEMP/lab/bin:$PATH"
adb reverse tcp:18443 tcp:18443
trap 'adb shell rm -f /data/local/tmp/lab.xml; adb reverse --remove tcp:18443' EXIT
python qualification/android/tests/launch.py
