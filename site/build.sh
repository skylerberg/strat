#!/bin/sh
set -eu

site=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$site")
output="$site/_build"
pandoc=${PANDOC:-pandoc}
origin="https://strat-lang.com"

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
    "$@"
}

rm -rf "$output"
mkdir -p "$output"

render "$site/index.md" index.html \
  --from gfm+fenced_divs+attributes \
  --metadata pagetitle="The Strat Programming Language" \
  --variable home=true \
  --variable url="$origin/" \
  --variable description="Strat is a statically verified, native programming language with no garbage collector and no lifetime annotations. Its compiler proves contracts, invariants, effects, and cost bounds against each signature in isolation."
render "$root/GUIDE.md" guide.html \
  --from gfm \
  --toc \
  --toc-depth=2 \
  --metadata pagetitle="The Strat Programming Language" \
  --variable url="$origin/guide.html" \
  --variable description="The guide to writing Strat: ownership, contracts, capabilities, concurrency, proofs, and cost bounds, with examples that CI checks and proves."
render "$site/not_found.md" 404.html \
  --from gfm \
  --metadata pagetitle="Page not found" \
  --variable description="No page is at this address."

cp "$site/style.css" "$site/site.js" "$site/comparison.json" "$site/favicon.svg" "$site/logo.svg" "$site/giraffe.svg" "$site/wordmark.svg" "$site/apple-touch-icon.png" "$site/social.png" "$output/"
cp -R "$site/fonts" "$output/fonts"
cp -R "$site/languages" "$output/languages"
