#!/usr/bin/env sh

set -eu

# ============ Constants

# Use a secure temporary directory instead of risking user's $HOME/.ssh
SSH_PATH="$(mktemp -d)"
REMOTE_NAME="mirror"
CREDENTIAL_HELPER=""

# Normalize inputs
OPT_DRY_RUN=$(echo "${INPUT_DRY_RUN:-false}" | tr '[:upper:]' '[:lower:]')
OPT_DISABLE_FORCE_PUSH=$(echo "${INPUT_DISABLE_FORCE_PUSH:-false}" | tr '[:upper:]' '[:lower:]')
OPT_STRICT_HOST_KEY_CHECKING=$(echo "${INPUT_SSH_STRICT_HOST_KEY_CHECKING:-true}" | tr '[:upper:]' '[:lower:]')

# ============ Helpers

log_info() {
  echo "INFO: $1"
}

log_error() {
  echo "ERROR: $1" >&2
}

die() {
  error_msg="$1"
  log_error "$error_msg"
  exit 1
}

cleanup() {
  log_info "Cleaning up credentials and keys..."
  if [ -n "${SSH_PATH:-}" ] && [ -d "$SSH_PATH" ]; then
    rm -rf "$SSH_PATH"
  fi
}

# ============ Core logic

validate_inputs() {
  if [ -n "${INPUT_SSH_PRIVATE_KEY:-}" ]; then
    # SSH mode - must NOT have HTTPS credentials
    if [ -n "${INPUT_GIT_USERNAME:-}" ] || [ -n "${INPUT_GIT_TOKEN:-}" ]; then
      die "Option ssh_private_key is mutually exclusive with git_username and git_token."
    fi
  else
    # HTTPS mode - must have both username and token
    if [ -z "${INPUT_GIT_USERNAME:-}" ] || [ -z "${INPUT_GIT_TOKEN:-}" ]; then
      die "You must provide either ssh_private_key, OR both git_username and git_token for HTTPS mirroring."
    fi
  fi
}

setup_workspace() {
  # Fix CVE-2022-24765 false positive for GitHub Actions runner
  git config --global --add safe.directory '*'
}

setup_ssh() {
  # Skip if no SSH key is provided
  if [ -z "${INPUT_SSH_PRIVATE_KEY:-}" ]; then
    return 0
  fi

  log_info "Setting up SSH private key..."
  chmod 700 "$SSH_PATH"

  printf "%s\n" "$INPUT_SSH_PRIVATE_KEY" >"$SSH_PATH/id_ed25519"
  chmod 600 "$SSH_PATH/id_ed25519"

  if [ -n "${INPUT_SSH_KNOWN_HOSTS:-}" ]; then
    log_info "Setting up SSH known hosts..."
    printf "%s\n" "$INPUT_SSH_KNOWN_HOSTS" >"$SSH_PATH/known_hosts"
    chmod 600 "$SSH_PATH/known_hosts"

    export GIT_SSH_COMMAND="ssh -i $SSH_PATH/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=$SSH_PATH/known_hosts -o StrictHostKeyChecking=yes"

  elif [ "$OPT_STRICT_HOST_KEY_CHECKING" = "false" ]; then
    log_info "Strict host key checking disabled (Warning: less secure)."
    export GIT_SSH_COMMAND="ssh -i $SSH_PATH/id_ed25519 -o IdentitiesOnly=yes -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no"

  else
    die "Strict host key checking is enabled but no known_hosts file was provided."
  fi
}

setup_https() {
  # Skip if SSH key IS provided
  if [ -n "${INPUT_SSH_PRIVATE_KEY:-}" ]; then
    return 0
  fi

  log_info "Setting up HTTPS credentials..."

  # shellcheck disable=SC2016
  # We intentionally use single quotes so the variables are evaluated dynamically
  # by Git in memory, keeping the plaintext token off the disk.
  CREDENTIAL_HELPER='!f() { printf "username=%s\n" "$INPUT_GIT_USERNAME"; printf "password=%s\n" "$INPUT_GIT_TOKEN"; }; f'
}

git_with_remote() {
  if [ -n "$CREDENTIAL_HELPER" ]; then
    git -c "remote.$REMOTE_NAME.url=$INPUT_TARGET_REPO" \
      -c credential.helper= \
      -c "credential.helper=$CREDENTIAL_HELPER" "$@"
  else
    git -c "remote.$REMOTE_NAME.url=$INPUT_TARGET_REPO" "$@"
  fi
}

push_lfs() {
  if ! git lfs ls-files 2>/dev/null | grep -q .; then
    log_info "No LFS files detected, skipping LFS phase."
    return 0
  fi

  if [ "$OPT_DRY_RUN" = "true" ]; then
    log_info "Dry run enabled: Skipping LFS push."
  else
    log_info "Fetching all LFS objects from source..."
    git lfs fetch --all origin

    log_info "Pushing LFS objects to mirror..."
    git_with_remote lfs push "$REMOTE_NAME" --all
  fi
}

push_refs() {
  PUSH_ARGS=""

  if [ "$OPT_DRY_RUN" = "true" ]; then
    log_info "DRY RUN ENABLED: No data will actually be pushed."
    PUSH_ARGS="--dry-run"
  fi

  # Uses refs/remotes/origin/* because actions/checkout maps remote branches here,
  # Branches do not have the '+' prefix, so they will reject rewinds unless --force is used
  REFSPEC_BRANCHES="refs/remotes/origin/*:refs/heads/*"

  if [ "$OPT_DISABLE_FORCE_PUSH" = "true" ]; then
    SOURCE_BRANCH="${INPUT_BRANCH:-}"
    if [ -z "$SOURCE_BRANCH" ]; then
      SOURCE_BRANCH="${GITHUB_REF_NAME:-}"
      if [ "${GITHUB_REF_TYPE:-branch}" != "branch" ] || [ -z "$SOURCE_BRANCH" ]; then
        die "Force-push-disabled mode requires a branch-triggered workflow or an explicit branch input."
      fi
    fi

    if ! git check-ref-format "refs/heads/$SOURCE_BRANCH"; then
      die "Invalid branch name '$SOURCE_BRANCH'."
    fi

    REFSPEC_BRANCHES="refs/remotes/origin/$SOURCE_BRANCH:refs/heads/$SOURCE_BRANCH"
    if ! git show-ref --verify --quiet "refs/remotes/origin/$SOURCE_BRANCH"; then
      die "Source branch '$SOURCE_BRANCH' was not found in refs/remotes/origin."
    fi

    log_info "FORCE PUSH DISABLED: Pushing workflow branch securely and tags forcefully..."

    # The '+' forces tag updates (like floating v1, v2) safely
    REFSPEC_TAGS="+refs/tags/*:refs/tags/*"

    # shellcheck disable=SC2086
    git_with_remote push "$REMOTE_NAME" $PUSH_ARGS "$REFSPEC_BRANCHES" "$REFSPEC_TAGS"
  else
    log_info "FORCE PUSH ENABLED: Performing an exact mirror..."

    REFSPEC_TAGS="refs/tags/*:refs/tags/*"

    # shellcheck disable=SC2086
    git_with_remote push "$REMOTE_NAME" $PUSH_ARGS --force --prune "$REFSPEC_BRANCHES" "$REFSPEC_TAGS"
  fi
}

# ============ Main

main() {
  trap cleanup EXIT

  log_info "Running Git Mirror v1.4.3 (HOME=$HOME)"

  validate_inputs
  setup_workspace
  setup_ssh
  setup_https
  push_lfs
  push_refs

  log_info "Mirror completed successfully."
}

main
