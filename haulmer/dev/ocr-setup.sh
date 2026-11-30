#!/usr/bin/env bash

# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 alibaba/open-code-review Contributors

# Sets up open-code-review (ocr) on a Haulmer developer workstation with the developer's OWN key.
#
#   curl -fsSL https://raw.githubusercontent.com/haulmer/open-code-review/main/haulmer/dev/ocr-setup.sh | bash
#   haulmer/dev/ocr-setup.sh [--profile anthropic|openai|custom|gateway] [--model <id>] [--no-install] [--no-test]
#
# Profiles:
#   anthropic  Personal Anthropic API key (console.anthropic.com). Most developers.
#   openai     Personal OpenAI API key.
#   custom     Any OpenAI- or Anthropic-compatible endpoint (LiteLLM, vLLM, Azure OpenAI, ...).
#   gateway    Haulmer inference gateway (https://inference.haulmer.net).
#
# Developers with only a Claude Code subscription (Pro/Max/Team) do not need this script:
# /open-code-review:delegate-review runs the review on Claude Code's own model (see haulmer/README.md).
#
# The key is never written in clear text to ~/.opencodereview/config.json: it goes to the OS
# keychain (macOS Keychain or libsecret) and ocr reads it on every run through `api_key_cmd`.
set -euo pipefail

OCR_VERSION="${OCR_VERSION:-1.14.4}"
GATEWAY_URL="${OCR_GATEWAY_URL:-https://inference.haulmer.net}"
GATEWAY_MODEL="${OCR_GATEWAY_MODEL:-qwen3.5-9b}"

profile=""
model=""
do_install=1
do_test=1
# Filled by ask() through printf -v.
reinstall="" choice="" name="" url="" protocol="" header=""

die()  { echo "ocr-setup: $*" >&2; exit 1; }
info() { echo "==> $*"; }

usage() { sed -n '6,21p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    profile="${2:-}"; shift 2 ;;
    --model)      model="${2:-}"; shift 2 ;;
    --no-install) do_install=0; shift ;;
    --no-test)    do_test=0; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            die "unknown option: $1 (see --help)" ;;
  esac
done

# Under `curl | bash` stdin is the script itself, so prompts must read from the terminal.
if [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; then exec 3</dev/tty; else exec 3<&0; fi

ask() { # ask <var> <question> [default]
  local __var="$1" __q="$2" __def="${3:-}" __ans=""
  if [[ -n "$__def" ]]; then printf '%s [%s]: ' "$__q" "$__def" >&2; else printf '%s: ' "$__q" >&2; fi
  IFS= read -r __ans <&3 || true
  printf -v "$__var" '%s' "${__ans:-$__def}"
}

ask_secret() { # ask_secret <var> <question>
  local __var="$1" __q="$2" __ans=""
  printf '%s (hidden): ' "$__q" >&2
  IFS= read -rs __ans <&3 || true
  echo >&2
  printf -v "$__var" '%s' "$__ans"
}

# --- 1. Install ocr ----------------------------------------------------------------------------
installed_version() { ocr --version 2>/dev/null | awk 'NR==1 {sub(/^v/, "", $2); print $2}'; }

install_ocr() {
  if command -v npm >/dev/null 2>&1; then
    info "Installing ocr ${OCR_VERSION} with npm"
    OCR_NO_UPDATE=1 npm install -g "@alibaba-group/open-code-review@${OCR_VERSION}"
  else
    info "Installing ocr ${OCR_VERSION} with install.sh (SHA-256 verified binary)"
    curl -fsSL https://open-codereview.ai/install.sh | OCR_VERSION="v${OCR_VERSION}" sh
  fi
}

if [[ $do_install -eq 1 ]]; then
  current="$(installed_version || true)"
  if [[ -z "$current" ]]; then
    install_ocr
  elif [[ "$current" != "$OCR_VERSION" ]]; then
    info "ocr ${current} is installed; the Haulmer-validated version is ${OCR_VERSION}."
    ask reinstall "Install ${OCR_VERSION}? (y/n)" "n"
    if [[ "$reinstall" =~ ^[yYsS] ]]; then install_ocr; fi
  fi
fi
command -v ocr >/dev/null 2>&1 || die "ocr is not on PATH"

# --- 2. Pick a profile -------------------------------------------------------------------------
if [[ -z "$profile" ]]; then
  cat >&2 <<'EOF'
Which LLM will run your reviews?
  1) anthropic  personal Anthropic API key (recommended)
  2) openai     personal OpenAI API key
  3) custom     another OpenAI/Anthropic-compatible endpoint (LiteLLM, vLLM, Azure OpenAI...)
  4) gateway    Haulmer inference gateway
EOF
  ask choice "Option" "1"
  case "$choice" in
    1|anthropic) profile=anthropic ;;
    2|openai)    profile=openai ;;
    3|custom)    profile=custom ;;
    4|gateway)   profile=gateway ;;
    *)           die "invalid option: $choice" ;;
  esac
