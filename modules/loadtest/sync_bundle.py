"""Install a single verified snapshot. Never execute the downloaded files as root."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path("/opt/aiops-loadtest")
TESTS = "smoke load stress spike recovery browse login plan user-flow".split()
REQUIRED = {
    "scripts/run.sh", "data/keywords.json", "data/users.example.json",
    *(f"k6/tests/{name}.js" for name in TESTS),
    *(f"k6/api/{name}.js" for name in ("auth", "client", "place", "plan")),
    *(f"k6/config/{name}.js" for name in ("accounts", "env", "workload")),
    *(f"k6/scenarios/{name}.js" for name in ("login", "plan", "search", "search-traffic")),
}


def unpack(archive, directory):
    remaining = REQUIRED.copy()
    size = 0
    with tarfile.open(archive, "r:gz") as bundle:
        for member in bundle:
            size += member.size
            if (member.name not in remaining or not member.isfile() or member.size <= 0
                    or size > 4 * 1024 * 1024):
                raise ValueError("Unexpected, duplicate, empty or oversized bundle entry")
            remaining.remove(member.name)
            path = directory / member.name
            path.parent.mkdir(parents=True, exist_ok=True)
            with bundle.extractfile(member) as source, path.open("xb") as dest:
                shutil.copyfileobj(source, dest)
    if remaining:
        raise ValueError(f"Incomplete bundle: {sorted(remaining)}")


def sync(bucket, owner, region, root=ROOT):
    releases = root / "releases"
    releases.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        stage = Path(tmp)
        archive = stage / "bundle.tar.gz"
        metadata = json.loads(subprocess.check_output([
            "aws", "s3api", "get-object", "--region", region, "--bucket", bucket,
            "--expected-bucket-owner", owner, "--key", "k6/current.tar.gz",
            "--checksum-mode", "ENABLED", "--output", "json", str(archive),
        ]))
        revision = metadata["Metadata"]["revision"]
        digest = hashlib.sha256(archive.read_bytes())
        if not re.fullmatch("[0-9a-f]{40}", revision) or (
            base64.b64encode(digest.digest()).decode() != metadata["ChecksumSHA256"]
        ):
            raise ValueError("Invalid revision or S3 checksum")

        release = releases / f"{revision}-{digest.hexdigest()}"
        current = root / "current"
        if current.resolve() == release and release.is_dir():
            return
        if not release.exists():
            content = stage / "content"
            unpack(archive, content)
            (content / "REVISION").write_text(revision + "\n")
            content.rename(release)
        # Do not remove old directories while k6 processes may still be using them.
        link = stage / "next"
        link.symlink_to(release, target_is_directory=True)
        os.replace(link, current)
        print(f"Activated k6 revision {revision}")


if __name__ == "__main__":
    sync(*sys.argv[1:])
