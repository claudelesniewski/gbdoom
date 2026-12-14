"""Run a game test with a check at each Combat entry: wActL (bank 4 $DD00, wActN of them)
holds exactly the things whose state is neither idle nor dead. Prints ACT MISMATCH on a
difference (the first few) and a count at the end.
usage: actcheck.py TEST.py ROM SYM [the test's other arguments]"""
import atexit
import os
import runpy
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import load_sym                # noqa: E402
import pyboy                             # noqa: E402
sym = load_sym(sys.argv[3])
BAD = [0, 0, 0]
class Checked(pyboy.PyBoy):
  def __init__(self, *a, **k):
    super().__init__(*a, **k)
    pb = self
    def chk(_):
        m = pb.memory
        svbk = m[0xFF70]; m[0xFF70] = 4
        th = bytes(m[0xD000:0xD800]); lst = bytes(m[0xDD00:0xDD80])
        m[0xFF70] = svbk
        n = m[0xB0CD]
        want = sorted(i for i in range(128) if th[16 * i + 13] not in (0, 3))
        BAD[1] += 1; BAD[2] = max(BAD[2], n)
        if want != sorted(lst[:n]):
            BAD[0] += 1
            if BAD[0] < 4: print("ACT MISMATCH", want, sorted(lst[:n]))
    self.hook_register(0, sym["Combat"] & 0xFFFF, chk, None)
pyboy.PyBoy = Checked
atexit.register(lambda: print("actcheck mismatches, passes, max:", BAD))
test = sys.argv.pop(1)
runpy.run_path(test, run_name="__main__")
