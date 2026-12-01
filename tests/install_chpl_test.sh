#!/usr/bin/env bash
# Mock functions are called indirectly by the installer.
# shellcheck disable=SC2329
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/install_chpl.sh"

unset SETUP_CHPL_RETRIES
test_file=$(mktemp)
test_dir=$(mktemp -d)
test_brew_prefix="$test_dir/chapel prefix"
mkdir -p "$test_brew_prefix/bin"
cleanup() {
  rm -f "$test_file" "$test_dir/chpl env" "$test_dir/github env" \
    "$test_dir/github-path" "$test_dir/github output" "$test_dir/brew.log" \
    "$test_dir/inherited-env" "$test_dir/arch-error" "$test_dir/output-error" \
    "$test_dir/output-bin/chpl" "$test_dir/output-bin/chpldoc" \
    "$test_dir/output-bin/chplcheck" "$test_dir/output-bin/mason" \
    "$test_brew_prefix/bin/chpl" "$test_brew_prefix/bin/chpldoc" \
    "$test_brew_prefix/bin/chplcheck" "$test_brew_prefix/bin/mason"
  rmdir "$test_dir/output-bin" "$test_brew_prefix/bin" "$test_brew_prefix" "$test_dir"
}
trap cleanup EXIT

test_retry_success() (
  local calls=0 delays=""
  sleep() { delays="$delays $1"; }
  flaky() {
    calls=$((calls + 1))
    [ "$calls" -eq 3 ]
  }

  retry flaky
  [ "$calls" -eq 3 ]
  [ "$delays" = " 5 10" ]
)

test_retry_failure() (
  local calls=0 status=0 delays=""
  sleep() { delays="$delays $1"; }
  failing() {
    calls=$((calls + 1))
    return 42
  }

  if retry failing; then
    echo "Expected retry exhaustion" >&2
    exit 1
  else
    status=$?
  fi
  [ "$status" -eq 42 ]
  [ "$calls" -eq 3 ]
  [ "$delays" = " 5 10" ]

  calls=0
  delays=""
  failing() {
    calls=$((calls + 1))
    return 127
  }
  if retry failing; then
    exit 1
  else
    status=$?
  fi
  [ "$status" -eq 127 ]
  [ "$calls" -eq 1 ]
  [ -z "$delays" ]
)

test_retry_configuration() (
  local calls=0 delays="" status=0 SETUP_CHPL_RETRIES=0
  sleep() { delays="$delays $1"; }
  flaky() {
    calls=$((calls + 1))
    [ "$calls" -eq 5 ]
  }

  if retry flaky; then
    echo "Expected failure with retries disabled" >&2
    exit 1
  else
    status=$?
  fi
  [ "$status" -eq 1 ]
  [ "$calls" -eq 1 ]
  [ -z "$delays" ]

  SETUP_CHPL_RETRIES=4
  calls=0
  retry flaky
  [ "$calls" -eq 5 ]
  [ "$delays" = " 5 10 20 40" ]

  SETUP_CHPL_RETRIES=010
  calls=0
  delays=""
  failing() {
    calls=$((calls + 1))
    return 42
  }
  if retry failing; then
    echo "Expected failure after maximum retries" >&2
    exit 1
  else
    status=$?
  fi
  [ "$status" -eq 42 ]
  [ "$calls" -eq 11 ]
  [ "$delays" = " 5 10 20 40 80 160 320 640 1280 2560" ]
)

test_invalid_retry_configuration() (
  local value calls=0 SETUP_CHPL_RETRIES error
  operation() { calls=$((calls + 1)); }

  for value in "" -1 11 1.5 abc '1+1'; do
    SETUP_CHPL_RETRIES=$value
    if retry operation 2> "$test_file"; then
      echo "Expected invalid retry count to fail: $value" >&2
      exit 1
    fi
    [ "$calls" -eq 0 ]
    grep -q "Error: retries must be a whole number between 0 and 10" "$test_file"
  done

  SETUP_CHPL_RETRIES=11
  : > "$test_file"
  determine_os() {
    echo called >> "$test_file"
    echo el10
  }
  if error=$(install_chpl latest none clang 2>&1); then
    echo "Expected installation to reject invalid retries" >&2
    exit 1
  fi
  [[ $error == *"Error: retries must be a whole number between 0 and 10"* ]]
  [ ! -s "$test_file" ]
)

