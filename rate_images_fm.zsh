#!/bin/zsh
# Batch-rate photos with Apple Vision aesthetics (fast, default when available)
# or Apple Foundation Models via the `fm` CLI (optional).

emulate -L zsh
setopt extended_glob no_nomatch pipe_fail

script_dir=${0:A:h}
prompt='rate image quality on scale of 1-50 based on focus lighting quality etc, reason and think about what makes a good composition before answering. Start the answer exactly like this: Rating: NUMBER'

usage() {
  cat <<'EOF'
Usage: rate_images_fm.zsh [options] <image-folder> [output.csv]

Rate every photo in a folder and write filename,rating,response to CSV.

Options:
  --mode auto|vision|fm   Scoring mode (default: auto)
                          auto uses Vision when available, otherwise fm
  --force                 Overwrite an existing CSV
  --resume                Keep rows already in the CSV and append new files
  --sort                  Sort the CSV by rating, highest first
  -h, --help              Show this help

Default output path: $HOME/Desktop/image_ratings.csv

Vision scores are overallScore in [-1, 1] from CalculateImageAestheticsScoresRequest.
Foundation Models scores are integers from 1 to 50 parsed from "Rating: N".

Environment (mainly for tests):
  VISION_AESTHETICS_CMD   Helper invoked as: $VISION_AESTHETICS_CMD [--check] <image>
EOF
}

die() {
  print -u2 -- "$*"
  exit 1
}

