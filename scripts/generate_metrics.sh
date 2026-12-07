#!/bin/bash

# This script generates:
# 1. metrics.json: Number of species and number of data tracks (excluding genome assemblies) for all species in the Genome Portal.
# 2. dois.csv: List of DOIs for all data tracks and each species "How to cite" sections.
#
# It is run during the building of the Hugo Docker image, so that the generated files
# are included in the static files served by Hugo. They are both accessible directly: e.g.:
# [site_url]/api/metrics and [site_url]/api/dois
#
# You can also run the script directly (for local dev)
# bash scripts/generate_metrics.sh  # run from the root of the repo

set -o pipefail
shopt -s nullglob


species_count=0
species_slugs=()
total_tracks=0

# For local dev, assume hugo root in ./hugo. Override this with ROOT_DIR=/src for the hugo Docker container.
ROOT_DIR="${ROOT_DIR:-hugo}"
OUTPUT_FILE="${ROOT_DIR}/static/api/metrics.json"


### 1. Identify all species that do not have status draft:true in their YAML front matter.

for file in "${ROOT_DIR}/content/species"/*/_index.md; do
    slug="$(basename "$(dirname "$file")")"
    species_count=$((species_count + 1))
    species_slugs+=("$slug")
done


### 2. For each species identified in step 1, read the data_tracks.json file and count the number of non-genome assembly data tracks

JSON_EXCLUDE_TRACK_PATTERNS=("genome" "assembly" "currently not displayed")

# Join array elementswith | to a single regex. Example: genome|assembly. This can be tested for in jq.
JSON_EXCLUDE_REGEX="${JSON_EXCLUDE_TRACK_PATTERNS[0]}"
for pattern in "${JSON_EXCLUDE_TRACK_PATTERNS[@]:1}"; do
    JSON_EXCLUDE_REGEX="${JSON_EXCLUDE_REGEX}|${pattern}"
done

for slug in "${species_slugs[@]}"; do
    json_file="${ROOT_DIR}/assets/$slug/data_tracks.json"
    if [[ -f "$json_file" ]]; then
        count=$(
            # Use jq to filter data tracks that do not match the exclude patterns and count them.
            jq --arg exclude_patterns "$JSON_EXCLUDE_REGEX" '
                .[]
                | select(.dataTrackName | test($exclude_patterns; "i") | not)
                | .dataTrackName
                ' "$json_file" | wc -l
        )
        total_tracks=$((total_tracks + count))
    fi
done

### 3. Write the metrics to JSON file

mkdir -p "$(dirname "$OUTPUT_FILE")"

tmp_file="$(mktemp "${OUTPUT_FILE}.tmp.XXXXXX")"

# Use jq to ensure valid JSON output
jq -n \
    --argjson species_count "$species_count" \
    --argjson data_track_count "$total_tracks" \
    '{species_count: $species_count, data_track_count_excluding_genome_assemblies: $data_track_count}' \
    > "$tmp_file"

mv "$tmp_file" "$OUTPUT_FILE"
chmod 644 "$OUTPUT_FILE" # Ensure the output file is readable by all users (the Docker container runs as a non-root user for the app)


### 4. Find the files to read DOIs from: each species' data_tracks.json and species page (_index.md)

DOI_OUTPUT_FILE="${ROOT_DIR}/static/api/dois.csv"
DOI_EXCLUDE_TRACK_PATTERNS=("currently not displayed")
DOI_EXCLUDE_REGEX="$(IFS="|"; echo "${DOI_EXCLUDE_TRACK_PATTERNS[*]}")" 

json_files=()
species_pages=()
for slug in "${species_slugs[@]}"; do
    json_file="${ROOT_DIR}/assets/$slug/data_tracks.json"
    if [[ -f "$json_file" ]]; then
        json_files+=("$json_file")
    fi
    species_pages+=("${ROOT_DIR}/content/species/$slug/_index.md")
done

### 5. Write the unique DOIs to a CSV file (columns: DOI, Access Type)
# Figshare gives each version of a dataset its own DOI (ending .v1, .v2, ...). The version is removed so each dataset
# is listed once, using the DOI that resolves to its latest version.

# Print the DOIs of the data tracks in a data_tracks.json file.
# accessionOrDOI holds either a DOI (always starts with "10.") or an ENA/NCBI accession.
data_track_dois() {
    jq -r --arg exclude_patterns "$DOI_EXCLUDE_REGEX" '
        .[]
        | select(.dataTrackName | test($exclude_patterns; "i") | not)
        | .accessionOrDOI
        | select(startswith("10."))
        ' "$1"
}

# Print the DOIs in the "How to cite" section of a species page (the section ends at the next heading).
how_to_cite_dois() {
    awk '/^#+ How to cite/ { in_section = 1; next } /^#+ / { in_section = 0 } in_section' "$1" \
        | { grep -oE '10\.[0-9]{4,}/[^ )"<>]+' || true; } \
        | sed 's/[.,]$//'
}


tmp_file="$(mktemp "${DOI_OUTPUT_FILE}.tmp.XXXXXX")"

{
    for json_file in "${json_files[@]}"; do
        data_track_dois "$json_file" || exit 1
    done

    for page in "${species_pages[@]}"; do
        how_to_cite_dois "$page"
    done
} \
    | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/\.v[0-9]+$//' \
    | sort -u \
    | awk '{ printf "\"https://doi.org/%s\",\"OPEN\"\n", $0 }' \
    > "$tmp_file" || { rm -f "$tmp_file"; exit 1; }

mv "$tmp_file" "$DOI_OUTPUT_FILE"
chmod 644 "$DOI_OUTPUT_FILE"
