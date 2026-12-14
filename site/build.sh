#!/bin/sh
set -eu

site=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$site")
output="$site/_build"
pandoc=${PANDOC:-pandoc}
description="Strat is a statically verified programming language."

render() {
  source=$1
  page=$2
  shift 2
  "$pandoc" "$source" \
    --output "$output/$page" \
    --to html5 \
    --standalone \
    --template "$site/template.html" \
    --syntax-definition "$site/strat.xml" \
    --variable description="$description" \
    "$@"
}

rm -rf "$output"
mkdir -p "$output/guide"

render "$site/index.md" index.html \
  --from gfm+fenced_divs+attributes \
  --metadata pagetitle="Strat"
render "$root/GUIDE.md" guide/index.html \
  --from gfm \
  --toc \
  --toc-depth=2 \
  --metadata pagetitle="The Strat Programming Language"
render "$site/not_found.md" 404.html \
  --from gfm \
  --metadata pagetitle="Page not found"

cp "$site/style.css" "$site/favicon.svg" "$output/"
