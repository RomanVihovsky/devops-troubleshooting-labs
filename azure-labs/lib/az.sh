# shellcheck shell=bash disable=SC2034
# Azure plumbing for ./lab and the scenario scripts:
#  - pinned tools from cache/ on PATH, an isolated az config (.state/azure; ~/.azure is never read)
#  - Git Bash on Windows: no MSYS path mangling, no CRLF in az/jq output, az called without cmd.exe
#  - the subscription guard: nothing runs unless the subscription is the lab's AND tagged azlab=disposable
#  - small helpers: stacks, Resource Graph, Log Analytics, Run Command

IS_WIN=''
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) IS_WIN=1 ;; esac
AZ_HOME="$CACHE_DIR/azcli"
AZ_PY="$AZ_HOME/python.exe"            # Windows ZIP layout; Linux uses the venv's bin/az
CONFIG="$STATE_DIR/config"
AZLAB_RG_SHORT="platform net app-dev app-test edge data policy spike"
AZLAB_BOOTSTRAP_STACK=azlab-bootstrap
ARM=https://management.azure.com

# hostpath <path>: what a native Windows program needs (F:/x/y); unchanged on Linux
hostpath() { if [ -n "$IS_WIN" ]; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

if [ -n "$IS_WIN" ]; then
  # Calling python directly (as az.cmd does) keeps JSON and quotes intact; cmd.exe would mangle them.
  az() { local -; set -o pipefail; "$AZ_PY" -IBm azure.cli "$@" | tr -d '\r'; }
  jq() { command jq -b "$@"; }          # -b: no CRLF from the native jq.exe
fi

azlab_env() {
  export PATH="$CACHE_DIR/bin:$PATH"
  [ -n "$IS_WIN" ] || export PATH="$AZ_HOME/bin:$PATH"
  export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
  mkdir -p "$STATE_DIR/azure"
  AZURE_CONFIG_DIR=$(hostpath "$STATE_DIR/azure"); export AZURE_CONFIG_DIR
  export AZURE_CORE_COLLECT_TELEMETRY=false AZURE_CORE_ONLY_SHOW_ERRORS=true AZURE_CORE_NO_COLOR=true
  export AZURE_CORE_LOGIN_EXPERIENCE_V2=false AZURE_CORE_ENABLE_BROKER_ON_WINDOWS=false
  export AZURE_BICEP_USE_BINARY_FROM_PATH=true AZURE_BICEP_CHECK_VERSION=false
  # never pick up someone else's credentials from the environment
  unset AZURE_CLIENT_ID AZURE_CLIENT_SECRET AZURE_TENANT_ID AZURE_FEDERATED_TOKEN_FILE AZURE_SUBSCRIPTION_ID \
        ARM_CLIENT_ID ARM_CLIENT_SECRET ARM_TENANT_ID ARM_SUBSCRIPTION_ID ARM_USE_OIDC
  load_config
}

have_tools() { [ -x "$CACHE_DIR/bin/jq${IS_WIN:+.exe}" ] && [ -x "$CACHE_DIR/bin/bicep${IS_WIN:+.exe}" ] &&
               { [ -f "$AZ_PY" ] || [ -x "$AZ_HOME/bin/az" ]; }; }
need_tools() { have_tools || die "tools missing - ./lab tools"; }

# ---------------------------------------------------------------- config ----
load_config() {
  # shellcheck disable=SC1090
  if [ -f "$CONFIG" ]; then source "$CONFIG"; fi
  return 0
}
# save_config KEY VALUE (kept in .state/config, gitignored)
save_config() {
  touch "$CONFIG"
  grep -v "^$1=" "$CONFIG" > "$CONFIG.tmp" || true
  printf '%s=%q\n' "$1" "$2" >> "$CONFIG.tmp"
  mv "$CONFIG.tmp" "$CONFIG"
  printf -v "$1" '%s' "$2"
}

# ----------------------------------------------------------------- guard ----
signed_in() { az account show --query id -o tsv >/dev/null 2>&1; }
sub_tag()   { az tag list --resource-id "/subscriptions/$AZLAB_SUBSCRIPTION_ID" --query "properties.tags.\"$1\"" -o tsv 2>/dev/null; }
GUARD_OK=''
require_guard() {
  local cur
  [ -n "$GUARD_OK" ] && return 0
  need_tools
  [ -n "${AZLAB_SUBSCRIPTION_ID:-}" ] || die "no lab subscription configured - ./lab init"
  cur=$(az account show --query id -o tsv 2>/dev/null) || die "not signed in - ./lab login"
  [ "$cur" = "$AZLAB_SUBSCRIPTION_ID" ] ||
    die "az points at subscription $cur, the lab's is $AZLAB_SUBSCRIPTION_ID (./lab init)"
  [ "$(sub_tag azlab)" = disposable ] ||
    die "subscription $cur lacks the tag azlab=disposable (./lab init --tag-subscription)"
  GUARD_OK=1
}

rgn() { echo "rg-azlab-$1"; }

# --------------------------------------------------------------- stacks -----
# expiry_tag <ttl>: ttl = 0 (none) | 4h | 90m | -10m  ->  azlab:expires=<UTC> (or nothing)
expiry_tag() {
  case $1 in
    0) ;;
    *h) echo "azlab:expires=$(date -u -d "${1%h} hours" +%Y-%m-%dT%H:%M:%SZ)" ;;
    *m) echo "azlab:expires=$(date -u -d "${1%m} minutes" +%Y-%m-%dT%H:%M:%SZ)" ;;
    *) die "bad ttl '$1' (0, 4h, 90m, -10m)" ;;
  esac
}
# stack_up <rg> <stack> <template> <ttl> [az args, e.g. --parameters @file]
# Desired state lives in Bicep; the stack owns what it deploys and deletes what it no longer declares.
stack_up() {
  local rg=$1 name=$2 tpl=$3 ttl=$4 exp; shift 4
  local tags=("azlab:managed=true" "azlab:stack=$name")
  exp=$(expiry_tag "$ttl"); [ -n "$exp" ] && tags+=("$exp")
  az stack group create --name "$name" --resource-group "$rg" --template-file "$(hostpath "$tpl")" \
    --action-on-unmanage deleteResources --deny-settings-mode none --tags "${tags[@]}" --yes "$@" -o none
}
stack_down()   { az stack group delete --name "$2" --resource-group "$1" --action-on-unmanage deleteAll --yes -o none; }
stack_exists() { az stack group show --name "$2" --resource-group "$1" -o none >/dev/null 2>&1; }
stack_out()    { az stack group show --name "$2" --resource-group "$1" --query "outputs.$3.value" -o tsv; }
# stacks_in <rg>: name<TAB>expires<TAB>provisioningState for each stack in a lab RG
stacks_in() {
  az stack group list --resource-group "$1" -o json 2>/dev/null |
    jq -r '.[] | [.name, (.tags["azlab:expires"] // "-"), .provisioningState] | @tsv'
}

