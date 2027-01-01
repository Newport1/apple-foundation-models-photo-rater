# Apple Foundation Models Photo Rater

Batch-rate a folder of photos and export the results to CSV.

Two scoring modes are available:

- **Vision** (default when available): Apple's on-device `CalculateImageAestheticsScoresRequest` (macOS 15+). Fast first-pass aesthetic scores.
- **Foundation Models** (`fm`): the original prompt-based 1–50 ratings through the `fm` CLI (macOS 27+). Optional, slower, and more narrative.

This is a small experimental utility for first-pass photo review, not a final selection tool.

## Requirements

- macOS
- `zsh`
- For Vision mode (default): macOS 15 or later, plus Swift to compile `vision_aesthetics.swift` on first use (`xcode-select --install` is enough)
- For Foundation Models mode: macOS 27 or later with the `fm` CLI (`/usr/bin/fm`). First use may require `sudo fm license`.
- A local folder of images (`jpg`, `jpeg`, `png`, `heic`, `nef`, `dng`)

Vision mode does not need Apple Intelligence. Foundation Models mode does need a working `fm` install.

## Install

```zsh
git clone https://github.com/Newport1/apple-foundation-models-photo-rater.git
cd apple-foundation-models-photo-rater
chmod +x rate_images_fm.zsh vision_aesthetics.swift
```

Optional: compile the Vision helper ahead of time (the script also compiles it on first Vision run):

```zsh
swiftc -O vision_aesthetics.swift -o vision_aesthetics
./vision_aesthetics --check
```

Check Foundation Models if you plan to use `--mode fm`:

```zsh
fm models
fm respond --image /path/to/photo.png --text "Rate image quality on a scale of 1-50. Start with Rating:"
```

## Usage

Default mode is `auto`: Vision if the helper is available, otherwise `fm`.

```zsh
./rate_images_fm.zsh /path/to/image/folder /path/to/output.csv
```

Choose a mode explicitly:

```zsh
./rate_images_fm.zsh --mode vision /path/to/image/folder /path/to/output.csv
./rate_images_fm.zsh --mode fm /path/to/image/folder /path/to/output.csv
```

The script refuses to overwrite an existing CSV. Replace it with `--force`, or continue a partial run with `--resume` (files already named in the CSV are skipped and new rows are appended):

```zsh
./rate_images_fm.zsh --resume /path/to/image/folder /path/to/output.csv
./rate_images_fm.zsh --force --sort /path/to/image/folder /path/to/output.csv
```

`--sort` rewrites the CSV with the highest rating first.

## Demo

Sample command:

```zsh
./rate_images_fm.zsh --mode vision --sort ./sample-photos ./image_ratings.csv
```

Example CSV output (example data, not a live model run):

```csv
filename,rating,response
"high.jpg","0.850000","SCORE=0.850000 UTILITY=false"
"mid.jpg","0.100000","SCORE=0.100000 UTILITY=false"
"low.jpg","-0.400000","SCORE=-0.400000 UTILITY=false"
```

Vision `rating` is `overallScore` in `[-1, 1]`; higher is more aesthetically desirable. `UTILITY=true` marks images that may be technically fine but not memorable (screenshots, receipts, and similar).

Foundation Models example (example data):

```csv
filename,rating,response
"photo_001.png","42","Rating: 42. Strong focus, clean light, and balanced composition."
```

## Output

Columns are `filename`, `rating`, and `response`.

- Vision: `rating` is the Vision overall score; `response` includes `SCORE=` and `UTILITY=`.
- Foundation Models: `rating` is an integer 1–50 parsed only from a `Rating: N` label. Other numbers in the model text are ignored.

## Tests

Linux CI runs mock tests with fake `fm` and Vision helpers (no Apple frameworks):

```zsh
zsh tests/run_tests.zsh
```

A real Vision or `fm` run still needs a Mac.

## Limitations

- Ratings are model or Vision judgments, not objective measurements.
- Use results for triage, not final selection.
- Files are processed sequentially.
- Vision RAW support depends on macOS image decoding; JPEG/PNG/HEIC are the reliable path.
- Vision and Foundation Models scores are on different scales; compare ratings within one mode.

## License

MIT
