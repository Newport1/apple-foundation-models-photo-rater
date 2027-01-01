#!/bin/zsh
# Linux-friendly tests using fake fm / Vision helpers. No Apple frameworks required.

emulate -L zsh
setopt errexit nounset pipe_fail

ROOT=${0:A:h:h}
SCRIPT="$ROOT/rate_images_fm.zsh"
MOCK_DIR="$ROOT/tests/mocks"
PASS=0
FAIL=0

chmod +x "$SCRIPT" "$MOCK_DIR/fm" "$MOCK_DIR/vision_aesthetics"

assert_eq() {
  local name=$1 expected=$2 actual=$3
  if [[ $expected == $actual ]]; then
    print -- "PASS  $name"
    PASS=$((PASS + 1))
  else
    print -u2 -- "FAIL  $name"
    print -u2 -- "  expected: $expected"
    print -u2 -- "  actual:   $actual"
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local name=$1 haystack=$2 needle=$3
  if [[ $haystack == *$needle* ]]; then
    print -- "PASS  $name"
    PASS=$((PASS + 1))
  else
    print -u2 -- "FAIL  $name"
    print -u2 -- "  missing: $needle"
    print -u2 -- "  in: $haystack"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_eq() {
  local name=$1 expected=$2 file=$3
  local actual
  actual=$(<"$file")
  assert_eq "$name" "$expected" "$actual"
}

workdir=$(mktemp -d "${TMPDIR:-/tmp}/photo-rater-tests.XXXXXX")
trap 'rm -rf "$workdir"' EXIT

make_folder() {
  local dir=$1
  shift
  mkdir -p "$dir"
  local name
  for name in "$@"; do
    : > "$dir/$name"
  done
}

run_rater() {
  # Isolate PATH so a real fm on the host cannot leak into tests.
  PATH="$MOCK_DIR:/usr/bin:/bin" \
    VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
    "$SCRIPT" "$@"
}

# --- no-overwrite ---
photos="$workdir/photos"
csv="$workdir/out.csv"
make_folder "$photos" a.jpg
print -r -- 'filename,rating,response' > "$csv"
print -r -- '"keep.jpg","9","original"' >> "$csv"
before=$(<"$csv")

set +e
output=$(PATH="$MOCK_DIR:/usr/bin:/bin" VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode vision "$photos" "$csv" 2>&1)
code=$?
set -e
assert_eq "no-overwrite exits non-zero" "1" "$code"
assert_contains "no-overwrite message" "$output" "Refusing to overwrite"
assert_file_eq "no-overwrite leaves CSV unchanged" "$before" "$csv"

# --force may replace
PATH="$MOCK_DIR:/usr/bin:/bin" VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode vision --force "$photos" "$csv" >/dev/null
forced=$(<"$csv")
assert_contains "force writes new header" "$forced" "filename,rating,response"
if [[ $forced == *keep.jpg* ]]; then
  print -u2 -- "FAIL  force should replace previous rows"
  FAIL=$((FAIL + 1))
else
  print -- "PASS  force replaces previous rows"
  PASS=$((PASS + 1))
fi

# --- resume ---
resume_dir="$workdir/resume-photos"
resume_csv="$workdir/resume.csv"
make_folder "$resume_dir" old.jpg new.jpg
print -r -- 'filename,rating,response' > "$resume_csv"
print -r -- '"old.jpg","0.500000","SCORE=0.500000 UTILITY=false"' >> "$resume_csv"

PATH="$MOCK_DIR:/usr/bin:/bin" VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode vision --resume "$resume_dir" "$resume_csv" >/dev/null
resume_body=$(<"$resume_csv")
assert_contains "resume keeps existing row" "$resume_body" '"old.jpg","0.500000"'
assert_contains "resume appends new file" "$resume_body" '"new.jpg"'
# old.jpg must not be scored again as a second data row
old_count=$(grep -c 'old.jpg' "$resume_csv" || true)
assert_eq "resume does not duplicate existing file" "1" "$old_count"

# --- missing fm ---
empty_photos="$workdir/fm-photos"
fm_csv="$workdir/fm.csv"
make_folder "$empty_photos" shot.jpg
set +e
missing_out=$(PATH="/usr/bin:/bin" VISION_MOCK_UNAVAILABLE=1 \
  VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode fm "$empty_photos" "$fm_csv" 2>&1)
missing_code=$?
set -e
assert_eq "missing-fm exits non-zero" "1" "$missing_code"
assert_contains "missing-fm message" "$missing_out" "was not found on PATH"
if [[ -e $fm_csv ]]; then
  print -u2 -- "FAIL  missing-fm should not create a CSV"
  FAIL=$((FAIL + 1))
else
  print -- "PASS  missing-fm does not create a CSV"
  PASS=$((PASS + 1))
fi

# fm present but unavailable
set +e
unavail_out=$(PATH="$MOCK_DIR:/usr/bin:/bin" FM_MOCK_UNAVAILABLE=1 \
  VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode fm "$empty_photos" "$workdir/fm-unavail.csv" 2>&1)
unavail_code=$?
set -e
assert_eq "unavailable-fm exits non-zero" "1" "$unavail_code"
assert_contains "unavailable-fm message" "$unavail_out" "not available"

# default auto falls back to fm when Vision is unavailable
fallback_csv="$workdir/fallback.csv"
PATH="$MOCK_DIR:/usr/bin:/bin" VISION_MOCK_UNAVAILABLE=1 \
  VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" "$empty_photos" "$fallback_csv" >/dev/null
fallback_body=$(<"$fallback_csv")
assert_contains "auto falls back to fm" "$fallback_body" '"shot.jpg","25"'

# default auto prefers Vision when the helper is available
vision_default_csv="$workdir/vision-default.csv"
PATH="$MOCK_DIR:/usr/bin:/bin" VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" "$empty_photos" "$vision_default_csv" >/dev/null
vision_default_body=$(<"$vision_default_csv")
assert_contains "auto prefers Vision" "$vision_default_body" "SCORE="

# --- parsing ---
parse_dir="$workdir/parse-photos"
make_folder "$parse_dir" labeled.jpg noisy.jpg oor.jpg onlynum.jpg

parse_csv="$workdir/parse.csv"
PATH="$MOCK_DIR:/usr/bin:/bin" \
  "$SCRIPT" --mode fm "$parse_dir" "$parse_csv" >/dev/null

labeled_rating=$(awk -F',' '/labeled.jpg/ { gsub(/"/, "", $2); print $2 }' "$parse_csv")
noisy_rating=$(awk -F',' '/noisy.jpg/ { gsub(/"/, "", $2); print $2 }' "$parse_csv")
oor_rating=$(awk -F',' '/oor.jpg/ { gsub(/"/, "", $2); print $2 }' "$parse_csv")
onlynum_rating=$(awk -F',' '/onlynum.jpg/ { gsub(/"/, "", $2); print $2 }' "$parse_csv")

assert_eq "parse Rating: 42 among other numbers" "42" "$labeled_rating"
assert_eq "parse ignores unlabeled numbers" "" "$noisy_rating"
assert_eq "parse rejects out-of-range Rating" "" "$oor_rating"
assert_eq "parse rejects bare number without Rating label" "" "$onlynum_rating"

# --- sorting ---
sort_dir="$workdir/sort-photos"
sort_csv="$workdir/sort.csv"
make_folder "$sort_dir" low.jpg mid.jpg high.jpg
PATH="$MOCK_DIR:/usr/bin:/bin" \
  "$SCRIPT" --mode fm --sort "$sort_dir" "$sort_csv" >/dev/null

sorted_names=$(awk -F',' 'NR>1 { gsub(/"/, "", $1); print $1 }' "$sort_csv")
assert_eq "sort fm scores descending" $'high.jpg\nmid.jpg\nlow.jpg' "$sorted_names"

vision_sort_csv="$workdir/vision-sort.csv"
PATH="$MOCK_DIR:/usr/bin:/bin" VISION_AESTHETICS_CMD="$MOCK_DIR/vision_aesthetics" \
  "$SCRIPT" --mode vision --sort "$sort_dir" "$vision_sort_csv" >/dev/null
vision_sorted=$(awk -F',' 'NR>1 { gsub(/"/, "", $1); print $1 }' "$vision_sort_csv")
assert_eq "sort Vision scores descending" $'high.jpg\nmid.jpg\nlow.jpg' "$vision_sorted"

print
print -- "Results: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
  exit 1
fi
