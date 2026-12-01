"""Other staff signing in while an evidence pack is captured (scripts/evidence-packs.sh).

    background.py <app>:<user> [<app>:<user> ...]

Runs each browser login in turn, in the order given, with e2e.py's own flows
and browser, so the services' logs hold ordinary traffic as well as the
affected user's. The sequence is fixed by the caller, so the same pack gets
the same background lines on every build. Every login must succeed: the
first that doesn't stops the run, with a non-zero exit status.

The user is a background user (judy, kevin, laura, mike); for mtls it is the
second partner system, whose certificate is in /etc/idlab/mtls-background/.
The run records no tokens (E2E_TOKENS is not set) and keeps its screenshots
and browser evidence in a temporary folder that is deleted at the end, so
nothing of it reaches /results or the pack's own browser tools. The cookie
values it held still go to E2E_SEEN_FILE, for the builder's leak checks.
Prints one line per login, never a value.
"""

import os
import shutil
import sys
import tempfile

import e2e

MTLS_BACKGROUND_DIR = "/etc/idlab/mtls-background"


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    if os.environ.get("E2E_TOKENS") == "1":
        print("background: E2E_TOKENS must not be set: the pack's token inspector reads the affected user's run only")
        return 2
    results = tempfile.mkdtemp(prefix="background-")
    e2e.RESULTS = results
    e2e.MTLS_CLIENT_DIR = MTLS_BACKGROUND_DIR
    try:
        for i, item in enumerate(argv, 1):
            app, _, user = item.partition(":")
            if app not in e2e.APPS or not user:
                print(f"background: {item!r} is not <app>:<user>")
                return 2
            e2e.USER = user
            e2e.EXPECTED_EMAIL = f"{user}@idlab.example"
            rc = e2e.run(app)
            if rc != 0:
                print(f"background: login {i} of {len(argv)} ({app} as {user}) did not succeed")
                return 1
        print(f"background: {len(argv)} login(s), all succeeded")
        return 0
    finally:
        shutil.rmtree(results, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
