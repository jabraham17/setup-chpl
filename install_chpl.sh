#!/usr/bin/env bash
mysudo() {
  if [ "$(id -u)" -ne 0 ]; then
    sudo "$@"
  else
    "$@"
  fi
}

get_retry_count() {
  local value=${SETUP_CHPL_RETRIES-2}
  if [[ $value =~ ^0*([0-9]|10)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    echo "Error: retries must be a whole number between 0 and 10" >&2
    return 1
  fi
}

retry() {
  local attempt status delay=5 retries max_attempts
  retries=$(get_retry_count) || return 1
  max_attempts=$((retries + 1))
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if "$@"; then
      return 0
    else
      status=$?
    fi
    if [ "$attempt" -eq "$max_attempts" ] || [ "$status" -eq 126 ] || [ "$status" -eq 127 ]; then
      echo "Error: $1 failed after $attempt attempt(s) (exit code $status)" >&2
      return "$status"
    fi
    echo "Warning: $1 failed (exit code $status); retrying in ${delay}s (attempt $((attempt + 1))/$max_attempts)" >&2
    sleep "$delay"
    delay=$((delay * 2))
  done
}

get_chapel_versions() {
  local tags
  tags=$(git ls-remote --tags https://github.com/chapel-lang/chapel.git) || return $?
  printf '%s\n' "$tags" \
    | grep -oE 'refs/tags/[0-9]+\.[0-9]+\.[0-9]+$' \
    | sed 's|refs/tags/||' \
    | sort -t. -k1,1n -k2,2n -k3,3n \
    | uniq
}

# Returns 0 (true) if $1 >= $2, 1 (false) otherwise
version_ge() {
  local v1_major v1_minor v1_patch v2_major v2_minor v2_patch
  IFS='.' read -r v1_major v1_minor v1_patch <<< "$1"
  IFS='.' read -r v2_major v2_minor v2_patch <<< "$2"
  if [ "$v1_major" -gt "$v2_major" ]; then return 0; fi
  if [ "$v1_major" -lt "$v2_major" ]; then return 1; fi
  if [ "$v1_minor" -gt "$v2_minor" ]; then return 0; fi
  if [ "$v1_minor" -lt "$v2_minor" ]; then return 1; fi
  if [ "$v1_patch" -ge "$v2_patch" ]; then return 0; fi
  return 1
}

validate_args() {
  local chpl_version=$1
  local chpl_comm=$2
  local chpl_backend=$3

  export CHPL_USE_OLD_PACKAGES=0

  # Fetch all available versions from chapel-lang
  local all_versions
  if ! all_versions=$(retry get_chapel_versions) || [ -z "$all_versions" ]; then
    echo "Error: failed to fetch Chapel versions from chapel-lang" >&2
    exit 1
  fi

  case "$chpl_version" in
    latest)
      CHPL_REAL_VERSION=$(echo "$all_versions" | tail -1) || {
        echo "Error: failed to select the latest Chapel version" >&2
        return 1
      }
      export CHPL_REAL_VERSION
      ;;
    nightly)
      echo "Error: nightly builds not yet implemented" >&2
      exit 1
      ;;
    *)
      export CHPL_REAL_VERSION=$chpl_version
      ;;
  esac

  # Validate version exists on chapel-lang
  if ! echo "$all_versions" | grep -qx "$CHPL_REAL_VERSION"; then
    echo "Error: Chapel version $CHPL_REAL_VERSION does not exist on chapel-lang" >&2
    exit 1
  fi

  # Check minimum version
  if ! version_ge "$CHPL_REAL_VERSION" "2.1.0"; then
    echo "Error: Chapel version $CHPL_REAL_VERSION is less than minimum supported version 2.1.0" >&2
    exit 1
  fi

  # Versions < 2.6.0 use old package format
  if ! version_ge "$CHPL_REAL_VERSION" "2.6.0"; then
    export CHPL_USE_OLD_PACKAGES=1
  fi

  case "$chpl_comm" in
    none|gasnet-udp)
      ;;
    gasnet-smp)
      echo "Error: gasnet-smp not yet supported" >&2
      exit 1
      ;;
    *)
      echo "Error: unsupported Chapel communication layer: $chpl_comm" >&2
      exit 1
      ;;
  esac

  case "$chpl_backend" in
    clang|llvm)
      ;;
    gnu)
      echo "Error: gnu backend not yet supported" >&2
      exit 1
      ;;
    *)
      echo "Error: unsupported Chapel backend compiler: $chpl_backend" >&2
      exit 1
      ;;
  esac

  if [ $CHPL_USE_OLD_PACKAGES -eq 1 ] && [ "$chpl_backend" != "llvm" ]; then
    echo "Error: only llvm backend is supported for Chapel version $chpl_version" >&2
    exit 1
  fi
  if [ $CHPL_USE_OLD_PACKAGES -eq 1 ] && [ "$chpl_comm" != "none" ]; then
    echo "Error: only none communication layer is supported for Chapel version $chpl_version" >&2
    exit 1
  fi

}


