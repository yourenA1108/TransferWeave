"""Count hand-written MoonBit implementation after moon fmt."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
total = meaningful = 0
for f in sorted((ROOT / 'src').rglob('*.mbt')):
    path = f.relative_to(ROOT)
    if f.name.endswith(('_test.mbt','_wbtest.mbt')) or 'demo' in path.parts:
        continue
    lines = [s.strip() for s in f.read_text('utf8').splitlines()
             if s.strip() and not s.lstrip().startswith('//')]
    # Foreign JS expressions are host glue, never counted as MoonBit.
    lines = [s for s in lines if not s.startswith('#|')]
    n = sum(any(c.isalnum() for c in s) for s in lines)
    meaningful += n
    total += len(lines)
    print(f"{path.as_posix():32} {len(lines):4} {n:4}")
print(f"MoonBit implementation: {total}. Excluding punctuation-only lines: {meaningful}.")
