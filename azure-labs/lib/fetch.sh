# shellcheck shell=bash
# Pinned, checksum-verified downloads into cache/ (./lab tools). Nothing is installed system-wide.

# curl may be a native Windows build (Git Bash ucrt64): give it a host path
fetch() { curl -fsSL --retry 3 --retry-delay 2 -o "$(hostpath "$2")" "$1"; }

# fetch_sha256 <url> <dest> <sha256>: download unless <dest> already matches, then verify
fetch_sha256() {
  local url=$1 dest=$2 want=$3 got
  [ -n "$want" ] || { echo "no pinned sha256 for $url" >&2; return 1; }
  if [ -f "$dest" ] && [ "$(sha256sum "$dest" | cut -d' ' -f1)" = "$want" ]; then return 0; fi
  rm -f "$dest"
  fetch "$url" "$dest.part" || return 1
  got=$(sha256sum "$dest.part" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    echo "sha256 mismatch for $(basename "$dest"): got $got, want $want" >&2
    rm -f "$dest.part"; return 1
  fi
  mv "$dest.part" "$dest"
}

# fetch_md5_b64 <url> <dest> <content-md5 base64>: for Azure blobs that publish only Content-MD5
fetch_md5_b64() {
  local url=$1 dest=$2 want=$3 got
  # stdin, not a path argument: openssl may be a native Windows build too
  if [ -f "$dest" ] && [ "$(openssl dgst -md5 -binary < "$dest" | base64)" = "$want" ]; then return 0; fi
  rm -f "$dest"
  fetch "$url" "$dest.part" || return 1
  got=$(openssl dgst -md5 -binary < "$dest.part" | base64)
  if [ "$got" != "$want" ]; then
    echo "Content-MD5 mismatch for $(basename "$dest"): got $got, want $want" >&2
    rm -f "$dest.part"; return 1
  fi
  mv "$dest.part" "$dest"
}

# install_tools: az CLI, bicep, jq, shellcheck into cache/ for this platform
install_tools() {
  local dl="$CACHE_DIR/dl" bin="$CACHE_DIR/bin" sha
  mkdir -p "$dl" "$bin"
  if [ -n "$IS_WIN" ]; then
    fetch_sha256 "$JQ_WIN_URL" "$bin/jq.exe" "$JQ_WIN_SHA256" || die "jq download failed"
    fetch_sha256 "$BICEP_WIN_URL" "$bin/bicep.exe" "$BICEP_WIN_SHA256" || die "bicep download failed"
    fetch_sha256 "$SHELLCHECK_WIN_URL" "$dl/shellcheck.zip" "$SHELLCHECK_WIN_SHA256" || die "shellcheck download failed"
    unzip -o -q "$dl/shellcheck.zip" shellcheck.exe -d "$bin"
    if ! "$AZ_PY" -IBm azure.cli version 2>/dev/null | tr -d '\r' | grep -q "\"azure-cli\": \"$AZ_CLI_VERSION\""; then
      fetch_md5_b64 "$AZ_CLI_WIN_URL" "$dl/azure-cli.zip" "$AZ_CLI_WIN_MD5_B64" || die "az CLI download failed"
      sha=$(sha256sum "$dl/azure-cli.zip" | cut -d' ' -f1)
      if [ -n "$AZ_CLI_WIN_SHA256" ] && [ "$sha" != "$AZ_CLI_WIN_SHA256" ]; then
        die "az CLI zip sha256 $sha differs from the pinned $AZ_CLI_WIN_SHA256"
      fi
      [ -n "$AZ_CLI_WIN_SHA256" ] || warn "pin it: AZ_CLI_WIN_SHA256=$sha (versions.env)"
      rm -rf "$AZ_HOME"; mkdir -p "$AZ_HOME"
      info "Unpacking the Azure CLI (~1-3 min on Windows)"
      unzip -q "$dl/azure-cli.zip" -d "$AZ_HOME"
    fi
  else
    fetch_sha256 "$JQ_LINUX_URL" "$bin/jq" "$JQ_LINUX_SHA256" || die "jq download failed"
    fetch_sha256 "$BICEP_LINUX_URL" "$bin/bicep" "$BICEP_LINUX_SHA256" || die "bicep download failed"
    chmod +x "$bin/jq" "$bin/bicep"
    fetch_sha256 "$SHELLCHECK_LINUX_URL" "$dl/shellcheck.tar.xz" "$SHELLCHECK_LINUX_SHA256" || die "shellcheck download failed"
    tar -xJf "$dl/shellcheck.tar.xz" -C "$dl" && cp "$dl/shellcheck-v$SHELLCHECK_VERSION/shellcheck" "$bin/"
    if ! "$AZ_HOME/bin/az" version 2>/dev/null | grep -q "\"azure-cli\": \"$AZ_CLI_VERSION\""; then
      command -v python3 >/dev/null || die "python3 (>= 3.10, with venv) is needed for the Azure CLI"
      rm -rf "$AZ_HOME"; python3 -m venv "$AZ_HOME" || die "python3 -m venv failed (install python3-venv)"
      info "pip install azure-cli==$AZ_CLI_VERSION (~2-4 min)"
      "$AZ_HOME/bin/pip" install -q --disable-pip-version-check "azure-cli==$AZ_CLI_VERSION" || die "pip install failed"
    fi
  fi
  ok "tools: az $AZ_CLI_VERSION · bicep $BICEP_VERSION · jq $JQ_VERSION · shellcheck $SHELLCHECK_VERSION ($(du -sh "$CACHE_DIR" | cut -f1) in cache/)"
}
