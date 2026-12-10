"""Run the demo ROM in PyBoy: screenshot every view and report the raster timings.
usage: demo_run.py demo.gbc NVIEWS OUTDIR"""
import os
import sys

from pyboy import PyBoy

rom, nviews, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
os.makedirs(out, exist_ok=True)
pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
shots, last = [], None
for f in range(150 + nviews * 46):
    pb.tick()
    lcdc = pb.memory[0xFF40]
    if last is not None and (lcdc & 8) != (last & 8):
        shots.append(f)
    last = lcdc
    if shots and f == shots[-1] + 5 and len(shots) <= nviews:
        pb.screen.image.convert("RGB").save(os.path.join(out, f"gb_view{len(shots) - 1}.png"))
ticks = [pb.memory[0xC0A0 + i] for i in range(nviews)]
print("flips at frames", shots[:nviews])
print("raster ticks", ticks)
print("raster M-cycles", [t * 256 for t in ticks])
pb.stop(save=False)
