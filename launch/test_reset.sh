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

test_preview_before_input() {
    : > "$GH_CALLS"
    : > "$RESET_OUTPUT"
    GH_RESULT=0 node --input-type=module - "$launch_dir/reset.sh" <<'NODE'
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';

const repo = 'example/fresh-todo';
const reset = spawn('sh', [process.argv[2], repo]);
function fail(message) {
    if (process.exitCode) return;
    console.error('FAIL: ' + message);
    process.exitCode = 1;
    reset.kill();
}
const timer = setTimeout(() => fail('reset did not complete the preview and confirmation exchange'), 5000);

let output = '';
let confirmed = false;
reset.stdout.setEncoding('utf8');
reset.stdout.on('data', chunk => {
    output += chunk;
    if (confirmed || !output.includes('Type yes to create it: ')) return;

    try {
        assert.equal(output,
            `Create empty private GitHub repository ${repo} using the current gh login.\nType yes to create it: `);
        assert.equal(readFileSync(process.env.GH_CALLS, 'utf8'), '');
        confirmed = true;
        reset.stdin.end('yes\n');
    } catch (error) {
        fail(error.message);
    }
});
reset.on('close', code => {
    clearTimeout(timer);
    if (!confirmed) fail('reset exited without printing its plan before input');
    else if (code !== 0) fail('confirmed reset exited with status ' + code);
});
NODE
}

test_cancellation() {
    for answer in no y 'yes ' ''; do
        run_reset "$answer
" 0 fresh-todo
        expect_status 1 'declined creation'
        expect_no_calls 'declined creation'
        expect_diagnostic 'Canceled. No repository created.'
    done
    for input in '' yes; do
        run_reset "$input" 0 fresh-todo
        expect_status 1 'end of input'
        expect_no_calls 'end of input'
        expect_diagnostic 'Canceled. No repository created.'
    done
}

test_invalid_name() {
    for repo in '' --public 'example/--public' '-org/repo' '/repo' 'org/' \
        'org/repo/extra' '.' 'org/..' 'org name/repo' 'org.name/repo' 'repo name'; do
        run_reset 'yes
' 0 "$repo"
        expect_status 2 'invalid name'
        expect_no_calls 'invalid name'
        expect_diagnostic 'Usage: launch/reset.sh [OWNER/]NAME'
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
for test in test_confirmation test_preview_before_input test_cancellation test_invalid_name test_gh_failure; do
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
