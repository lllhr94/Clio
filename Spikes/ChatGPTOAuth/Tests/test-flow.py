"""Compile the actual page controller and session model with deterministic platform adapters."""
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / "Sources/Spike.swift").read_text()
controller = source.split("import SafariServices\n", 1)[1].split("struct OAuthSafariPage:", 1)[0]
security = (root / "Sources/Security.swift").read_text()
credentials = "struct OAuthCredentials:" + security.split("struct OAuthCredentials:", 1)[1].split("enum OAuthKeyStore", 1)[0]
with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory)
    fixture = path / "Flow.swift"
    fixture.write_text((root / "Tests/Flow.swift.fixture").read_text() + credentials + controller)
    binary = path / "flow"
    subprocess.run(["swiftc", "-D", "CLIO_OAUTH_STANDALONE", root / "Sources/Contract.swift",
                    fixture, "-o", binary], check=True)
    subprocess.run([binary], check=True)
