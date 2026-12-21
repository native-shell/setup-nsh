#!/usr/bin/env bash
set -euo pipefail

REPOSITORY="longbridge/nsh"

fail() {
  echo "::error::setup-nsh: $*" >&2
  exit 1
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

emit_output() {
  local key="$1"
  local value="$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$key" "$value" >> "$GITHUB_OUTPUT"
  fi
}

curl_opts=(
  --proto '=https'
  --tlsv1.2
  --retry 5
  --retry-delay 2
  --retry-connrefused
  --connect-timeout 15
)

# 1. Detect host platform (matching longbridge/nsh release assets)
os="$(uname -s)"
arch="$(uname -m)"
if [ "$os" = "Darwin" ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = "1" ]; then
  arch="arm64"
fi

case "$os/$arch" in
  Darwin/arm64)            platform="macos-arm64" ;;
  Darwin/x86_64)           platform="macos-x86_64" ;;
  Linux/x86_64|Linux/amd64) platform="linux-x86_64" ;;
  Linux/aarch64|Linux/arm64) platform="linux-arm64" ;;
  *) fail "no prebuilt NSH distribution for $os $arch" ;;
esac
asset="nsh-${platform}.tar.gz"

# 2. Resolve requested version / channel
raw_version="$(trim "${NSH_INPUT_VERSION:-}")"
if [ -z "$raw_version" ]; then
  version_file="${GITHUB_WORKSPACE:-.}/.nsh_version"
  if [ -f "$version_file" ]; then
    file_content="$(<"$version_file")"
    bom=$'\xEF\xBB\xBF'
    file_content="${file_content#"$bom"}"
    raw_version="$(trim "$file_content")"
    if [ -z "$raw_version" ]; then
      fail "invalid version spec in '${version_file}': file is empty"
    fi
    if [[ "$raw_version" == *$'\n'* || "$raw_version" == *$'\r'* ]]; then
      fail "invalid version spec in '${version_file}': expected a single line"
    fi
  elif [ "${NSH_ACTION_REF:-}" = "nightly" ]; then
    raw_version="nightly"
  else
    raw_version="stable"
  fi
fi

resolve_latest_stable() {
  local redirect=""
  local attempt
  for attempt in 1 2 3 4 5; do
    redirect="$(curl "${curl_opts[@]}" -fsSI -o /dev/null -w '%{redirect_url}' \
      "https://github.com/${REPOSITORY}/releases/latest" 2>/dev/null || true)"
    case "$redirect" in
      */releases/tag/?*)
        printf '%s' "${redirect##*/releases/tag/}"
        return 0
        ;;
    esac
    if [ "$attempt" -lt 5 ]; then
      sleep "$attempt"
    fi
  done
  fail "could not resolve latest stable NSH release from https://github.com/${REPOSITORY}/releases/latest"
}

resolve_nightly_cachekey() {
  local info=""
  local commit=""
  local date_str=""
  local attempt
  for attempt in 1 2 3 4 5; do
    info="$(curl "${curl_opts[@]}" -fsSL \
      "https://github.com/${REPOSITORY}/releases/download/nightly/nsh-release.json" 2>/dev/null || true)"
    if [ -n "$info" ]; then
      commit="$(printf '%s' "$info" | sed -nE 's/.*"commit"[[:space:]]*:[[:space:]]*"([0-9a-fA-F]+)".*/\1/p' | head -n 1)"
      date_str="$(printf '%s' "$info" | sed -nE 's/.*"date"[[:space:]]*:[[:space:]]*"([0-9-]+)".*/\1/p' | head -n 1 | tr -d '-')"
      if [ -n "$commit" ]; then
        local short_commit="${commit:0:7}"
        if [ -n "$date_str" ]; then
          printf 'nightly-%s-%s' "$date_str" "$short_commit"
        else
          printf 'nightly-%s' "$short_commit"
        fi
        return 0
      fi
    fi
    if [ "$attempt" -lt 5 ]; then
      sleep "$attempt"
    fi
  done
  fail "could not resolve nightly build metadata from nsh-release.json"
}

