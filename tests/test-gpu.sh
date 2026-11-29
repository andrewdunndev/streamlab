#!/usr/bin/env bash
# GPU sampler resolution against a fake sysfs. usage: tests/test-gpu.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
bin=$here/../bin/streamlab
fail=0
check() { # name want got
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want '$2' got '$3'"; fail=1; fi
}

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
# opal shape: card0 is the iGPU, renderD128 the dGPU, /dev/wolf-gpu/render points at renderD128
mkdir -p "$t/sys/devices/pci/0000:0a:00.0" "$t/sys/devices/pci/0000:03:00.0" "$t/sys/class/drm/card0" \
  "$t/sys/class/drm/renderD128" "$t/sys/class/drm/renderD129" "$t/sys/bus/pci/devices" "$t/dev/dri" "$t/dev/wolf-gpu"
ln -s ../../../devices/pci/0000:0a:00.0 "$t/sys/class/drm/card0/device"
ln -s ../../../devices/pci/0000:03:00.0 "$t/sys/class/drm/renderD128/device"
ln -s ../../../devices/pci/0000:0a:00.0 "$t/sys/class/drm/renderD129/device"
touch "$t/dev/dri/renderD128" "$t/dev/dri/renderD129"
ln -s ../dri/renderD128 "$t/dev/wolf-gpu/render"
ln -s /nonexistent "$t/dev/wolf-gpu/dangling"

# the snippet the driver ships to the server
snip=$(awk "/^GPU_DEV_SH='/{p=1; sub(/^GPU_DEV_SH='/, \"\")} p{print} p&&/}'\$/{exit}" "$bin" | sed '$s/}'"'"'$/}/')
pci() { SYS=$t/sys sh -c "$snip"'
gpu_pci "$1"' sh "$1"; }

check via_symlink   0000:03:00.0 "$(pci "$t/dev/wolf-gpu/render")"
check direct_d129   0000:0a:00.0 "$(pci "$t/dev/dri/renderD129")"
check dangling      ''           "$(pci "$t/dev/wolf-gpu/dangling")"
check not_a_render  ''           "$(pci "$t/dev/dri/missing")"
exit "$fail"
