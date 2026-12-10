"""Run a ROM headless in PyBoy (CGB mode) for N frames; optionally save a screenshot.
usage: run.py rom.gbc frames [screenshot.png] [--peek ADDR ...]"""
import sys, os
os.environ.setdefault("PYSDL2_DLL_PATH", "")
from pyboy import PyBoy
args = sys.argv[1:]
peeks = []
if "--peek" in args:
    i = args.index("--peek"); peeks = [int(a, 16) for a in args[i + 1:]]; args = args[:i]
rom, frames = args[0], int(args[1])
pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
for _ in range(frames):
    pb.tick()
if len(args) > 2:
    pb.screen.image.convert("RGB").save(args[2])
for a in peeks:
    print(f"${a:04X} = ${pb.memory[a]:02X}")
pb.stop(save=False)