resolve_partial_version() {
  local prefix="$1"
  local page
  local matched=""
  local api_headers=(-H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
  if [ -n "${NSH_GITHUB_TOKEN:-}" ]; then
    api_headers+=(-H "Authorization: Bearer ${NSH_GITHUB_TOKEN}")
  fi

  for page in 1 2 3 4 5; do
    local body=""
    body="$(curl "${curl_opts[@]}" -fsSL "${api_headers[@]}" \
      "https://api.github.com/repos/${REPOSITORY}/releases?per_page=100&page=${page}")" \
      || fail "failed to query GitHub releases API while resolving version '${raw_version}'"

    local tags=""
    if command -v jq >/dev/null 2>&1; then
      tags="$(printf '%s' "$body" | jq -r '.[] | select(.draft == false and .prerelease == false) | .tag_name')"
    elif command -v python3 >/dev/null 2>&1; then
      tags="$(printf '%s' "$body" | python3 -c '
import json, sys
for r in json.load(sys.stdin):
    if not r.get("draft") and not r.get("prerelease") and r.get("tag_name"):
        print(r["tag_name"])
')"
    else
      tags="$(printf '%s' "$body" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"v[0-9]+\.[0-9]+\.[0-9]+"' | sed -E 's/.*"([^"]+)"/\1/')"
    fi

    if [ -z "$tags" ]; then
      break
    fi

    local candidates=""
    candidates="$(printf '%s\n' "$tags" | grep -E "^v${prefix//./\\.}\.[0-9]+(\.[0-9]+)?$" || true)"
    if [ -n "$candidates" ]; then
      matched="$(printf '%s\n' "$candidates" \
        | sed 's/^v//' \
        | sort -t. -k1,1nr -k2,2nr -k3,3nr \
        | head -n 1)"
      printf 'v%s' "$matched"
      return 0
    fi

    local count
    count="$(printf '%s\n' "$tags" | wc -l | tr -d ' ')"
    if [ "$count" -lt 100 ]; then
      break
    fi
  done

  fail "no stable NSH release found matching '${raw_version}'"
}

tag=""
channel=""
cachekey=""

case "$raw_version" in
  stable|latest)
    channel="stable"
    tag="$(resolve_latest_stable)"
    cachekey="$tag"
    ;;
  nightly)
    channel="nightly"
    tag="nightly"
    cachekey="$(resolve_nightly_cachekey)"
    ;;
  *)
    if [[ "$raw_version" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
      # Exact version: zero network calls required to resolve.
      channel="stable"
      case "$raw_version" in
        v*) tag="$raw_version" ;;
        *)  tag="v${raw_version}" ;;
      esac
      cachekey="$tag"
    elif [[ "$raw_version" =~ ^v?[0-9]+(\.[0-9]+)?$ ]]; then
      channel="stable"
      prefix="${raw_version#v}"
      tag="$(resolve_partial_version "$prefix")"
      cachekey="$tag"
    else
      fail "invalid version '${raw_version}'. Expected 'stable', 'nightly', a partial version (e.g. '0.8'), or a release tag (e.g. 'v0.9.0' or '0.9.0')."
    fi
    ;;
esac

# 3. Normalize & validate components
raw_components="${NSH_INPUT_COMPONENTS:-}"
normalized_components=""
components_key=""

if [ -n "$(trim "$raw_components")" ]; then
  tokens="$(printf '%s\n' "$raw_components" | tr ',\t\r ' '\n' | sed '/^$/d' | LC_ALL=C sort -u)"
  while IFS= read -r comp; do
    [ -n "$comp" ] || continue
    if [[ ! "$comp" =~ ^[a-zA-Z0-9._-]+$ ]]; then
      fail "invalid component name '${comp}'"
    fi
    if [ -z "$normalized_components" ]; then
      normalized_components="$comp"
      components_key="$comp"
    else
      normalized_components="${normalized_components} ${comp}"
      components_key="${components_key}+${comp}"
    fi
  done <<< "$tokens"
fi

# 4. Determine install directory and cache keys
tool_cache="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}"
install_dir="${tool_cache}/nsh/${cachekey}/${platform}"

if [ -n "$components_key" ]; then
  cache_key="setup-nsh-${platform}@${cachekey}@c:${components_key}"
  cache_restore_key="setup-nsh-${platform}@${cachekey}@"
else
  cache_key="setup-nsh-${platform}@${cachekey}@base"
  cache_restore_key=""
fi

# 5. Check for an existing complete local installation (e.g., self-hosted runners or repeated steps)
local_hit="false"
if [ -x "${install_dir}/bin/nsh" ]; then
  local_hit="true"
  if [ -n "$normalized_components" ]; then
    for comp in $normalized_components; do
      if [ ! -f "${install_dir}/components/${comp}.json" ]; then
        local_hit="false"
        break
      fi
    done
  fi
fi

echo "Resolved NSH ${tag} (${channel}, ${platform}, cachekey=${cachekey}${normalized_components:+, components=${normalized_components}})"

emit_output "tag" "$tag"
emit_output "channel" "$channel"
emit_output "platform" "$platform"
emit_output "asset" "$asset"
emit_output "cachekey" "$cachekey"
emit_output "install-dir" "$install_dir"
emit_output "components" "$normalized_components"
emit_output "cache-key" "$cache_key"
emit_output "cache-restore-key" "$cache_restore_key"
emit_output "local-hit" "$local_hit"
