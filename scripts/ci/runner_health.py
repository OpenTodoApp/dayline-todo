"""Sample aggregate macOS runner counters while a public Apple test step runs."""
from contextlib import contextmanager
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time


def read(*command):
    return subprocess.check_output(command, text=True, stderr=subprocess.DEVNULL, timeout=3)


def memory(vm):
    page = int(re.search(r"page size of (\d+) bytes", vm)[1])
    counts = dict(re.findall(r"^([^:\n]+):\s+(\d+)\.", vm, re.MULTILINE))

    def mib(name):
        return int(counts[name]) * page // (1024 * 1024)

    return (f"free_mib={mib('Pages free')} compressed_mib={mib('Pages occupied by compressor')} "
            f"swapout_mib_total={mib('Swapouts')}")


def sample():
    parts = []
    for metric in (
        lambda: f"cpus={os.cpu_count()} load1={os.getloadavg()[0]:.2f}",
        lambda: f"disk_free_mib={shutil.disk_usage('.').free // (1024 * 1024)}",
        lambda: memory(read('vm_stat')),
        lambda: f"swap_used_mib={float(re.search(r'used = +([0-9.]+)M', read('sysctl', '-n', 'vm.swapusage'))[1]):.1f}",
    ):
        try:
            parts.append(metric())
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
            # Unavailable counters must never change the test outcome.
            continue
    return " ".join(parts)


@contextmanager
def forward_cancellation(process):
    """The hosted runner signals the step process first. Let its child clean up."""
    def forward(_number, _frame):
        if process.returncode is None:
            try:
                os.kill(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass

    previous = {sig: signal.signal(sig, forward) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def monitor(command):
    start = time.monotonic()
    with subprocess.Popen(command) as process, forward_cancellation(process):
        while True:
            line = f"Runner +{int(time.monotonic() - start)}s {sample()}"
            print(line, flush=True)
            if os.environ.get("RUNNER_TEMP"):
                try:
                    with Path(os.environ["RUNNER_TEMP"], "dayline-health.txt").open("a") as out:
                        print(line, file=out)
                except OSError:
                    pass
            try:
                return process.wait(timeout=60)
            except subprocess.TimeoutExpired:
                continue


if __name__ == "__main__":
    sys.exit(monitor(sys.argv[1:]))
