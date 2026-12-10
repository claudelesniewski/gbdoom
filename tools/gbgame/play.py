"""Run the game ROM in PyBoy with a scripted input sequence; report frame rate, save shots.
usage: play.py ROM OUTDIR [script]   script: comma-separated BUTTONS:FRAMES, e.g. up:120,left:30"""
import os
import sys

from pyboy import PyBoy

rom, out = sys.argv[1], sys.argv[2]
script = sys.argv[3] if len(sys.argv) > 3 else "none:60,up:240,left:40,up:200,right:80,up:200,b+up:200"
os.makedirs(out, exist_ok=True)
pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
flips, last, f = [], None, 0
held = set()
for i, part in enumerate(script.split(",")):
    keys, n = part.split(":")
    want = set(k for k in keys.split("+") if k != "none")
    for k in held - want:
        pb.button_release(k)
    for k in want - held:
        pb.button_press(k)
    held = want
    for _ in range(int(n)):
        pb.tick()
        f += 1
        lcdc = pb.memory[0xFF40]
        if last is not None and (lcdc & 8) != (last & 8):
            flips.append(f)
        last = lcdc
    pb.screen.image.convert("RGB").save(os.path.join(out, f"shot{i:02d}_{part.replace(':', '_').replace('+', '_')}.png"))
px = pb.memory[0xB001] | pb.memory[0xB002] << 8         # wPosX, wPosY: the real position
py = pb.memory[0xB004] | pb.memory[0xB005] << 8
print(f"{f} LCD frames ({f / 59.73:.1f} s), {len(flips)} rendered frames: {len(flips) / f * 59.73:.2f} fps; "
      f"player ({px - 65536 if px > 32767 else px}, {py - 65536 if py > 32767 else py})")
gaps = [b - a for a, b in zip(flips, flips[1:])]
if gaps:
    print("LCD frames per rendered frame: min", min(gaps), "max", max(gaps), "mean", round(sum(gaps) / len(gaps), 2))
pb.stop(save=False)
