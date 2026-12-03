#!/usr/bin/env sh

set -eu

ROOT_DIR=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d)
FAKE_BIN="$TEST_ROOT/bin"
PUSH_LOG="$TEST_ROOT/push-args"
CONFIG_LOG="$TEST_ROOT/git-config-args"
LFS_LOG="$TEST_ROOT/lfs-commands"
REAL_GIT=$(command -v git)

mkdir -p "$FAKE_BIN"
trap 'rm -rf "$TEST_ROOT"' EXIT

cat >"$FAKE_BIN/git" <<'EOF'
#!/usr/bin/env sh

while [ "$#" -gt 0 ]; do
  case "$1" in
    -c)
      printf '%s\n' "$2" >>"$GIT_CONFIG_LOG"
      shift 2
      ;;
    *)
      break
      ;;
  esac
done

case "$1" in
  check-ref-format)
    exec "$REAL_GIT" "$@"
    ;;
  show-ref)
    [ "${TEST_REF_EXISTS:-true}" = "true" ]
    ;;
  lfs)
    shift
    case "$1" in
      ls-files)
        printf 'oid *sample.bin\n'
        ;;
      fetch|push)
        printf 'lfs %s\n' "$*" >>"$GIT_LFS_LOG"
        ;;
    esac
    ;;
  push)
    shift
    printf '%s\n' "$@" >>"$GIT_PUSH_LOG"
    ;;
  remote)
    exit 90
    ;;
  *)
    exit 0
    ;;
esac
EOF
chmod +x "$FAKE_BIN/git"

fail() {
  fail_msg="$1"
  printf 'FAIL: %s\n' "$fail_msg" >&2
  exit 1
}

assert_has() {
  assert_arg="$1"
  grep -F -x -e "$assert_arg" "$PUSH_LOG" >/dev/null || fail "push args missing: $assert_arg"
}

assert_lacks() {
  assert_arg="$1"
  if grep -F -x -e "$assert_arg" "$PUSH_LOG" >/dev/null; then
    fail "unexpected push arg: $assert_arg"
  fi
}

assert_config_has() {
  grep -F -e "$1" "$CONFIG_LOG" >/dev/null || fail "Git config missing: $1"
}

run_action() {
  disable_force_push="$1"
  branch="$2"
  dry_run="$3"
  github_ref_name="$4"
  github_ref_type="$5"
  ref_exists="$6"

  : >"$PUSH_LOG"
  : >"$CONFIG_LOG"
  : >"$LFS_LOG"
  env \
    "PATH=$FAKE_BIN:$PATH" \
    "REAL_GIT=$REAL_GIT" \
    "GIT_PUSH_LOG=$PUSH_LOG" \
    "GIT_CONFIG_LOG=$CONFIG_LOG" \
    "GIT_LFS_LOG=$LFS_LOG" \
    "TEST_REF_EXISTS=$ref_exists" \
    INPUT_TARGET_REPO=local-test-target \
    INPUT_GIT_USERNAME=test-user \
    INPUT_GIT_TOKEN=test-token \
    "INPUT_DISABLE_FORCE_PUSH=$disable_force_push" \
    "INPUT_BRANCH=$branch" \
    "INPUT_DRY_RUN=$dry_run" \
    "GITHUB_REF_NAME=$github_ref_name" \
    "GITHUB_REF_TYPE=$github_ref_type" \
    sh "$ROOT_DIR/entrypoint.sh" >/dev/null
}

run_action true "" false next branch true
assert_config_has remote.mirror.url=local-test-target
assert_config_has 'credential.helper=!f()'
grep -F -x 'lfs fetch --all origin' "$LFS_LOG" >/dev/null || fail "missing source LFS fetch"
grep -F -x 'lfs push mirror --all' "$LFS_LOG" >/dev/null || fail "missing mirror LFS push"
FETCH_LINE=$(grep -n -F 'lfs fetch --all origin' "$LFS_LOG" | cut -d: -f1)
PUSH_LFS_LINE=$(grep -n -F 'lfs push mirror --all' "$LFS_LOG" | cut -d: -f1)
[ "$FETCH_LINE" -lt "$PUSH_LFS_LINE" ] || fail "LFS objects were pushed before fetching"
assert_has refs/remotes/origin/next:refs/heads/next
assert_has +refs/tags/*:refs/tags/*
assert_lacks refs/remotes/origin/*:refs/heads/*
assert_lacks --force
assert_lacks --prune
printf 'PASS: safe mode pushes only the workflow branch without pruning\n'

run_action true release/next true main branch true
assert_has refs/remotes/origin/release/next:refs/heads/release/next
assert_has --dry-run
assert_lacks --force
printf 'PASS: branch override and dry run are passed through\n'

run_action false "" false main branch true
assert_has refs/remotes/origin/*:refs/heads/*
assert_has refs/tags/*:refs/tags/*
assert_has --force
assert_has --prune
printf 'PASS: force mode retains exact-mirror push arguments\n'

if run_action true "bad..branch" false main branch true >/dev/null 2>&1; then
  fail "invalid branch name was accepted"
fi
if [ -s "$PUSH_LOG" ]; then
  fail "invalid branch name reached git push"
fi
printf 'PASS: invalid branch names are rejected before push\n'

if run_action true missing false main branch false >/dev/null 2>&1; then
  fail "missing source branch was accepted"
fi
if [ -s "$PUSH_LOG" ]; then
  fail "missing source branch reached git push"
fi
printf 'PASS: missing source branches are rejected before push\n'
