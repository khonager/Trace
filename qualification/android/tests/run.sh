set -eu
browser=0
python3 qualification/check.py || browser=$?
echo "Browser qualification exit: $browser"
adb shell am force-stop chat.trace.client
bash qualification/android/tests/emulator.sh
exit "$browser"