os_suffix_from_release() {
  local id=$1 version=$2
  case "$id" in
    fedora) echo "fc${version}" ;;
    debian) echo "debian${version}" ;;
    ubuntu|rocky|almalinux|rhel)
      if [[ ! $version =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        echo "Error: invalid OS version: $id-$version" >&2
        return 1
      fi
      case "$id" in
        ubuntu) echo "ubuntu${version%%.*}" ;;
        *) echo "el${version%%.*}" ;;
      esac
      ;;
    *) echo "Error: unknown OS: $id-$version" >&2; return 1 ;;
  esac
}

determine_os() {
  if [[ "$OSTYPE" == "darwin"* ]]; then
    echo "darwin"
  elif [ -f /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    os_suffix_from_release "${ID-}" "${VERSION_ID-}"
  else
    echo "Error: unable to determine OS type" >&2
    return 1
  fi
}

determine_pkg_suffix() {
  local os_suffix=$1
  case "$os_suffix" in
    fc*|el*) echo "rpm" ;;
    debian*|ubuntu*) echo "deb" ;;
    *) echo "Error: unknown OS suffix: $os_suffix" >&2; exit 1 ;;
  esac
}
normalized_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo "x86_64" ;;
    aarch64|arm64) echo "aarch64" ;;
    *) echo "Error: unsupported architecture: $(uname -m)" >&2; exit 1 ;;
  esac
}
determine_arch_suffix() {
  local os_suffix=$1 arch

  case "$os_suffix" in
    fc*|el*) normalized_arch ;;
    debian*|ubuntu*)
      arch=$(normalized_arch) || return 1
      case "$arch" in
        x86_64) echo "amd64" ;;
        aarch64) echo "arm64" ;;
        *) echo "Error: unsupported architecture: $(uname -m)" >&2; exit 1 ;;
      esac
      ;;
    *) echo "Error: unknown OS suffix: $os_suffix" >&2; exit 1 ;;
  esac
}
package_install() {
  local os_suffix=$1
  local pkg_file=$2
  case "$os_suffix" in
    fc*|el*)
      retry mysudo dnf install -y "$pkg_file" || exit 1
      ;;
    debian*|ubuntu*)
      retry mysudo apt-get -o APT::Update::Error-Mode=any update || exit 1
      retry mysudo apt-get install -y "$pkg_file" || exit 1
      ;;
    darwin)
      retry brew install "$pkg_file" || exit 1
      ;;
    *) echo "Error: unknown OS suffix: $os_suffix" >&2; exit 1 ;;
  esac
}

