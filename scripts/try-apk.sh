#!/usr/bin/env bash
# Starts the APK on an emulated phone and fails if it crashes. Leaves screenshot.png. Usage: try-apk.sh FILE
set -euo pipefail
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules; sudo udevadm trigger --name-match=kvm
S=$ANDROID_HOME I='system-images;android-35;google_apis;x86_64'
{ yes || true; } 2>/dev/null | "$S/cmdline-tools/latest/bin/sdkmanager" --install "$I" emulator platform-tools >/dev/null
echo no | "$S/cmdline-tools/latest/bin/avdmanager" create avd -n phone -k "$I" -d pixel_6 >/dev/null
"$S/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect >/dev/null 2>&1 &
adb() { "$S/platform-tools/adb" "$@"; }
adb wait-for-device; until [[ $(adb shell getprop sys.boot_completed | tr -d '\r') == 1 ]]; do sleep 3; done
adb install "$1"; adb logcat -c
adb shell am start -W -n app.cartcrew/.MainActivity; sleep 40
adb exec-out screencap -p > screenshot.png
adb logcat -d | grep -E 'flutter|AndroidRuntime|FirebaseApp' | tail -40 || true
adb shell pidof app.cartcrew
