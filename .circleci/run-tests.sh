#!/usr/bin/env bash
# รันชุดเทสของ bl1z หนึ่งชุด แล้วเขียนผลเป็น JUnit XML
# วิธีใช้: run-tests.sh <cargo|doc> <พาธ junit> <ไฟล์เทส>...
set -euo pipefail

mode="${1:?ต้องระบุโหมดชุดเทส}"
junit="${2:?ต้องระบุพาธ junit}"
shift 2

if [ "$#" -eq 0 ]; then
  echo "ไม่ได้รับไฟล์เทส" >&2
  exit 1
fi

mkdir -p "$(dirname "$junit")"
log=$(mktemp)
status=0
export CARGO_TERM_COLOR=never

case "$mode" in
  cargo)
    src_hit=0
    integ_cmd=()
    for f in "$@"; do
      case "$f" in
        tests/*.rs)
          name=${f##*/}
          name=${name%.rs}
          integ_cmd+=(--test "$name")
          ;;
        *)
          src_hit=1
          ;;
      esac
    done
    if [ "$src_hit" -eq 1 ]; then
      cargo test --features serialization --lib -- --test-threads=8 >>"$log" 2>&1 || status=$?
    fi
    if [ "${#integ_cmd[@]}" -gt 0 ]; then
      cargo test --features serialization "${integ_cmd[@]}" -- --test-threads=8 >>"$log" 2>&1 || status=$?
    fi
    ;;
  doc)
    cargo test --doc --verbose -- "$@" >>"$log" 2>&1 || status=$?
    ;;
  *)
    echo "โหมดชุดเทสไม่รู้จัก: $mode" >&2
    exit 1
    ;;
esac

cat "$log"
python3 - "$mode" "$junit" "$status" "$log" "$@" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

mode, junit, status_s, log_path, *atoms = sys.argv[1:]
status = int(status_s)
log = Path(log_path).read_text(errors="replace")
src_atoms = [atom for atom in atoms if atom.startswith("src/")]
suite_name = "cargo tests" if mode == "cargo" else "doc tests"

def match_src(test_name):
    if test_name.startswith("integration_tests::"):
        return "src/lib.rs" if "src/lib.rs" in src_atoms else ""
    if test_name.startswith("tests::"):
        return "src/lib_tests.rs" if "src/lib_tests.rs" in src_atoms else ""
    parts = test_name.split("::")
    for length in range(len(parts) - 1, 0, -1):
        candidate = "src/" + "/".join(parts[:length]) + ".rs"
        if candidate in src_atoms:
            return candidate
    return ""

cases = []
current_file = ""
test_line = re.compile(r"^test (\S+?) \.\.\. (ok|FAILED|ignored)\b")
doc_line = re.compile(r"^test (.+?) \.\.\. (ok|FAILED|ignored)\b")
for line in log.splitlines():
    running = re.search(r"Running (unittests \S+|tests/\S+)", line)
    if running and mode == "cargo":
        token = running.group(1)
        current_file = "" if token.startswith("unittests ") else token.split()[0]
        continue
    matcher = doc_line if mode == "doc" else test_line
    matched = matcher.match(line.strip())
    if not matched:
        continue
    name, outcome = matched.group(1), matched.group(2)
    if mode == "doc":
        file_attr = ""
        for atom in sorted(atoms, key=len, reverse=True):
            if atom in name:
                file_attr = atom
                break
    elif current_file:
        file_attr = current_file
    else:
        file_attr = match_src(name)
    cases.append((name, outcome, file_attr))

seen = {file_attr for _, _, file_attr in cases if file_attr}
missing = [atom for atom in atoms if atom not in seen]
for atom in missing:
    cases.append((atom, "MISSING", atom))

failures = sum(1 for _, outcome, _ in cases if outcome in {"FAILED", "MISSING"})
suite = ET.Element(
    "testsuite",
    name=suite_name,
    tests=str(len(cases)),
    failures=str(failures),
)
for name, outcome, file_attr in cases:
    case = ET.SubElement(
        suite,
        "testcase",
        name=name,
        classname=file_attr or suite_name,
        file=file_attr,
    )
    if outcome == "FAILED":
        ET.SubElement(case, "failure", message=f"{suite_name} ล้มเหลว")
    elif outcome == "MISSING":
        ET.SubElement(case, "failure", message="ไม่มีผลเทสจากไฟล์นี้")
    elif outcome == "ignored":
        ET.SubElement(case, "skipped")
Path(junit).write_text(ET.tostring(suite, encoding="unicode"), encoding="utf-8")
if missing:
    sys.exit(1)
PY
exit "$status"
