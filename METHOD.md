# Method

streamlab tests Wolf game-streaming hosts end to end with a Moonlight client
on a second host. We want to find regressions and measure settings before
anyone plays on them.

## Rig

Two Linux hosts with the same CPU on the same network segment. One has an
AMD discrete GPU, the other NVIDIA. Each runs Wolf and has an HDMI
dummy plug on its discrete GPU. The plug gives the client a real connector
to scan out to, so either host can act as a headless Moonlight client for
the other, using the image in `client/`. Swapping roles gives the vendor
A/B with everything else constant.

Hosts are arguments to `bin/streamlab`. Nothing in the repo names one.

## Guard and revert rules

- Never touch a host with a live session. `streamlab guard` asks each
  host's idle gate before every mutating step and again after every run. Any
  non-zero answer stops the run.
- A variant is runtime-only: it changes a setting for one
  test and removes itself afterwards, including when the controlling
  process dies. Nothing persists across a reboot.
- A winning variant reaches a host only through the normal configuration
  review. The rig never promotes anything.
- Close a game cleanly before its lobby stops. Killing it with the lobby
  leaves a cloud-save session pending, and the next launch on another host
  stalls on it. `streamlab game stop` refuses to stop a lobby unless it is
  given the game's executable to close first (or `--force`).

## What is measured

Each run produces one TSV row from the "Global video stats" block that
moonlight-qt prints at teardown: incoming, decoded and rendered frame rates,
host processing latency, network and jitter drops, round-trip time, and
average decode, queue and render time. The row also records which decoder and
renderer the client chose, and the server's average GPU load, sampled once a
second. The GPU sampled is the one behind Wolf's render node (`WOLF_RENDER_NODE`
from the `wolf` container, resolved to its PCI address, written to the row's
`gpu_pci`), never the first card in sysfs. If the node does not resolve to a
GPU with `gpu_busy_percent` (NVIDIA hosts sample through `nvidia-smi` and leave
`gpu_pci` empty), `gpu_busy` and `gpu_pci` stay empty and the driver prints a
note. A field the client did not print stays empty. `failed=` lists the decoders
that did not initialize before the one in `impl=` was chosen: on an NVIDIA client
`failed=VAAPI,VDPAU` is expected, and `impl=vulkan` or `impl=hevc_cuvid` is hardware
decode.

## What is not measured

Decode happens on the client host's GPU, not on a television or a phone, so
absolute numbers are a proxy. We trust the difference between two variants
on the same rig, not the number itself. We keep one human calibration point:
when a variant wins, we play the same configuration on a real client for a
few minutes and read its overlay once. If that disagrees with the rig, we
distrust the rig on that axis.

Input-to-photon latency and image quality are out of scope.

## Test order

1. Harness proof. Stream Wolf's built-in "Test ball" app for 30 seconds and
   get a row with real values. Repeat at 30 fps as a negative control: the
   frame-rate fields must halve, or the harness measures nothing. A 5 Mbps
   run is not a control here, since a test pattern streams cleanly at that
   rate and nothing moves.
2. Nightly-pull smoke. After pulling new images on a host, run the smoke
   stream. If it fails, roll the pull back before anything else.
3. Baseline matrix. Codec, resolution and frame rate on each vendor, three
   runs per cell, committed under `results/`. Codecs are the ones the
   server's GStreamer registers a hardware encoder for; a software-only
   codec is not a cell.
4. Setting A/B. One host setting per variant against the baseline, three runs
   each.
5. Image A/B. Two images of the same component, same settings, same cells.

Steps 4 and 5 compare against a same-day baseline on the same
hosts.

## Tier 1: per-game compatibility

We want to know whether a game starts with no one at the controls, per game
and per vendor. `streamlab game run` holds a Wolf UI stream, starts a lobby
for the Steam profile, launches the game with `steam://rungameid` and
samples it every `--interval` seconds. It appends one row to
`results/game.tsv` and saves a screenshot under `results/logs/`:

- `focused`: whether the game's app id is gamescope's focused app at the
  last sample. The screenshot shows what was on screen then.
- `forced`: whether `--baselayer` had to bring the game to the front. With
  that flag, if Big Picture keeps focus while the game's window exists, the
  probe sets `GAMESCOPECTRL_BASELAYER_APPID` to the game's app id. A
  `forced=yes` row is a finding: the game did not take focus on its own.
- `gpu_max`: the highest GPU utilisation sampled. A low figure means the
  window is mapped but the game is not rendering.
