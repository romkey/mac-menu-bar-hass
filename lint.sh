#!/bin/bash
# Checks the Swift code with the toolchain's "swift format", using the rules in .swift-format.
# Fails on syntax errors and rule violations. Layout findings (line breaks, indentation,
# spacing) are ignored, because the code is laid out by hand.
set -euo pipefail
cd "$(dirname "$0")"

LAYOUT='\[(AddLines|RemoveLine|Indentation|LineLength|Spacing|SpacingCharacter|TrailingWhitespace|TrailingComma|EndOfLineComment)\]'

if ! OUTPUT="$(swift format lint --recursive Package.swift Sources Tests 2>&1)"; then
    echo "$OUTPUT" >&2
    exit 1
fi
if FINDINGS="$(grep -E '(warning|error):' <<<"$OUTPUT" | grep -vE "$LAYOUT")"; then
    echo "$FINDINGS" >&2
    exit 1
fi
echo "No lint problems found"
