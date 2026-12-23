"""Write the hosted XCTest results to the job summary. Fail on an empty run."""
import re
import sys

# Only copy identifiers into Markdown. Ignore diagnostics, skip reasons and
# Swift Testing's independent "Test run with 0 tests" trailer.
case = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' "
                  r"(?:started|(passed|skipped|failed) \([0-9.]+ seconds?\))\.")
counts = re.compile(r"\s*Executed (\d{1,9}) tests?, with (?:(\d{1,9}) tests? skipped and )?"
                    r"(\d{1,9}) failures? \(")
executed = skipped = failed = 0
names = []
current = totals = None

sys.stdin.reconfigure(errors="replace")
for line in sys.stdin:
    # Subsuite and bundle totals repeat the same tests.
    if re.match(r"Test Suite 'All tests' (passed|failed) at ", line):
        match = counts.match(next(sys.stdin, ""))
        if match:
            totals = tuple(map(int, match.groups("0")))
        break

    match = case.fullmatch(line.rstrip("\n"))
    if not match:
        continue
    suite, method, result = match.groups()
    name = f"{suite}.{method}"
    if result is None:
        current = name
    elif name == current:
        current = None
        executed += 1
        if result == "skipped":
            skipped += 1
            if len(names) < 100:
                names.append(name if len(name) <= 300 else name[:300] + "...")
        elif result == "failed":
            failed += 1

print("### XCTest\n")
if totals:
    # The suite counts assertion failures. One failed case can account for several.
    total, skips, failures = totals
    if (total, skips) != (executed, skipped) or bool(failures) != bool(failed):
        print("Partial results. Some case records are missing or disagree with the suite totals.\n")
        executed, skipped = total, skips
        failed = "unknown" if failures else 0
        if len(names) > skipped:
            names.clear()
elif executed:
    print("Partial results. Counts cover only completed cases found in the log.\n")
else:
    print("Results unavailable. No completed XCTest cases found in the log.")
    sys.exit(1)

print("| Executed (including skips) | Skipped | Failed |")
print("| ---: | ---: | ---: |")
print(f"| {executed} | {skipped} | {failed} |")
if names:
    print("\nSkipped tests\n")
    for name in names:
        print(f"- `{name}`")
if skipped > len(names):
    print(f"\n{skipped - len(names)} skipped test names omitted or unavailable.")
if not executed:
    print("\nXCTest ran no tests.")
    sys.exit(1)