test_environment_file_failure() (
  mktemp() { return 1; }
  if set_chpl_env_vars latest none llvm 2> "$test_file"; then
    echo "Expected environment file creation to fail" >&2
    exit 1
  fi
  grep -q "Error: failed to create Chapel environment file" "$test_file"

  mktemp() { printf '%s\n' "$test_dir/missing/chpl-env"; }
  if set_chpl_env_vars latest none llvm 2> "$test_file"; then
    echo "Expected environment file write to fail" >&2
    exit 1
  fi
  grep -q "Error: failed to write Chapel environment file" "$test_file"
)

test_os_detection() (
  local config id version expected output
  for config in \
    ubuntu:22.04:ubuntu22 ubuntu:24.04:ubuntu24 ubuntu:26.04:ubuntu26 ubuntu:28.04:ubuntu28 \
    rocky:10.1:el10 almalinux:11.2:el11 rhel:12:el12; do
    IFS=: read -r id version expected <<< "$config"
    [ "$(os_suffix_from_release "$id" "$version")" = "$expected" ]
  done

  for version in "" 26beta 26. 26.x; do
    if output=$(os_suffix_from_release ubuntu "$version" 2> "$test_file"); then
      echo "Expected invalid OS version to fail: $version" >&2
      exit 1
    fi
    [ -z "$output" ]
    grep -q "Error: invalid OS version: ubuntu-$version" "$test_file"
  done

  if output=$(os_suffix_from_release unsupported 1 2> "$test_file"); then
    echo "Expected unknown OS to fail" >&2
    exit 1
  fi
  [ -z "$output" ]
  [ "$(cat "$test_file")" = "Error: unknown OS: unsupported-1" ]

  determine_os() { os_suffix_from_release rhel invalid; }
  validate_args() { echo "unexpected validation" >&2; return 1; }
  if output=$(install_chpl latest none llvm 2> "$test_file"); then
    echo "Expected installation to reject invalid OS version" >&2
    exit 1
  fi
  [ -z "$output" ]
  [ "$(cat "$test_file")" = "Error: invalid OS version: rhel-invalid" ]
)

test_errors_on_stderr() (
  local config version comm backend message output suffix
  get_chapel_versions() { printf '2.0.0\n2.4.0\n2.8.0\n'; }
  for config in \
    'nightly|none|llvm|nightly builds not yet implemented' \
    '9.0.0|none|llvm|does not exist' \
    '2.0.0|none|llvm|less than minimum supported version' \
    '2.8.0|gasnet-smp|llvm|gasnet-smp not yet supported' \
    '2.8.0|invalid|llvm|unsupported Chapel communication layer' \
    '2.8.0|none|gnu|gnu backend not yet supported' \
    '2.8.0|none|invalid|unsupported Chapel backend compiler' \
    '2.4.0|none|clang|only llvm backend is supported' \
    '2.4.0|gasnet-udp|llvm|only none communication layer is supported'; do
    IFS='|' read -r version comm backend message <<< "$config"
    if output=$(validate_args "$version" "$comm" "$backend" 2> "$test_file"); then
      echo "Expected invalid configuration to fail: $config" >&2
      exit 1
    fi
    [ -z "$output" ]
    grep -Fq "$message" "$test_file"
  done

  for config in determine_pkg_suffix determine_arch_suffix package_install; do
    if output=$("$config" invalid unused 2> "$test_file"); then
      echo "Expected $config to reject an invalid OS suffix" >&2
      exit 1
    fi
    [ -z "$output" ]
    grep -Fq "Error: unknown OS suffix: invalid" "$test_file"
  done

  uname() { echo mips64; }
  for suffix in ubuntu26 el11; do
    if output=$(determine_arch_suffix "$suffix" 2> "$test_file"); then
      echo "Expected $suffix to reject an unsupported architecture" >&2
      exit 1
    fi
    [ -z "$output" ]
    grep -Fq "Error: unsupported architecture: mips64" "$test_file"
  done
)

test_version_lookup() (
  printf '0\n' > "$test_file"
  sleep() { :; }
  git() {
    local calls
    calls=$(cat "$test_file")
    calls=$((calls + 1))
    printf '%s\n' "$calls" > "$test_file"
    if [ "$calls" -eq 1 ]; then
      printf 'hash\trefs/tags/99.0.0\n'
      echo "Simulated network failure" >&2
      return 128
    fi
    printf 'hash\trefs/tags/2.6.0\nhash\trefs/tags/2.8.0\n'
  }

  validate_args latest none clang
  [ "$CHPL_REAL_VERSION" = "2.8.0" ]
  [ "$(cat "$test_file")" -eq 2 ]

  git() { return 128; }
  if (validate_args latest none clang) 2> "$test_file"; then
    echo "Expected version lookup failure" >&2
    exit 1
  fi
  grep -q "Error: failed to fetch Chapel versions" "$test_file"
)

