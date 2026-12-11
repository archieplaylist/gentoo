#!/usr/bin/env bash
# tests/run_tests.sh - Automated test runner for Gentoo Linux Installer

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${TESTS_DIR}/.." && pwd)"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
    local expected="$1"
    local actual="$2"
    local msg="${3:-values should match}"
    if [[ "${expected}" == "${actual}" ]]; then
        PASS_COUNT=$(( PASS_COUNT + 1 ))
        printf '  [PASS] %s\n' "${msg}"
    else
        FAIL_COUNT=$(( FAIL_COUNT + 1 ))
        printf '  [FAIL] %s\n         expected: %q\n         actual  : %q\n' "${msg}" "${expected}" "${actual}" >&2
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="${3:-output should contain substring}"
    if [[ "${haystack}" == *"${needle}"* ]]; then
        PASS_COUNT=$(( PASS_COUNT + 1 ))
        printf '  [PASS] %s\n' "${msg}"
    else
        FAIL_COUNT=$(( FAIL_COUNT + 1 ))
        printf '  [FAIL] %s\n         missing: %q\n' "${msg}" "${needle}" >&2
    fi
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="${3:-output should not contain substring}"
    if [[ "${haystack}" != *"${needle}"* ]]; then
        PASS_COUNT=$(( PASS_COUNT + 1 ))
        printf '  [PASS] %s\n' "${msg}"
    else
        FAIL_COUNT=$(( FAIL_COUNT + 1 ))
        printf '  [FAIL] %s\n         unexpectedly found: %q\n' "${msg}" "${needle}" >&2
    fi
}

assert_ok() {
    local msg="$1"
    shift
    if "$@"; then
        PASS_COUNT=$(( PASS_COUNT + 1 ))
        printf '  [PASS] %s\n' "${msg}"
    else
        FAIL_COUNT=$(( FAIL_COUNT + 1 ))
        printf '  [FAIL] %s (command returned non-zero)\n' "${msg}" >&2
    fi
}

assert_fail() {
    local msg="$1"
    shift
    if ! "$@"; then
        PASS_COUNT=$(( PASS_COUNT + 1 ))
        printf '  [PASS] %s\n' "${msg}"
    else
        FAIL_COUNT=$(( FAIL_COUNT + 1 ))
        printf '  [FAIL] %s (command unexpectedly succeeded)\n' "${msg}" >&2
    fi
}

export REPO_DIR

# 1. Bash syntax check on all scripts
printf '==> Syntax check (bash -n)\n'
for f in "${REPO_DIR}/gentoo-install.sh" "${REPO_DIR}"/lib/*.sh "${REPO_DIR}"/steps/*.sh "${REPO_DIR}"/tests/*.sh "${REPO_DIR}"/scripts/*.sh "${REPO_DIR}/gpkg/install.sh" "${REPO_DIR}/gsvc/install.sh" "${REPO_DIR}"/assets/scripts/*; do
    assert_ok "bash -n $(basename "${f}")" bash -n "${f}"
done

# 2. Run test suites
# shellcheck source=tests/test_validate.sh
source "${TESTS_DIR}/test_validate.sh"
# shellcheck source=tests/test_generators.sh
source "${TESTS_DIR}/test_generators.sh"
# shellcheck source=tests/test_dryrun.sh
source "${TESTS_DIR}/test_dryrun.sh"

# 3. Run gpkg and gsvc Python unit tests if python3 is available
if command -v python3 >/dev/null 2>&1; then
    printf '\n==> Running gpkg Python unit tests\n'
    assert_ok "python3 -m unittest discover -s gpkg/tests" \
        python3 -m unittest discover -s "${REPO_DIR}/gpkg/tests"
    printf '\n==> Running gsvc Python unit tests\n'
    assert_ok "python3 -m unittest discover -s gsvc/tests" \
        python3 -m unittest discover -s "${REPO_DIR}/gsvc/tests"
fi

printf '\n========================================\n'
printf 'Test Summary: %d passed, %d failed\n' "${PASS_COUNT}" "${FAIL_COUNT}"
printf '========================================\n'

(( FAIL_COUNT == 0 ))
