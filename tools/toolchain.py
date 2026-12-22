"""Keep the 0.3.1 release compiler strict while testing newer compiler syntax separately."""
import re
import subprocess


def rc2():
    versions = subprocess.check_output(["moon", "version", "--all"], encoding="utf8")
    return bool(re.search(r"^moonc v?1\.0\.0-rc2(?:\+|\s)", versions, re.M))


# RC2 alone deprecates derive syntax and some 0.10.17 labels. The replacements
# do not parse on the release compiler. Keep all other diagnostics fatal.
RC2 = rc2()
WARNINGS = ["--deny-warn"] + (["--warn-list", "-20-27"] if RC2 else [])