# params_file <name> <json>: write deployment parameters (secrets included) to .state, mode 600
params_file() {
  local f="$STATE_DIR/params.$1.json"
  (umask 077; printf '%s' "$2" > "$f")
  hostpath "$f"
}

# ------------------------------------------------------------- queries ------
# arg '<kql>': Azure Resource Graph rows (objects) for the lab subscription, via REST (no extension)
arg() {
  local body; body=$(mktemp)
  jq -nc --arg q "$1" --arg s "$AZLAB_SUBSCRIPTION_ID" \
    '{subscriptions: [$s], query: $q, options: {resultFormat: "objectArray", "$top": 1000}}' > "$body"
  az rest --method post --url "$ARM/providers/Microsoft.ResourceGraph/resources?api-version=$API_RESOURCE_GRAPH" \
    --body "@$(hostpath "$body")" --query data -o json
  rm -f "$body"
}

# la_query <workspace customerId> '<kql>' [ISO-8601 timespan]: rows as objects
la_query() {
  local body; body=$(mktemp)
  jq -nc --arg q "$2" --arg t "${3:-PT6H}" '{query: $q, timespan: $t}' > "$body"
  az rest --method post --url "https://api.loganalytics.io/v1/workspaces/$1/query" \
    --resource https://api.loganalytics.io --body "@$(hostpath "$body")" -o json |
    jq -c '.tables[0] as $t | [$t.rows[] as $r | [$t.columns, $r] | transpose | map({(.[0].name): .[1]}) | add]'
  rm -f "$body"
}

# run_on <rg> <vm> [script-file]: RunShellScript through the VM agent - out of band, needs no network
# path to the VM. Script from the file or stdin; prints the guest's stdout (stderr after a marker).
run_on() {
  local rg=$1 vm=$2 src=${3:--} tmp
  tmp=$(mktemp)
  if [ "$src" = - ]; then cat > "$tmp"; else cp "$src" "$tmp"; fi
  az vm run-command invoke -g "$rg" -n "$vm" --command-id RunShellScript --scripts "@$(hostpath "$tmp")" \
    --query 'value[0].message' -o json | jq -r . |
    sed -e '/^Enable succeeded: *$/d' -e '/^\[stdout\]$/d' -e 's/^\[stderr\]$/--- stderr ---/'
  rm -f "$tmp"
}
