# shellcheck shell=bash
# Cost tools: list prices for the lab's region (public Retail Prices API, no sign-in) and the
# "what is still billing" report (Resource Graph over the whole subscription).

PRICES_TSV="$LAB_DIR/infra/prices.tsv"

# price_rows <region> <odata filter> <exclude regex> <global 0|1>: JSON rows from the Retail Prices API
price_rows() {
  local region=$1 filter=$2 excl=$3 global=$4 f
  f="$filter and priceType eq 'Consumption'"
  [ "$global" = 1 ] || f="$f and armRegionName eq '$region'"
  sleep 1   # the API throttles bursts (HTTP 429); curl --retry covers the rest
  curl -fsSG --retry 4 "$RETAIL_PRICES_URL" --data-urlencode "api-version=$RETAIL_PRICES_API" \
       --data-urlencode "\$filter=$f" |
    jq -c --arg x "$excl" --argjson g "$global" '[.Items[]
      | select($x == "" or $x == "-" or ((.productName + " " + .skuName + " " + .meterName) | test($x; "i") | not))
      # global meters: commercial list price only (skip US Gov, sovereign and operator zones)
      | select($g == 0 or (.armRegionName | test("^(|Global|Zone 1)$")))
      | {sku: .skuName, meter: .meterName, product: .productName, price: .retailPrice, unit: .unitOfMeasure,
         tier: .tierMinimumUnits, currency: .currencyCode, region: .armRegionName}]
      | unique_by(.meter + .sku + .unit + (.tier | tostring)) | sort_by(.meter, .tier)'
}

# cost_estimate [region]: one line per catalog meter (tiers shown as >=N), a 730-hour month for hourly ones
cost_estimate() {
  local region=${1:-${AZLAB_REGION:-}} key filter excl global note rows
  [ -n "$region" ] || die "usage: ./lab cost estimate <region> (or ./lab init first)"
  info "Retail list prices, $region, USD, pay-as-you-go (source: $RETAIL_PRICES_URL)"
  printf '%-16s %-40s %12s  %-11s %9s  %s\n' KEY METER PRICE UNIT "≈/MONTH" NOTE
  while IFS=$'\t' read -r key filter excl global note; do
    case $key in ''|'#'*) continue ;; esac
    rows=$(price_rows "$region" "$filter" "$excl" "$global") || { printf '%-16s (query failed)\n' "$key"; continue; }
    if [ "$(jq 'length' <<<"$rows")" = 0 ]; then printf '%-16s %-40s\n' "$key" "(no price in $region: not offered here?)"; continue; fi
    jq -r --arg k "$key" --arg n "$note" '.[] |
      [$k, (.meter | .[0:40]), ((.price | tostring) + (if .tier > 0 then " (>=" + (.tier | tostring) + ")" else "" end)), .unit,
       (if .unit == "1 Hour" and .tier == 0 then (.price * 730 * 100 | round / 100 | tostring) else "-" end), $n] | @tsv' <<<"$rows" |
      while IFS=$'\t' read -r k m p u mo n; do printf '%-16s %-40s %12s  %-11s %9s  %s\n' "$k" "$m" "$p" "$u" "$mo" "$n"; done
  done < "$PRICES_TSV"
}

# cost_compare <region...>: the hourly/monthly anchor price of each regional catalog item, side by side
cost_compare() {
  [ $# -ge 2 ] || die "usage: ./lab cost compare <region> <region> [...]"
  local key filter excl global note r p line
  info "Anchor list prices (USD, first tier, main meter) - regional items only"
  printf '%-16s' KEY; printf ' %16s' "$@"; echo
  while IFS=$'\t' read -r key filter excl global note; do
    case $key in ''|'#'*) continue ;; esac
    [ "$global" = 1 ] && continue
    line=$(printf '%-16s' "$key")
    for r in "$@"; do
      p=$(price_rows "$r" "$filter" "$excl" 0 |
          jq -r '[.[] | select(.tier == 0 and (.unit == "1 Hour" or .unit == "1/Month" or .unit == "1/Day"))]
                 | max_by(.price) // empty | "\(.price)/\(.unit | sub("1 Hour"; "h") | sub("1/Month"; "mo") | sub("1/Day"; "day"))"')
      line+=$(printf ' %16s' "${p:-n/a}")
    done
    echo "$line"
  done < "$PRICES_TSV"
}

# Resource types that bill while they exist (or per use) - everything else in the report is free
METERED_TYPES='microsoft.compute/virtualmachines microsoft.compute/disks microsoft.compute/snapshots
microsoft.network/publicipaddresses microsoft.network/privateendpoints microsoft.network/azurefirewalls
microsoft.network/virtualnetworkgateways microsoft.network/bastionhosts microsoft.network/natgateways
microsoft.network/loadbalancers microsoft.network/applicationgateways microsoft.network/privatednszones
microsoft.network/dnszones microsoft.network/dnsresolvers microsoft.network/networkwatchers/flowlogs
microsoft.network/networkwatchers/connectionmonitors microsoft.network/frontdoorwebapplicationfirewallpolicies
microsoft.cdn/profiles microsoft.web/serverfarms microsoft.datafactory/factories microsoft.operationalinsights/workspaces
microsoft.storage/storageaccounts microsoft.containerregistry/registries microsoft.keyvault/vaults microsoft.logic/workflows
microsoft.insights/scheduledqueryrules microsoft.insights/metricalerts microsoft.automation/automationaccounts'

# metered_kql_list: 'type1','type2',... for a KQL in~ (...)
metered_kql_list() {
  local t
  # shellcheck disable=SC2086 # one word per type, on purpose
  t=$(printf "'%s'," $METERED_TYPES); echo "${t%,}"
}

# leftovers [--all]: metered resources anywhere in the subscription (free ones too with --all)
cost_leftovers() {
  local all=${1:-} types rows n
  types=$(metered_kql_list)
  rows=$(arg "resources
    | extend metered = type in~ ($types)
    | project type = tolower(type), name, resourceGroup, location, sku = tostring(coalesce(sku.name, sku.tier, properties.sku.name)),
              metered, lifecycle = tostring(tags['azlab:lifecycle']), expires = tostring(tags['azlab:expires'])
    | order by metered desc, resourceGroup asc, type asc") || die "Resource Graph query failed"
  [ "$all" = --all ] || rows=$(jq -c '[.[] | select(.metered)]' <<<"$rows")
  n=$(jq 'length' <<<"$rows")
  info "Resources $( [ "$all" = --all ] && echo 'of any kind' || echo 'that bill') in subscription $AZLAB_SUBSCRIPTION_ID: $n"
  [ "$n" = 0 ] && { ok "nothing left that bills"; return 0; }
  jq -r '.[] | [(if .metered then "$" else " " end), .type, .name, .resourceGroup, .location, (.sku // ""),
                (if .resourceGroup == "rg-azlab-platform" then "platform (kept by design)" elif .expires != "" then "expires " + .expires else "" end)] | @tsv' <<<"$rows" |
    while IFS=$'\t' read -r m t nm g l s note; do printf '%s %-48s %-28s %-20s %-14s %-14s %s\n' "$m" "$t" "$nm" "$g" "$l" "$s" "$note"; done
}