fi

# --- 3. Store the key in the keychain and build api_key_cmd -------------------------------------
store_key() { # store_key <service> -> prints the api_key_cmd that reads it back
  local service="$1" key=""
  if [[ -n "${OCR_SETUP_API_KEY:-}" ]]; then key="$OCR_SETUP_API_KEY"; else ask_secret key "Paste your API key"; fi
  [[ -n "$key" ]] || die "empty key"

  if [[ "$(uname -s)" == "Darwin" ]] && command -v security >/dev/null 2>&1 && [[ -z "${OCR_SETUP_KEY_DIR:-}" ]]; then
    # The key goes through `security -i` stdin so it never shows up in the process list.
    printf 'add-generic-password -U -a "%s" -s "%s" -w "%s"\n' "$USER" "$service" "$key" | security -i >/dev/null
    printf 'security find-generic-password -a "%s" -s "%s" -w' "$USER" "$service"
  elif command -v secret-tool >/dev/null 2>&1 && [[ -z "${OCR_SETUP_KEY_DIR:-}" ]]; then
    printf '%s' "$key" | secret-tool store --label="open-code-review ${service}" service "$service"
    printf 'secret-tool lookup service "%s"' "$service"
  else
    local dir="${OCR_SETUP_KEY_DIR:-$HOME/.opencodereview/keys}"
    mkdir -p "$dir" && chmod 700 "$dir"
    ( umask 077; printf '%s' "$key" > "$dir/$service" )
    echo "ocr-setup: no keychain available; key stored in $dir/$service (mode 600)" >&2
    printf 'cat "%s"' "$dir/$service"
  fi
}

set_cfg() { ocr config set "$1" "$2" >/dev/null; }

case "$profile" in
  anthropic)
    [[ -n "$model" ]] || ask model "Model" "claude-sonnet-5"
    cmd="$(store_key ocr-anthropic)"
    set_cfg provider anthropic
    set_cfg providers.anthropic.model "$model"
    set_cfg providers.anthropic.api_key_cmd "$cmd"
    ;;
  openai)
    [[ -n "$model" ]] || ask model "Model (must support tool calling)" "gpt-5"
    cmd="$(store_key ocr-openai)"
    set_cfg provider openai
    set_cfg providers.openai.model "$model"
    set_cfg providers.openai.api_key_cmd "$cmd"
    ;;
  custom)
    ask name "Short provider name" "my-gateway"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "invalid name: $name"
    ask url "Base URL (usually ends in /v1 for OpenAI-compatible APIs)"
    [[ -n "$url" ]] || die "the URL is required"
    ask protocol "Protocol (openai | openai-responses | anthropic)" "openai"
    [[ -n "$model" ]] || ask model "Model (must support tool calling)"
    [[ -n "$model" ]] || die "the model is required"
    default_header="authorization"; [[ "$protocol" == anthropic ]] && default_header="x-api-key"
    ask header "Auth header" "$default_header"
    cmd="$(store_key "ocr-${name}")"
    set_cfg provider "$name"
    set_cfg "custom_providers.${name}.url" "$url"
    set_cfg "custom_providers.${name}.protocol" "$protocol"
    set_cfg "custom_providers.${name}.model" "$model"
    set_cfg "custom_providers.${name}.auth_header" "$header"
    set_cfg "custom_providers.${name}.api_key_cmd" "$cmd"
    ;;
  gateway)
    name=haulmer-gateway
    [[ -n "$model" ]] || ask model "Model" "$GATEWAY_MODEL"
    cmd="$(store_key ocr-haulmer-gateway)"
    set_cfg provider "$name"
    set_cfg "custom_providers.${name}.url" "$GATEWAY_URL"
    set_cfg "custom_providers.${name}.protocol" anthropic
    set_cfg "custom_providers.${name}.model" "$model"
    set_cfg "custom_providers.${name}.auth_header" x-api-key
    # Small models on a shared GPU can be slow: allow 10 minutes per request.
    set_cfg "custom_providers.${name}.timeout_sec" 600
    set_cfg "custom_providers.${name}.api_key_cmd" "$cmd"
    ;;
  *) die "unknown profile: $profile" ;;
esac

set_cfg language "Spanish"
info "Saved ~/.opencodereview/config.json (profile: ${profile}, model: ${model})"

# --- 4. Test the connection --------------------------------------------------------------------
if [[ $do_test -eq 1 ]]; then
  info "Testing the connection (ocr llm test)"
  ocr llm test || die "test failed: check the key, model and URL, then run this script again"
fi

cat <<'EOF'

Done. From a repository root:
  ocr review                         # uncommitted changes
  ocr review --from origin/develop   # what your PR will contain
  make review / make hooks           # in repos built from the Haulmer template
In Claude Code: /open-code-review:review  (or /open-code-review:delegate-review with no API key)
EOF