csv_escape() {
  local value=$1
  value=${value//\"/\"\"}
  print -r -- "\"$value\""
}

# Print the first CSV field of a line (quoted or bare).
csv_first_field() {
  local line=$1
  local field=""
  local i=1
  local c
  local len=${#line}

  if [[ $line == \"* ]]; then
    i=2
    while (( i <= len )); do
      c=${line[i]}
      if [[ $c == \" ]]; then
        if (( i < len )) && [[ ${line[i+1]} == \" ]]; then
          field+='"'
          (( i += 2 ))
          continue
        fi
        break
      fi
      field+=$c
      (( i++ ))
    done
    print -r -- "$field"
    return
  fi

  print -r -- "${line%%,*}"
}

csv_rating_field() {
  local line=$1
  # filename,rating,response — take the second field after a successful first-field parse.
  local rest
  if [[ $line == \"* ]]; then
    local i=2
    local len=${#line}
    local c
    while (( i <= len )); do
      c=${line[i]}
      if [[ $c == \" ]]; then
        if (( i < len )) && [[ ${line[i+1]} == \" ]]; then
          (( i += 2 ))
          continue
        fi
        rest=${line[i+1,-1]}
        break
      fi
      (( i++ ))
    done
    rest=${rest#,}
  else
    rest=${line#*,}
  fi

  if [[ $rest == \"* ]]; then
    csv_first_field "$rest"
  else
    print -r -- "${rest%%,*}"
  fi
}

parse_fm_rating() {
  local response=$1
  local rating=""

  # Accept only an explicit Rating: N with N in 1..50. Do not grab other numbers.
  if [[ $response =~ [Rr][Aa][Tt][Ii][Nn][Gg]:[[:space:]]*([0-9]+) ]]; then
    rating=${match[1]}
  fi

  if [[ -n $rating ]] && (( rating >= 1 && rating <= 50 )); then
    print -r -- "$rating"
    return 0
  fi

  return 1
}

vision_helper_cmd() {
  if [[ -n ${VISION_AESTHETICS_CMD:-} ]]; then
    print -r -- "$VISION_AESTHETICS_CMD"
    return 0
  fi

  local compiled="$script_dir/vision_aesthetics"
  if [[ -x $compiled ]]; then
    print -r -- "$compiled"
    return 0
  fi

  return 1
}

ensure_compiled_vision_helper() {
  local src="$script_dir/vision_aesthetics.swift"
  local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/apple-foundation-models-photo-rater"
  local bin="$cache_dir/vision_aesthetics"

  [[ -f $src ]] || return 1
  command -v swiftc >/dev/null 2>&1 || return 1

  mkdir -p "$cache_dir" || return 1
  if [[ ! -x $bin || $src -nt $bin ]]; then
    swiftc -O "$src" -o "$bin" >/dev/null || return 1
  fi
  print -r -- "$bin"
}

vision_available() {
  local helper=""
  if helper=$(vision_helper_cmd); then
    "$helper" --check >/dev/null 2>&1
    return
  fi

  if helper=$(ensure_compiled_vision_helper); then
    VISION_HELPER_RESOLVED=$helper
    "$helper" --check >/dev/null 2>&1
    return
  fi

  return 1
}

resolve_vision_helper() {
  local helper=""
  if helper=$(vision_helper_cmd); then
    print -r -- "$helper"
    return 0
  fi
  if [[ -n ${VISION_HELPER_RESOLVED:-} && -x $VISION_HELPER_RESOLVED ]]; then
    print -r -- "$VISION_HELPER_RESOLVED"
    return 0
  fi
  helper=$(ensure_compiled_vision_helper) || return 1
  print -r -- "$helper"
}

fm_available() {
  command -v fm >/dev/null 2>&1 || return 1

  # `fm models` is the documented availability check and fails before any
  # image is scored if the CLI is present but the model cannot be used.
  fm models >/dev/null 2>&1
}

require_fm() {
  if ! command -v fm >/dev/null 2>&1; then
    die "Foundation Models CLI 'fm' was not found on PATH. Install/enable fm (macOS 27+) or use --mode vision."
  fi
  if ! fm_available; then
    die "Foundation Models CLI 'fm' is installed but not available. Check 'fm models', agree to the license with 'sudo fm license' if needed, or use --mode vision."
  fi
}

require_vision() {
  if ! vision_available; then
    die "Apple Vision scoring is not available. Need macOS 15+ with Vision, a working vision_aesthetics helper, or VISION_AESTHETICS_CMD. Use --mode fm if Foundation Models is available."
  fi
}

choose_mode() {
  local requested=$1
  case $requested in
    vision)
      require_vision
      SELECTED_MODE=vision
      ;;
    fm)
      require_fm
      SELECTED_MODE=fm
      ;;
    auto)
      if vision_available; then
        SELECTED_MODE=vision
      elif fm_available; then
        print -u2 -- "Vision scoring is unavailable; falling back to Foundation Models (fm)."
        SELECTED_MODE=fm
      else
        die "Neither Apple Vision scoring nor the Foundation Models CLI 'fm' is available. On macOS 15+, Vision is the default fast path; fm requires macOS 27+."
      fi
      ;;
    *)
      die "Unknown mode: $requested (expected auto, vision, or fm)"
      ;;
  esac
}

load_existing_filenames() {
  local csv=$1
  typeset -gA seen_files
  seen_files=()
  [[ -f $csv ]] || return 0

  local line
  local first=1
  while IFS= read -r line || [[ -n $line ]]; do
    if (( first )); then
      first=0
      continue
    fi
    [[ -z $line ]] && continue
    seen_files[$(csv_first_field "$line")]=1
  done < "$csv"
}

sort_csv_by_rating() {
  local csv=$1
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/photo-rater-sort.XXXXXX") || die "Could not create temp file for sorting"

  local header
  local -a scored unscored
  local line rating

  {
    IFS= read -r header || true
    print -r -- "$header"
    while IFS= read -r line || [[ -n $line ]]; do
      [[ -z $line ]] && continue
      rating=$(csv_rating_field "$line")
      if [[ $rating =~ '^-?[0-9]+([.][0-9]+)?$' ]]; then
        scored+=("$rating"$'\t'"$line")
      else
        unscored+=("$line")
      fi
    done

    if (( ${#scored} )); then
      print -l -- "${scored[@]}" | sort -t $'\t' -k1,1nr | cut -f2-
    fi
    if (( ${#unscored} )); then
      print -l -- "${unscored[@]}"
    fi
  } < "$csv" > "$tmp"

  mv "$tmp" "$csv"
}

score_with_vision() {
  local img=$1
  local helper=$2
  local output code
  output=$("$helper" "$img" 2>&1)
  code=$?
  if (( code != 0 )); then
    REPLY_RATING=""
    REPLY_RESPONSE="ERROR code $code: $output"
    return
  fi

  local score=""
  if [[ $output =~ 'SCORE=([^[:space:]]+)' ]]; then
    score=${match[1]}
  fi
  if [[ ! $score =~ '^-?[0-9]+([.][0-9]+)?$' ]]; then
    REPLY_RATING=""
    REPLY_RESPONSE="ERROR unparsed Vision output: $output"
    return
  fi

  REPLY_RATING=$score
  REPLY_RESPONSE=$output
}

score_with_fm() {
  local img=$1
  local response code rating
  response=$(fm respond --no-stream --image "$img" --text "$prompt" 2>&1)
  code=$?
  if (( code != 0 )); then
    REPLY_RATING=""
    REPLY_RESPONSE="ERROR code $code: $response"
    return
  fi

  if rating=$(parse_fm_rating "$response"); then
    REPLY_RATING=$rating
  else
    REPLY_RATING=""
  fi
  REPLY_RESPONSE=$response
}

# --- argument parsing ---
mode=auto
force=0
resume=0
sort_results=0
typeset -a positional

while (( $# )); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    --mode)
      shift
      [[ -n ${1:-} ]] || die "--mode requires auto, vision, or fm"
      mode=$1
      ;;
    --mode=*)
      mode=${1#--mode=}
      ;;
    --force)
      force=1
      ;;
    --resume)
      resume=1
      ;;
    --sort)
      sort_results=1
      ;;
    --)
      shift
      positional+=("$@")
      break
      ;;
    -*)
      die "Unknown option: $1"
      ;;
    *)
      positional+=("$1")
      ;;
  esac
  shift
done

if (( ${#positional} < 1 )); then
  usage
  exit 1
fi

folder=${positional[1]}
out=${positional[2]:-$HOME/Desktop/image_ratings.csv}

if [[ ! -d $folder ]]; then
  die "Folder not found: $folder"
fi

if (( force && resume )); then
  die "Use either --force or --resume, not both."
fi

if [[ -e $out && $force -eq 0 && $resume -eq 0 ]]; then
  die "Output CSV already exists: $out
Refusing to overwrite. Pass --force to replace it, or --resume to skip files already listed and append the rest."
fi

if (( resume )) && [[ -e $out && ! -f $out ]]; then
  die "Output path exists and is not a file: $out"
fi

choose_mode "$mode"
selected_mode=$SELECTED_MODE
print -- "Mode: $selected_mode"

vision_helper=""
if [[ $selected_mode == vision ]]; then
  vision_helper=$(resolve_vision_helper) || die "Could not resolve the Vision aesthetics helper."
fi

typeset -gA seen_files
seen_files=()

if (( resume )) && [[ -f $out ]]; then
  if [[ ! -s $out ]]; then
    print -r -- 'filename,rating,response' > "$out" || die "Could not write CSV: $out"
  else
    load_existing_filenames "$out"
    print -- "Resume: keeping existing rows in $out"
  fi
elif (( force )) || [[ ! -e $out ]]; then
  print -r -- 'filename,rating,response' > "$out" || die "Could not write CSV: $out"
fi

setopt null_glob
for img in "$folder"/*.(NEF|nef|JPG|jpg|JPEG|jpeg|PNG|png|HEIC|heic|DNG|dng); do
  filename=${img:t}

  if (( resume )) && [[ -n ${seen_files[$filename]:-} ]]; then
    print -- "Skipping already rated: $filename"
    continue
  fi

  print
  print -- "Processing: $filename"

  if [[ $selected_mode == vision ]]; then
    score_with_vision "$img" "$vision_helper"
  else
    score_with_fm "$img"
  fi

  clean_response=${REPLY_RESPONSE//$'\n'/ }
  print -r -- "$(csv_escape "$filename"),$(csv_escape "$REPLY_RATING"),$(csv_escape "$clean_response")" >> "$out"
  print -- "Rating: ${REPLY_RATING:-not found}"
done

if (( sort_results )); then
  sort_csv_by_rating "$out"
  print -- "Sorted by rating (highest first)."
fi

print
print -- "Done:"
print -- "$out"
