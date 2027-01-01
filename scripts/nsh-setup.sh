#!/usr/bin/env bash
# Installs NSH Setup, whose ISCC `nsh package --target windows` makes an installer with.
set -euo pipefail

REPOSITORY="huacnlee/nsh-setup"
requested="${NSH_SETUP_VERSION:-auto}"

fail() {
  echo "::error::setup-nsh: $*" >&2
  exit 1
}

case "$requested" in
  auto | false | none) exit 0 ;;
esac

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) asset="nsh-setup-linux-x86_64.tar.gz" ;;
  Darwin-arm64) asset="nsh-setup-macos-aarch64.tar.gz" ;;
  *) fail "NSH Setup has no build for $(uname -s) $(uname -m)" ;;
esac

curl_opts=(--proto '=https' --tlsv1.2 -fsSL --retry 5 --retry-delay 2 --retry-connrefused --connect-timeout 15)

if [ "$requested" = latest ] || [ "$requested" = true ]; then
  # The page of the latest release redirects to that of its tag, with no API rate limit.
  requested="$(curl "${curl_opts[@]}" -I -o /dev/null -w '%{url_effective}' "https://github.com/${REPOSITORY}/releases/latest")" \
    || fail "failed to resolve the latest NSH Setup"
  requested="${requested##*/}"
fi
version="${requested#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || fail "invalid nsh-setup version '${requested}'"

install_dir="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}/nsh-setup/${version}"
if [ ! -x "${install_dir}/iscc" ]; then
  url="https://github.com/${REPOSITORY}/releases/download/v${version}"
  work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/setup-nsh.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  echo "Downloading ${url}/${asset}"
  curl "${curl_opts[@]}" "${url}/${asset}" -o "${work}/${asset}" || fail "failed to download ${url}/${asset}"
  curl "${curl_opts[@]}" "${url}/SHA256SUMS" -o "${work}/SHA256SUMS" || fail "failed to download ${url}/SHA256SUMS"
  expected="$(awk -v name="$asset" '$2 == name || $2 == "*" name || $2 == "./" name { print tolower($1) }' "${work}/SHA256SUMS")"
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${work}/${asset}" | awk '{print $1}')"
  else
    actual="$(shasum -a 256 "${work}/${asset}" | awk '{print $1}')"
  fi
  if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
    fail "SHA-256 mismatch for ${asset}: expected '${expected}', got '${actual}'"
  fi
  tar -xzf "${work}/${asset}" -C "$work" || fail "failed to extract ${asset}"
  [ -x "${work}/nsh-setup/iscc" ] || fail "${asset} does not contain nsh-setup/iscc"
  mkdir -p "$(dirname "$install_dir")"
  rm -rf "$install_dir"
  # A concurrent job may have put the same version there.
  mv "${work}/nsh-setup" "$install_dir" 2>/dev/null || [ -x "${install_dir}/iscc" ] \
    || fail "failed to install NSH Setup into ${install_dir}"
fi

echo "NSH Setup ${version} in ${install_dir}"
[ -z "${GITHUB_PATH:-}" ] || printf '%s\n' "$install_dir" >> "$GITHUB_PATH"
[ -z "${GITHUB_OUTPUT:-}" ] || printf 'version=%s\n' "$version" >> "$GITHUB_OUTPUT"
