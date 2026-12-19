"""`build_capability_host.sh` prints one thing on stdout: the product path.

install.sh and dev_host.sh capture that output, and SwiftPM prints its
progress on stdout too. A stand-in `swift` makes that noise here, so the
contract is checked without compiling the host; CI's native and surface
jobs run the real build.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD_SCRIPT = ROOT / "scripts" / "build_capability_host.sh"


def test_build_script_stdout_is_only_the_product_path(tmp_path):
    products = tmp_path / "products"
    products.mkdir()
    product = products / "PhotoCTLCapabilityHost"
    product.write_text("#!/bin/sh\n")
    product.chmod(0o755)
    swift = tmp_path / "bin" / "swift"
    swift.parent.mkdir()
    swift.write_text(
        "#!/bin/sh\n"
        'case "$*" in\n'
        f'  *--show-bin-path*) echo "warning: a stray status line"; echo "{products}" ;;\n'
        '  *) echo "Compiling PhotoCTLCore" ;;\n'
        "esac\n"
    )
    swift.chmod(0o755)
    env = dict(os.environ, PATH=f"{swift.parent}:/usr/bin:/bin")
    result = subprocess.run(
        ["bash", str(BUILD_SCRIPT), "release"],
        capture_output=True,
        text=True,
        env=env,
        timeout=30,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == f"{product}\n"
    assert "Compiling PhotoCTLCore" in result.stderr