install_chpl() {
  local chpl_version=$1
  local chpl_comm=$2
  local chpl_backend=$3

  get_retry_count >/dev/null || return 1

  OS_SUFFIX=$(determine_os) || return 1

  if [ "$OS_SUFFIX" = "darwin" ]; then
    if [ "$chpl_version" != "latest" ]; then
      echo "Error: macOS only supports the latest Chapel version" >&2
      exit 1
    fi
    if [ "$chpl_comm" = "gasnet-udp" ] && [ "$chpl_backend" = "clang" ]; then
      echo "Error: gasnet-udp with the clang backend is not supported on macOS" >&2
      exit 1
    fi
    if ! command -v brew >/dev/null 2>&1; then
      echo "Error: Homebrew is required to install Chapel on macOS" >&2
      exit 1
    fi
  fi

  if ! command -v git >/dev/null 2>&1; then
    package_install "$OS_SUFFIX" git
  fi

  validate_args "$chpl_version" "$chpl_comm" "$chpl_backend"

  if [ "$OS_SUFFIX" = "darwin" ]; then
    package_install "$OS_SUFFIX" chapel

    local brew_prefix installed_version
    if ! brew_prefix=$(brew --prefix chapel) || [ -z "$brew_prefix" ]; then
      echo "Error: failed to determine the Homebrew Chapel prefix" >&2
      exit 1
    fi
    if ! installed_version=$("$brew_prefix/bin/chpl" --version); then
      echo "Error: failed to run the Homebrew Chapel compiler" >&2
      exit 1
    fi
    installed_version=${installed_version%%$'\n'*}
    if [ "$installed_version" != "chpl version $CHPL_REAL_VERSION" ]; then
      echo "Warning: Homebrew has $installed_version; expected Chapel $CHPL_REAL_VERSION" >&2
    fi

    export PATH="$brew_prefix/bin:$PATH"
    echo "$brew_prefix/bin" >> "$GITHUB_PATH"
    set_chpl_env_vars "$chpl_version" "$chpl_comm" "$chpl_backend" || return 1
  else
    set_chpl_env_vars "$chpl_version" "$chpl_comm" "$chpl_backend" || return 1

    package_install "$OS_SUFFIX" curl

    local pkg_suffix arch_suffix
    pkg_suffix=$(determine_pkg_suffix "$OS_SUFFIX") || return 1
    arch_suffix=$(determine_arch_suffix "$OS_SUFFIX") || return 1
    local package_name=chapel-$CHPL_REAL_VERSION-1.$OS_SUFFIX.$arch_suffix.$pkg_suffix
    local package_url="https://github.com/chapel-lang/chapel/releases/download/$CHPL_REAL_VERSION/$package_name"
    if ! retry curl --fail --location --connect-timeout 30 --max-time 300 \
      "$package_url" -o "$package_name"; then
      echo "Error: failed to download Chapel package from $package_url, it may not exist" >&2
      exit 1
    fi
    package_install "$OS_SUFFIX" "./$package_name"
  fi

  set_github_env "$chpl_version" "$chpl_comm" "$chpl_backend"
  set_github_output "$chpl_version" "$chpl_comm" "$chpl_backend"
}

set_chpl_env_vars() {
  local chpl_version=$1
  local chpl_comm=$2
  local chpl_backend=$3
  local -a env_vars

  CHPL_ENV_VARS=$(mktemp) || {
    echo "Error: failed to create Chapel environment file" >&2
    return 1
  }
  export CHPL_ENV_VARS

  if [ "$chpl_comm" = "none" ]; then
    export CHPL_COMM=none
    env_vars=("CHPL_COMM=$CHPL_COMM")
  else
    local comm_substrate=${chpl_comm#gasnet-}
    export CHPL_COMM=gasnet CHPL_COMM_SUBSTRATE=$comm_substrate
    env_vars=("CHPL_COMM=$CHPL_COMM" "CHPL_COMM_SUBSTRATE=$CHPL_COMM_SUBSTRATE")
  fi
  export CHPL_TARGET_COMPILER=$chpl_backend
  env_vars+=("CHPL_TARGET_COMPILER=$CHPL_TARGET_COMPILER")
  printf '%s\n' "${env_vars[@]}" >> "$CHPL_ENV_VARS" || {
    echo "Error: failed to write Chapel environment file" >&2
    return 1
  }
}
set_github_env() {
  cat "$CHPL_ENV_VARS" >> "$GITHUB_ENV"
}
set_github_output() {
  local chpl_path chpldoc_path chplcheck_path mason_path chpl_home

  if ! chpl_path=$(command -v chpl); then
    echo "Error: chpl not found on PATH" >&2
    return 1
  fi
  if ! chpldoc_path=$(command -v chpldoc); then
    echo "Error: chpldoc not found on PATH" >&2
    return 1
  fi
  if ! chplcheck_path=$(command -v chplcheck); then
    echo "Error: chplcheck not found on PATH" >&2
    return 1
  fi
  if ! mason_path=$(command -v mason); then
    echo "Error: mason not found on PATH" >&2
    return 1
  fi
  if ! chpl_home=$("$chpl_path" --print-chpl-home); then
    echo "Error: failed to determine Chapel home" >&2
    return 1
  fi

  {
    echo "chpl=$chpl_path"
    echo "chpldoc=$chpldoc_path"
    echo "chplcheck=$chplcheck_path"
    echo "mason=$mason_path"
    echo "chpl_home=$chpl_home"
  } >> "$GITHUB_OUTPUT"
}
