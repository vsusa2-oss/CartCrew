#!/usr/bin/env bash
# Starts the APK on an emulated phone and fails if it crashes. Leaves screenshot.png. Usage: try-apk.sh FILE
set -euo pipefail
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules; sudo udevadm trigger --name-match=kvm; sudo udevadm settle; sudo chmod 666 /dev/kvm
export ANDROID_AVD_HOME=$HOME/.android/avd; mkdir -p "$ANDROID_AVD_HOME" # where avdmanager writes and the emulator looks
S=$ANDROID_HOME I='system-images;android-35;google_apis;x86_64'
{ yes || true; } 2>/dev/null | "$S/cmdline-tools/latest/bin/sdkmanager" --install "$I" emulator platform-tools >/dev/null
echo no | "$S/cmdline-tools/latest/bin/avdmanager" create avd -n phone -k "$I" -d pixel_6 >/dev/null
"$S/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -no-metrics -gpu swiftshader_indirect >emulator.log 2>&1 &
E=$!
trap '[[ $? == 0 ]] || { df -h /; tail -40 emulator.log; }' EXIT
adb() { "$S/platform-tools/adb" "$@"; }
for ((i = 0; i < 100; i++)); do
  kill -0 $E || { echo 'The emulated phone stopped.'; exit 1; }
  [[ $(timeout 10 "$S/platform-tools/adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
  sleep 4
done
((i < 100)) || { echo 'The emulated phone never finished starting.'; exit 1; }
adb install "$1"; adb logcat -c
adb shell am start -W -n app.cartcrew/.MainActivity; sleep 40
adb exec-out screencap -p > screenshot.png
echo '--- screenshot, base64'; base64 -w 0 screenshot.png; echo # readable from the log alone
adb logcat -d | grep -E 'flutter|AndroidRuntime|FirebaseApp' | tail -40 || true
adb shell pidof app.cartcrew
