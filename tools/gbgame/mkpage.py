"""Build the web demo: page.html with the WasmBoy core and the gzipped game ROM embedded.
usage: mkpage.py WASMBOY_CORE_JS ROM OUT.html
  WASMBOY_CORE_JS: dist/core/getWasmBoyWasmCore.umd.js from the wasmboy 0.7.1 npm package
                   (npm pack wasmboy@0.7.1); its wasm binary is embedded unmodified."""
import base64
import gzip
import os
import re
import sys

core = open(sys.argv[1]).read()
wasm = re.search(r"data:application/wasm;base64,([A-Za-z0-9+/=]+)", core).group(1)
rom = base64.b64encode(gzip.compress(open(sys.argv[2], "rb").read(), 9, mtime=0)).decode()
page = open(os.path.join(os.path.dirname(__file__), "page.html")).read()
page = page.replace("__WASM_B64__", wasm).replace("__ROM_GZ_B64__", rom)
open(sys.argv[3], "w").write(page)
print(f"{sys.argv[3]}: {len(page)} bytes")