test_package_install() (
  local calls=0
  sleep() { :; }
  mysudo() {
    calls=$((calls + 1))
    echo "$*" >> "$test_file"
    [ "$calls" -ge 3 ]
  }

  : > "$test_file"
  package_install el10 git
  [ "$calls" -eq 3 ]
  [ "$(cat "$test_file")" = $'dnf install -y git\ndnf install -y git\ndnf install -y git' ]

  calls=0
  : > "$test_file"
  package_install ubuntu24 git
  [ "$calls" -eq 4 ]
  [ "$(cat "$test_file")" = $'apt-get -o APT::Update::Error-Mode=any update\napt-get -o APT::Update::Error-Mode=any update\napt-get -o APT::Update::Error-Mode=any update\napt-get install -y git' ]

  local SETUP_CHPL_RETRIES=0
  calls=0
  : > "$test_file"
  if (package_install ubuntu24 git); then
    echo "Expected package update failure" >&2
    exit 1
  fi
  [ "$(cat "$test_file")" = 'apt-get -o APT::Update::Error-Mode=any update' ]
)

test_install() (
  local download_status=0 SETUP_CHPL_RETRIES=2
  sleep() { :; }
  command() {
    if [ "$1" = "-v" ] && [ "$2" = "git" ]; then
      return 1
    fi
    builtin command "$@"
  }
  determine_os() { echo el10; }
  determine_pkg_suffix() { echo rpm; }
  determine_arch_suffix() { echo x86_64; }
  package_install() { echo "package:$2" >> "$test_file"; }
  validate_args() {
    echo validate >> "$test_file"
    export CHPL_REAL_VERSION=2.8.0
  }
  set_chpl_env_vars() { :; }
  set_github_env() { echo env >> "$test_file"; }
  set_github_output() { echo output >> "$test_file"; }
  curl() {
    echo download >> "$test_file"
    return "$download_status"
  }

  : > "$test_file"
  install_chpl latest none clang
  [ "$(cat "$test_file")" = $'package:git\nvalidate\npackage:curl\ndownload\npackage:./chapel-2.8.0-1.el10.x86_64.rpm\nenv\noutput' ]

  : > "$test_file"
  install_chpl latest gasnet-udp clang
  [ "$(cat "$test_file")" = $'package:git\nvalidate\npackage:curl\ndownload\npackage:./chapel-2.8.0-1.el10.x86_64.rpm\nenv\noutput' ]

  : > "$test_file"
  download_status=22
  SETUP_CHPL_RETRIES=1
  if (install_chpl latest none clang); then
    echo "Expected download failure" >&2
    exit 1
  fi
  [ "$(cat "$test_file")" = $'package:git\nvalidate\npackage:curl\ndownload\ndownload' ]

  determine_arch_suffix() { echo "Error: unsupported architecture" >&2; return 1; }
  : > "$test_file"
  if (install_chpl latest none clang) 2> "$test_dir/arch-error"; then
    echo "Expected architecture detection failure" >&2
    exit 1
  fi
  [ "$(cat "$test_file")" = $'package:git\nvalidate\npackage:curl' ]
  [ "$(cat "$test_dir/arch-error")" = "Error: unsupported architecture" ]

  set_chpl_env_vars() { echo "environment failure" >&2; return 1; }
  : > "$test_file"
  if (install_chpl latest none clang) 2> "$test_dir/arch-error"; then
    echo "Expected environment setup failure" >&2
    exit 1
  fi
  [ "$(cat "$test_file")" = $'package:git\nvalidate' ]
  [ "$(cat "$test_dir/arch-error")" = "environment failure" ]
)

test_github_output_path_lookup() (
  local fake_bin="$test_dir/output-bin"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/chpl" <<'EOF'
#!/bin/sh
printf '/fake/chapel/home\n'
EOF
  chmod +x "$fake_bin/chpl"
  for tool in chpldoc chplcheck mason; do
    ln -s chpl "$fake_bin/$tool"
  done

  : > "$test_file"
  GITHUB_OUTPUT="$test_file" PATH="$fake_bin" set_github_output latest none llvm
  [ "$(cat "$test_file")" = "$(printf 'chpl=%s/chpl\nchpldoc=%s/chpldoc\nchplcheck=%s/chplcheck\nmason=%s/mason\nchpl_home=/fake/chapel/home' \
    "$fake_bin" "$fake_bin" "$fake_bin" "$fake_bin")" ]

  rm "$fake_bin/chplcheck"
  : > "$test_file"
  if GITHUB_OUTPUT="$test_file" PATH="$fake_bin" \
    set_github_output latest none llvm 2> "$test_dir/output-error"; then
    echo "Expected missing Chapel tool to fail" >&2
    exit 1
  fi
  grep -q "Error: chplcheck not found on PATH" "$test_dir/output-error"
  [ ! -s "$test_file" ]
)