- `ttff_s`: seconds from launch until the game first has focus, including
  the first-launch shader build. It is a multiple of `--interval`.

`streamlab game diag` launches a game and dumps why it has no focusable
window.

## Tier 2: HDR

HDR is a later track; the first goal is a stream that works without problems.
Three things must line up: a server path that encodes HDR, a client that sets
the connector's colorspace and metadata, and a display or plug whose EDID
advertises HDR.

The dummy plug on both hosts advertises it. The EDID EOTF support mask reads
`0b1101` (SDR, PQ, HLG) and the colorimetry block lists BT.2020 RGB and YCC,
identical on both plugs (n=2). Whether the client's eglfs renderer drives
HDR_OUTPUT_METADATA through the plug and driver is unmeasured.

`streamlab hdr-verify` tests the server and stream without a display. It runs
`hdr-dump`, a headless client in the client image built on the
moonlight-common-c that moonlight-qt pins. The client requests HEVC with
HDR, writes the received video as raw Annex-B HEVC, and logs what the server
offered and signalled. `ffprobe` then reads the dump. The verb grades four
criteria and prints a verdict line plus one row per criterion with the
observed value:

1. Negotiation: `serverinfo` offers HEVC Main10 (`ServerCodecModeSupport` has
   `0x200`) and the client negotiated format `0x0200`.
2. Stream: `ffprobe -show_streams` reads profile Main 10, `yuv420p10le`,
   `smpte2084`, `bt2020` primaries and `bt2020nc` matrix.
3. In-band metadata: `ffprobe -show_frames` on the tap shows mastering display
   and content light level side data, from the encoder's SEI. moonlight-common-c
   drops prepended SEI NALs, so the dump never has them; `common-c-sei-tap.patch`
   (applied by `client/hdr-dump/build.sh`) hands them to `hdr-dump --tap`, which
   writes them ahead of each frame. This checks the encoder, not a real client:
   Moonlight clients take HDR metadata from control message 0x010e, which is
   criterion 4.
4. Out-of-band metadata: the control stream carried 0x010e with enable set and
   non-zero metadata. This channel is independent of 3.

The server's ANNOUNCE (`dynamicRangeMode=1`) is in Wolf's log, not the
client's, so the verb does not read it.

The negative control, `--expect-sdr`, asks for an SDR stream and grades one
criterion: Main, 8-bit, BT.709. A run against a server with no HDR path
requested with `--hdr` fails criterion 1, so the assertions are shown able to
fail. `tests/test-hdr.sh` runs the grading on generated HEVC samples, one
HDR10 and one SDR, and flips each expected value in a copy of the driver to
check the matching row goes red.

The dump client does not verify the server certificate; pairing already
established trust, and the run is on a lab network.

## Input simulation

`input-sim/` drives virtual pads in a live Wolf session with no person at the controls and
reads them back where an app would. `pad.py` runs on the Wolf host (socket `WOLF_SOCKET`,
default `/run/wolf/wolf.sock`; `--session SID` when several sessions are live). `probe.py`
runs inside the app container and prints one timestamped line per observed change.
`input-sim/example-gyro.sh` is the shortest round trip.

A pad is created by POSTing Moonlight input packets, hex-encoded, to
`/api/v1/sessions/input`: a CONTROLLER_ARRIVAL with the pad type and a capability byte,
then a MULTI_CONTROLLER whose slot bit is set. Wolf creates the uhid device and its
evdev, joydev and hidraw nodes. What is injected:

- arrival, rearrival and unplug, and the host nodes each one leaves behind;
- buttons, by MULTI_CONTROLLER flags;
- motion, gyro and accel, by CONTROLLER_MOTION in deg/s and m/s^2;
- touch, by CONTROLLER_TOUCH on the pad's touchpad and TOUCH on the session's touch screen.

Read back, per consumer: the hidraw input report bytes, the evdev nodes (buttons, motion
sensors, touchpad slots by `EVIOCGMTSLOTS`), SDL2 (joystick enumeration, GUID and driver,
mapping lookups, sensor data), and libudev enumeration and monitor as an app that starts
before or after the plug sees it. Output reports go the other way: `probe.py out` writes
rumble, lightbar and adaptive-trigger reports to the hidraw node, and the effect is observed
as the callback Wolf fires for each, with timestamps compared against the write.

Not shown: the bytes a Moonlight client puts on the wire, which are reproduced from the
protocol rather than captured; a real pad's calibration, noise and feel; and real games,
which may read a pad differently from these probes.

