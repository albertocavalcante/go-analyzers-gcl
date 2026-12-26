#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
binary="$root/custom-gcl"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GOWORK=off GOLANGCI_LINT_CACHE="$tmp/cache"
cp "$root/.golangci.yml" "$tmp/.golangci.yml"
printf 'module example.com/consumer\n\ngo 1.25.0\n' >"$tmp/go.mod"
cd "$tmp"

"$binary" version
"$binary" config verify
"$binary" linters --json >linters.json
jq -e '[.Enabled[].name] | sort == ["clampcheck", "makecopy", "searchmigrate", "sortmigrate"]' linters.json >/dev/null

printf 'package consumer\n' >sample.go
"$binary" run --issues-exit-code=42 --output.json.path=clean.json ./...
jq -e 'has("Issues") and ((.Issues // []) | length == 0)' clean.json >/dev/null

cp "$root/testdata/sample.go" sample.go
status=0
"$binary" run --issues-exit-code=42 --output.json.path=findings.json ./... || status=$?
[ "$status" -eq 42 ] || {
	echo "unexpected findings exit: $status" >&2
	exit 1
}
# Names alone cannot detect two accidentally swapped registrations.
jq -e '
  {
    clampcheck: "clamp pattern",
    makecopy: "make+copy",
    searchmigrate: "sort.Search",
    sortmigrate: "sort.Slice"
  } as $expected |
  ([.Issues[].FromLinter] | sort) == ($expected | keys) and
  all(.Issues[]; .Pos.Filename == "sample.go" and .Pos.Line > 0 and
    ($expected[.FromLinter] as $fragment | .Text | contains($fragment)))
' findings.json >/dev/null
jq -c '[.Issues[] | {FromLinter, Pos, Text}]' findings.json

sed 's/makecopy/unknownplugin/g' "$root/.golangci.yml" >.golangci.yml
status=0
"$binary" run --issues-exit-code=42 --output.json.path=unknown.json ./... 2>unknown.err || status=$?
[ "$status" -ne 0 ] && [ "$status" -ne 42 ] || {
	echo "unknown plugin accepted" >&2
	exit 1
}
cat unknown.err
grep -Fq 'plugin "unknownplugin" not found' unknown.err

cp "$root/.golangci.yml" .golangci.yml
printf 'package consumer\nimport _ "example.invalid/missing"\n' >sample.go
status=0
"$binary" run --issues-exit-code=42 --output.json.path=load.json ./... 2>load.err || status=$?
[ "$status" -ne 0 ] || {
	echo "package load failure accepted" >&2
	exit 1
}
cat load.err
if [ "$status" -eq 42 ]; then
	jq -e 'any(.Issues[]; .FromLinter == "typecheck" and (.Text | contains("example.invalid/missing")))' load.json >/dev/null
else
	grep -Fq "example.invalid/missing" load.err
fi
printf 'Integration cases passed\n'
