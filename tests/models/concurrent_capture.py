"""Exercise two public validator invocations against the same checkout."""

import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def rendezvous():
    directory = Path(os.environ["ROC_CAPTURE_TEST_RENDEZVOUS"])
    role = os.environ["ROC_CAPTURE_TEST_ROLE"]
    peer = "bad" if role == "good" else "good"
    # The validator gives the evaluator its input file as standard input.
    path = fcntl.fcntl(0, fcntl.F_GETPATH, bytes(1024))
    source = Path(os.fsdecode(path.rstrip(b"\0")))
    # One validator starts several checks at once.
    stamp = directory / f"{role}-{os.getpid()}.tmp"
    stamp.write_text(str(source), encoding="utf-8")
    stamp.rename(directory / role)
    deadline = time.monotonic() + 60
    while not (directory / peer).exists():
        if time.monotonic() > deadline:
            raise RuntimeError("The two validators never overlapped in the evaluator.")
        time.sleep(0.05)
    if source == Path((directory / peer).read_text(encoding="utf-8")):
        raise RuntimeError(f"Concurrent validators share generated source {source}.")
    evaluator = os.environ["ROC_CAPTURE_TEST_EVALUATOR"]
    os.execv(evaluator, [evaluator, *sys.argv[1:]])


def check(good, bad, seq):
    git = subprocess.check_output(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True
    ).strip()
    evaluator = subprocess.check_output(
        ["sh", "models/install-evaluator.sh", f"{git}/quint-evaluator"], text=True
    ).strip()
    with tempfile.TemporaryDirectory(dir=Path(good).parent) as name:
        directory = Path(name)
        shim = directory / "evaluator"
        shim.write_text(
            "#!/bin/sh\nexec python3 \"$0.py\" \"$@\"\n", encoding="utf-8"
        )
        shim.chmod(0o700)
        (directory / "evaluator.py").symlink_to(Path(__file__).resolve())
        children = []
        try:
            for role, capture in (("good", good), ("bad", bad)):
                command = [
                    "roc-stable", "scripts/models.roc", "--", "validate",
                    "--evaluator", str(shim), capture,
                ]
                env = {
                    **os.environ, "ROC_CAPTURE_TEST_RENDEZVOUS": name,
                    "ROC_CAPTURE_TEST_ROLE": role,
                    "ROC_CAPTURE_TEST_EVALUATOR": evaluator,
                }
                children.append(subprocess.Popen(
                    command, env=env, stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT, text=True, start_new_session=True,
                ))
            good_child, bad_child = children
            good_report, _ = good_child.communicate(timeout=120)
            bad_report, _ = bad_child.communicate(timeout=120)
            if good_child.returncode != 0 or "transitions validated" not in good_report:
                raise RuntimeError(f"The good capture failed validation.\n{good_report}")
            if bad_child.returncode != 1 or f"route failed at seq {seq}," not in bad_report:
                raise RuntimeError(f"The corrupted capture returned the wrong result.\n{bad_report}")
            if "QNT513" not in bad_report:
                raise RuntimeError(f"The corrupted capture did not reach the evaluator.\n{bad_report}")
            print("PASS concurrent good and corrupted captures used distinct inputs")
        finally:
            for child in children:
                if child.poll() is None:
                    try:
                        os.killpg(child.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    child.communicate()


if __name__ == "__main__":
    if os.environ.get("ROC_CAPTURE_TEST_ROLE") in ("good", "bad"):
        rendezvous()
    else:
        check(*sys.argv[1:])
