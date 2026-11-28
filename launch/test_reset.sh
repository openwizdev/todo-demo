#!/bin/sh
set -eu

launch_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' 0
trap 'exit 1' HUP INT TERM

cat > "$scratch/gh" <<'FAKE'
#!/bin/sh
set -eu
{
    printf '%s\n' "$GH_HOST" "$@"
    printf '%s\n' '--- output before gh ---'
    cat "$RESET_OUTPUT"
} >> "$GH_CALLS"
exit "$GH_RESULT"
FAKE
chmod +x "$scratch/gh"
PATH=$scratch:$PATH
GH_HOST=example.invalid
GH_CALLS=$scratch/calls
RESET_OUTPUT=$scratch/stdout
export PATH GH_HOST GH_CALLS RESET_OUTPUT GH_RESULT

run_reset() {
    input=$1
    GH_RESULT=$2
    shift 2
    : > "$GH_CALLS"
    status=0
    printf '%s' "$input" |
        sh "$launch_dir/reset.sh" "$@" > "$RESET_OUTPUT" 2> "$scratch/stderr" ||
        status=$?
}

expect_status() {
    if [ "$status" -ne "$1" ]; then
        printf 'FAIL: %s (expected status %s, got %s)\n' "$2" "$1" "$status" >&2
        return 1
    fi
}

expect_no_calls() {
    if [ -s "$GH_CALLS" ]; then
        printf 'FAIL: %s invoked gh\n' "$1" >&2
        return 1
    fi
}

expect_diagnostic() {
    if ! grep -Fqx "$1" "$scratch/stderr"; then
        printf 'FAIL: missing diagnostic: %s\n' "$1" >&2
        return 1
    fi
}

expect_create() {
    printf '%s\n' github.com repo create "$1" --private '--- output before gh ---' \
        "Create empty private GitHub repository $1 using the current gh login." \
        > "$scratch/expected"
    printf '%s' 'Type yes to create it: ' >> "$scratch/expected"
    diff -u "$scratch/expected" "$GH_CALLS"
}

test_confirmation() {
    for repo in fresh-todo example/fresh-todo; do
        run_reset 'yes
' 0 "$repo"
        expect_status 0 'confirmed creation'
        expect_create "$repo"
    done
}

test_cancellation() {
    for answer in no y 'yes ' ''; do
        run_reset "$answer
" 0 fresh-todo
        expect_status 1 'declined creation'
        expect_no_calls 'declined creation'
        expect_diagnostic 'Canceled. No repository created.' "$scratch/stderr"
    done
    for input in '' yes; do
        run_reset "$input" 0 fresh-todo
        expect_status 1 'end of input'
        expect_no_calls 'end of input'
        expect_diagnostic 'Canceled. No repository created.' "$scratch/stderr"
    done
}

test_invalid_name() {
    for repo in '' --public 'example/--public' '-org/repo' '/repo' 'org/' \
        'org/repo/extra' '.' 'org/..' 'org name/repo' 'org.name/repo' 'repo name'; do
        run_reset 'yes
' 0 "$repo"
        expect_status 2 'invalid name'
        expect_no_calls 'invalid name'
        expect_diagnostic 'Usage: launch/reset.sh [OWNER/]NAME' "$scratch/stderr"
    done
    run_reset '' 0
    expect_status 2 'missing argument'
    expect_no_calls 'missing argument'
    run_reset '' 0 fresh-todo other
    expect_status 2 'extra argument'
    expect_no_calls 'extra argument'
}

test_gh_failure() {
    run_reset 'yes
' 42 fresh-todo
    expect_status 42 'gh failure'
    expect_create fresh-todo
}

failures=0
for test in test_confirmation test_cancellation test_invalid_name test_gh_failure; do
    set +e
    (set -e; "$test")
    result=$?
    set -e
    if [ "$result" -eq 0 ]; then
        printf 'PASS: %s\n' "$test"
    else
        printf 'FAIL: %s\n' "$test" >&2
        failures=$((failures + 1))
    fi
done
[ "$failures" -eq 0 ]