test_macos_install() (
  local original_path=$PATH config comm backend expected_env expected_output
  local brew_available=1 git_available=1 brew_status=0 prefix_status=0
  export GITHUB_ENV="$test_dir/github env"
  export GITHUB_PATH="$test_dir/github-path"
  export GITHUB_OUTPUT="$test_dir/github output"
  export FAKE_CHPL_VERSION=2.8.0
  export FAKE_CHPL_HOME="$test_brew_prefix/libexec"
  export FAKE_CHPL_ENV_LOG="$test_dir/inherited-env"

  cat > "$test_brew_prefix/bin/chpl" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --version)
    printf 'chpl:%s:%s:%s\n' "${CHPL_COMM-}" "${CHPL_COMM_SUBSTRATE-}" "${CHPL_TARGET_COMPILER-}" >> "$FAKE_CHPL_ENV_LOG"
    printf 'chpl version %s\n  built with LLVM\n' "$FAKE_CHPL_VERSION"
    ;;
  --print-chpl-home) printf '%s\n' "$FAKE_CHPL_HOME" ;;
  *) echo "Unexpected chpl invocation: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "$test_brew_prefix/bin/chpl"
  ln -s chpl "$test_brew_prefix/bin/chpldoc"
  ln -s chpl "$test_brew_prefix/bin/chplcheck"
  ln -s chpl "$test_brew_prefix/bin/mason"

  determine_os() { echo darwin; }
  get_chapel_versions() { printf '2.7.0\n2.8.0\n'; }
  mktemp() { printf '%s\n' "$test_dir/chpl env"; }
  sleep() { :; }
  command() {
    if [ "$1" = "-v" ] && [ "$2" = "brew" ]; then
      [ "$brew_available" -eq 1 ]
    elif [ "$1" = "-v" ] && [ "$2" = "git" ]; then
      [ "$git_available" -eq 1 ]
    else
      builtin command "$@"
    fi
  }
  brew() {
    echo "$*" >> "$test_dir/brew.log"
    case "$*" in
      "install git") return 0 ;;
      "install chapel")
        printf 'brew:%s:%s:%s\n' "${CHPL_COMM-}" "${CHPL_COMM_SUBSTRATE-}" "${CHPL_TARGET_COMPILER-}" >> "$FAKE_CHPL_ENV_LOG"
        return "$brew_status"
        ;;
      "--prefix chapel")
        [ "$prefix_status" -eq 0 ] || return "$prefix_status"
        printf '%s\n' "$test_brew_prefix"
        ;;
      *) echo "Unexpected brew invocation: $*" >&2; return 1 ;;
    esac
  }

  for config in none:llvm none:clang gasnet-udp:llvm; do
    comm=${config%%:*}
    backend=${config#*:}
    export PATH="$original_path"
    export CHPL_COMM=existing-comm CHPL_COMM_SUBSTRATE=existing-substrate CHPL_TARGET_COMPILER=existing-compiler
    : > "$test_dir/chpl env"
    : > "$GITHUB_ENV"
    : > "$GITHUB_PATH"
    : > "$GITHUB_OUTPUT"
    : > "$test_dir/brew.log"
    : > "$FAKE_CHPL_ENV_LOG"

    install_chpl latest "$comm" "$backend"
    [ "$(cat "$test_dir/brew.log")" = $'install chapel\n--prefix chapel' ]
    [ "$(cat "$FAKE_CHPL_ENV_LOG")" = $'brew:existing-comm:existing-substrate:existing-compiler\nchpl:existing-comm:existing-substrate:existing-compiler' ]
    [ "$PATH" = "$test_brew_prefix/bin:$original_path" ]
    [ "$(cat "$GITHUB_PATH")" = "$test_brew_prefix/bin" ]
    [ "$CHPL_TARGET_COMPILER" = "$backend" ]
    if [ "$comm" = none ]; then
      expected_env=$(printf 'CHPL_COMM=none\nCHPL_TARGET_COMPILER=%s' "$backend")
      [ "$CHPL_COMM" = none ]
    else
      expected_env=$(printf 'CHPL_COMM=gasnet\nCHPL_COMM_SUBSTRATE=udp\nCHPL_TARGET_COMPILER=%s' "$backend")
      [ "$CHPL_COMM" = gasnet ]
      [ "$CHPL_COMM_SUBSTRATE" = udp ]
    fi
    [ "$(cat "$GITHUB_ENV")" = "$expected_env" ]
    expected_output=$(printf 'chpl=%s/bin/chpl\nchpldoc=%s/bin/chpldoc\nchplcheck=%s/bin/chplcheck\nmason=%s/bin/mason\nchpl_home=%s/libexec' \
      "$test_brew_prefix" "$test_brew_prefix" "$test_brew_prefix" "$test_brew_prefix" "$test_brew_prefix")
    [ "$(cat "$GITHUB_OUTPUT")" = "$expected_output" ]
  done

  git_available=0
  : > "$test_dir/chpl env"
  : > "$test_dir/brew.log"
  install_chpl latest none llvm
  [ "$(cat "$test_dir/brew.log")" = $'install git\ninstall chapel\n--prefix chapel' ]
  git_available=1

  : > "$test_dir/brew.log"
  if (install_chpl 2.8.0 none llvm) > "$test_file" 2>&1; then
    echo "Expected macOS version rejection" >&2
    exit 1
  fi
  grep -q "macOS only supports the latest Chapel version" "$test_file"
  [ ! -s "$test_dir/brew.log" ]

  if (install_chpl latest gasnet-udp clang) > "$test_file" 2>&1; then
    echo "Expected macOS gasnet-udp/clang rejection" >&2
    exit 1
  fi
  grep -q "gasnet-udp with the clang backend is not supported on macOS" "$test_file"
  [ ! -s "$test_dir/brew.log" ]

  brew_available=0
  if (install_chpl latest none llvm) > "$test_file" 2>&1; then
    echo "Expected missing Homebrew failure" >&2
    exit 1
  fi
  grep -q "Homebrew is required" "$test_file"
  [ ! -s "$test_dir/brew.log" ]
  brew_available=1

  : > "$GITHUB_ENV"
  : > "$GITHUB_PATH"
  : > "$GITHUB_OUTPUT"
  : > "$test_dir/chpl env"
  FAKE_CHPL_VERSION=2.7.0
  install_chpl latest none llvm > "$test_file" 2>&1
  grep -q "Warning: Homebrew has chpl version 2.7.0; expected Chapel 2.8.0" "$test_file"
  [ "$(cat "$GITHUB_ENV")" = $'CHPL_COMM=none\nCHPL_TARGET_COMPILER=llvm' ]
  [ "$(cat "$GITHUB_PATH")" = "$test_brew_prefix/bin" ]
  [ "$(cat "$GITHUB_OUTPUT")" = "$expected_output" ]
  FAKE_CHPL_VERSION=2.8.0

  : > "$GITHUB_ENV"
  : > "$GITHUB_PATH"
  : > "$GITHUB_OUTPUT"
  prefix_status=1
  if (install_chpl latest none llvm) > "$test_file" 2>&1; then
    echo "Expected Homebrew prefix failure" >&2
    exit 1
  fi
  grep -q "failed to determine the Homebrew Chapel prefix" "$test_file"
  [ ! -s "$GITHUB_ENV" ]
  [ ! -s "$GITHUB_PATH" ]
  [ ! -s "$GITHUB_OUTPUT" ]
  prefix_status=0

  brew_status=42
  : > "$test_dir/brew.log"
  if (install_chpl latest none llvm) > "$test_file" 2>&1; then
    echo "Expected Homebrew installation failure" >&2
    exit 1
  fi
  grep -q "brew failed after 3 attempt" "$test_file"
  [ "$(cat "$test_dir/brew.log")" = $'install chapel\ninstall chapel\ninstall chapel' ]
  [ ! -s "$GITHUB_ENV" ]
  [ ! -s "$GITHUB_PATH" ]
  [ ! -s "$GITHUB_OUTPUT" ]
)

test_retry_success
test_retry_failure
test_retry_configuration
test_invalid_retry_configuration
test_environment_file_failure
test_os_detection
test_errors_on_stderr
test_version_lookup
test_package_install
test_install
test_github_output_path_lookup
test_macos_install
echo "Installer tests passed"
