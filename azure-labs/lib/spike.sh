# shellcheck shell=bash
# Phase 0 cloud spike (PLAN.md §10): each gate deploys the smallest thing that answers one question,
# measures it, records the result in .state/spike/results.tsv and tears it down again.
#   ./lab spike <gate> [-y]      gates: env quota prices mgmt observe flowlog reaper fw vpn edge | clean

SPIKE_RG='rg-azlab-spike'
SPIKE_DIR="$STATE_DIR/spike"
SPIKE_RESULTS="$SPIKE_DIR/results.tsv"

spike_log() { mkdir -p "$SPIKE_DIR"; echo "$SPIKE_DIR/$1.log"; }
# record <gate> <PASS|FAIL|INFO> <seconds> <note>
record() {
  mkdir -p "$SPIKE_DIR"
  printf '%s\t%s\t%s\t%s\t%s\n' "$(utc_now)" "$1" "$2" "$3" "$4" >> "$SPIKE_RESULTS"
  local c=$C_G; [ "$2" = FAIL ] && c=$C_R; [ "$2" = INFO ] && c=$C_C
  echo "  ${c}$2${C_0} $1 ($(dur "$3")): $4"
}
# timed <logname> <cmd...>: run, log everything, set T (seconds); returns the command's status
T=0
timed() {
  local log t0 rc=0; log=$(spike_log "$1"); shift
  t0=$SECONDS
  echo "+ $*" >> "$log"
  "$@" >> "$log" 2>&1 || rc=$?
  T=$((SECONDS - t0))
  [ $rc -eq 0 ] || { echo "    (failed after $(dur $T); tail of $log)" >&2; tail -8 "$log" | sed 's/^/    /' >&2; }
  return $rc
}
gate_cost() { # gate_cost <gate> <estimate text>: say what it costs, ask once
  info "gate $1 - estimated cost: $2"
  confirm "Run gate $1 (creates billable resources, torn down at the end)?" || die "skipped"
}

breakglass_password() {
  local f="$STATE_DIR/breakglass"
  if [ ! -s "$f" ]; then
    (umask 077; printf '%sAa1!' "$(openssl rand -base64 30 | tr -dc 'A-Za-z0-9' | cut -c1-24)" > "$f")
  fi
  cat "$f"
}

spike_env() {
  info "Gate (a): isolation and the subscription guard"
  record env INFO 0 "platform=$( [ -n "$IS_WIN" ] && echo 'Git Bash on Windows' || echo Linux) AZURE_CONFIG_DIR=$AZURE_CONFIG_DIR"
  local home_cfg="${USERPROFILE:-$HOME}/.azure"
  if [ "$(hostpath "$STATE_DIR/azure")" = "$AZURE_CONFIG_DIR" ]; then
    record env PASS 0 "az uses .state/azure; $home_cfg is not read"
  else
    record env FAIL 0 "AZURE_CONFIG_DIR=$AZURE_CONFIG_DIR"
  fi
  require_guard && record env PASS 0 "guard: subscription $AZLAB_SUBSCRIPTION_ID carries azlab=disposable"
  # the guard must refuse a subscription without the tag: simulate with a wrong expected id
  if ( AZLAB_SUBSCRIPTION_ID=00000000-0000-0000-0000-000000000000 GUARD_OK='' require_guard ) >/dev/null 2>&1; then
    record env FAIL 0 "guard accepted a foreign subscription id"
  else
    record env PASS 0 "guard refuses a subscription that is not the lab's"
  fi
}

spike_quota() {
  info "Gate (j): quotas, VM size, image version in $AZLAB_REGION"
  local u img sku
  u=$(az vm list-usage -l "$AZLAB_REGION" -o json |
      jq -r '[.[] | select(.name.value == "cores" or (.name.value | test("standardBASv2Family|standardBSFamily"; "i")))
              | "\(.localName): \(.currentValue)/\(.limit)"] | join("; ")')
  record quota INFO 0 "vCPU: $u"
  u=$(az network list-usages -l "$AZLAB_REGION" -o json |
      jq -r '[.[] | select(.name.value | test("^(PublicIPAddresses|StandardSkuPublicIpAddresses|VirtualNetworks)$"))
              | "\(.name.value): \(.currentValue)/\(.limit)"] | join("; ")')
  record quota INFO 0 "network: $u"
  sku=$(az vm list-skus -l "$AZLAB_REGION" --size "$VM_SIZE" --resource-type virtualMachines -o json |
        jq -r --arg s "$VM_SIZE" '[.[] | select(.name == $s)] | if length == 0 then "NOT OFFERED"
              elif (.[0].restrictions | length) > 0 then "RESTRICTED: \(.[0].restrictions | map(.reasonCode) | join(","))"
              else "available, zones \(.[0].locationInfo[0].zones // [] | join(","))" end')
  if [[ $sku == available* ]]; then record quota PASS 0 "$VM_SIZE $sku"; else record quota FAIL 0 "$VM_SIZE $sku"; fi
  img=$(az vm image list --publisher "$VM_IMAGE_PUBLISHER" --offer "$VM_IMAGE_OFFER" --sku "$VM_IMAGE_SKU" \
        -l "$AZLAB_REGION" --all --query "[-1].version" -o tsv)
  record quota INFO 0 "latest image $VM_IMAGE_PUBLISHER:$VM_IMAGE_OFFER:$VM_IMAGE_SKU = $img (pin it in versions.env)"
  local p missing=()
  for p in $AZLAB_PROVIDERS; do
    [ "$(az provider show -n "$p" --query registrationState -o tsv 2>/dev/null)" = Registered ] || missing+=("$p")
  done
  if [ ${#missing[@]} -eq 0 ]; then record quota PASS 0 "all course providers registered"
  else record quota INFO 0 "not registered yet: ${missing[*]}"; fi
}

spike_prices() {
  info "Gate (k): regional price inputs"
  local f; f=$(spike_log prices)
  cost_estimate "$AZLAB_REGION" | tee "$f"
  record prices INFO 0 "table saved to .state/spike/prices.log"
}

mgmt_params() { # mgmt_params <lockdown> <observe> <defaultOutbound>
  params_file mgmt "$(jq -nc --arg s "$AZLAB_SUFFIX" --arg p "$(breakglass_password)" --arg w "${AZLAB_LAW_ID:-}" \
    --arg i "$VM_IMAGE_VERSION" --arg z "$VM_SIZE" --argjson l "$1" --argjson o "$2" --argjson d "$3" \
    '{"$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#", contentVersion: "1.0.0.0",
      parameters: {suffix: {value: $s}, adminPassword: {value: $p}, workspaceId: {value: $w}, imageVersion: {value: $i},
                   vmSize: {value: $z}, lockdown: {value: $l}, observe: {value: $o}, defaultOutbound: {value: $d}}}')"
}

spike_mgmt() {
  gate_cost mgmt "1 small VM + disk + storage for ~20 min: < \$0.10"
  info "Gate (b): Run Command + boot diagnostics through a deny-all NSG and a 0/0 blackhole"
  timed mgmt-deploy stack_up "$SPIKE_RG" spike-mgmt "$LAB_DIR/infra/spike/mgmt.bicep" 3h \
    --parameters "@$(mgmt_params true false false)" || { record mgmt FAIL $T "deploy failed (.state/spike/mgmt-deploy.log)"; return 1; }
  record mgmt INFO $T "net + VM deployed (stack create, lockdown)"
  local routes out
  routes=$(az network nic show-effective-route-table -g "$SPIKE_RG" -n nic-vm-spike -o json |
           jq -r '[.value[] | select(.addressPrefix | index("0.0.0.0/0")) | "\(.source):\(.nextHopType)"] | join(" ")')
  record mgmt INFO 0 "effective 0.0.0.0/0 routes: $routes"
  local t0=$SECONDS
  out=$(run_on "$SPIKE_RG" vm-spike <<'EOF'
echo "host=$(hostname)"
echo "ip=$(ip -4 -o addr show dev eth0 | awk '{print $4}')"
echo "listener=$(systemctl is-active azlab-listener@8080)"
echo "local=$(curl -s -m 3 localhost:8080 | head -c 200)"
echo "egress=$(curl -s -o /dev/null -m 5 -w '%{http_code}' https://management.azure.com/ || echo blocked)"
cloud-init status 2>/dev/null | sed 's/^/cloudinit=/'
EOF
)
  T=$((SECONDS - t0)); echo "$out" >> "$(spike_log mgmt)"
  if grep -q '^host=vm-spike' <<<"$out" && grep -q '^listener=active' <<<"$out"; then
    record mgmt PASS $T "Run Command works through deny-all NSG + blackhole UDR; $(grep -E '^(egress|cloudinit)=' <<<"$out" | tr '\n' ' ')"
  else
    record mgmt FAIL $T "Run Command output: $(tr '\n' ' ' <<<"$out" | head -c 300)"
  fi
  if az vm boot-diagnostics get-boot-log -g "$SPIKE_RG" -n vm-spike 2>/dev/null | grep -q 'Cloud-init.*finished'; then
    record mgmt PASS 0 "boot diagnostics log readable (cloud-init finished line found)"
  else
    record mgmt INFO 0 "boot log has no cloud-init 'finished' line yet (check: az vm boot-diagnostics get-boot-log)"
  fi
  record mgmt INFO 0 "serial console: try ./lab console vm-spike (user azlab, password in .state/breakglass) - manual"
}

spike_observe() {
  [ -n "${AZLAB_LAW_CUSTOMER_ID:-}" ] || die "no workspace in .state/config - ./lab bootstrap first"
  gate_cost observe "the spike VM + a few KB of Log Analytics ingestion: < \$0.10"
  info "Gate (h): AMA + DCR, then the latency from 'logger' on the VM to a row in Log Analytics"
  timed observe-deploy stack_up "$SPIKE_RG" spike-mgmt "$LAB_DIR/infra/spike/mgmt.bicep" 3h \
    --parameters "@$(mgmt_params false true true)" || { record observe FAIL $T "deploy failed (.state/spike/observe-deploy.log)"; return 1; }
  record observe INFO $T "same stack redeployed: lockdown off, explicit default outbound, AMA + DCR + DCRA"
  local run t0 rows i lat
  for i in 1 2; do
    run="spk-$(date +%s)-$RANDOM"; t0=$(date +%s)
    printf 'logger -t azlab-spike "run=%s"\necho sent\n' "$run" | run_on "$SPIKE_RG" vm-spike >/dev/null
    lat=''
    while [ $(( $(date +%s) - t0 )) -lt 1500 ]; do
      rows=$(la_query "$AZLAB_LAW_CUSTOMER_ID" "Syslog | where SyslogMessage has '$run' | project TimeGenerated, ingested = ingestion_time()" PT1H 2>/dev/null || echo '[]')
      if [ "$(jq 'length' <<<"$rows")" -gt 0 ]; then lat=$(( $(date +%s) - t0 )); break; fi
      sleep 20
    done
    if [ -n "$lat" ]; then
      record observe PASS "$lat" "marker $i visible in Log Analytics after $(dur "$lat") (first one includes table creation)"
    else
      record observe FAIL 1500 "marker $i not in Log Analytics after 25 min: check agent, DCR association, ingestion"
      break
    fi
  done
}

spike_flowlog() {
  gate_cost flowlog "a VNet flow log to the spike storage account for a few minutes: < \$0.01"
  info "Gate (g): a VNet flow log lands in NetworkWatcherRG - does 'cost leftovers' see it?"
  stack_exists "$SPIKE_RG" spike-mgmt || die "run ./lab spike mgmt first (it provides the VNet and storage)"
  local st vnet
  st=$(stack_out "$SPIKE_RG" spike-mgmt storageId); vnet=$(stack_out "$SPIKE_RG" spike-mgmt vnetId)
  timed flowlog az network watcher flow-log create -l "$AZLAB_REGION" -n fl-azlab-spike --vnet "$vnet" \
    --storage-account "$st" --retention 1 -o none || { record flowlog FAIL $T "flow log create failed"; return 1; }
  record flowlog INFO $T "flow log created (Network Watcher in $AZLAB_REGION)"
  local t0=$SECONDS found=''
  while [ $((SECONDS - t0)) -lt 300 ]; do
    if arg "resources | where type =~ 'microsoft.network/networkwatchers/flowlogs' and name == 'fl-azlab-spike'" |
         jq -e 'length > 0' >/dev/null 2>&1; then found=1; break; fi
    sleep 15
  done
  if [ -n "$found" ]; then
    record flowlog PASS $((SECONDS - t0)) "Resource Graph lists the flow log (microsoft.network/networkwatchers/flowlogs)"
  else
    record flowlog FAIL 300 "flow log not visible in Resource Graph after 5 min"
  fi
  az network watcher flow-log delete -l "$AZLAB_REGION" -n fl-azlab-spike -o none && record flowlog INFO 0 "flow log deleted"
}

spike_reaper() {
  info "Gate (f): the reaper deletes an expired stack (free resources only)"
  timed reaper stack_up "$SPIKE_RG" spike-reaper "$LAB_DIR/infra/spike/reaper-test.bicep" -10m ||
    { record reaper FAIL $T "test stack deploy failed"; return 1; }
  az rest --method post -o none \
    --url "$ARM/subscriptions/$AZLAB_SUBSCRIPTION_ID/resourceGroups/rg-azlab-platform/providers/Microsoft.Logic/workflows/logic-azlab-reaper/triggers/Recurrence/run?api-version=$API_LOGIC" ||
    { record reaper FAIL 0 "could not trigger the reaper run"; return 1; }
  local t0=$SECONDS
  while stack_exists "$SPIKE_RG" spike-reaper && [ $((SECONDS - t0)) -lt 600 ]; do sleep 15; done
  if stack_exists "$SPIKE_RG" spike-reaper; then
    record reaper FAIL $((SECONDS - t0)) "stack still there after 10 min (see the Logic App run history)"
  elif az network route-table show -g "$SPIKE_RG" -n rt-reaper-test -o none 2>/dev/null; then
    record reaper FAIL $((SECONDS - t0)) "stack gone but its route table survived (unmanageAction?)"
  else
    record reaper PASS $((SECONDS - t0)) "expired stack and its resources deleted by the reaper"
  fi
}

spike_fw() {
  gate_cost fw "Firewall Basic + 2 public IPs for ~30-40 min: ≈ \$0.30"
  info "Gate (e)/(c): Firewall Basic - may it live in another RG than its VNet? Deploy/delete times."
  local net; net=$(rgn net)
  az network vnet create -g "$net" -n vnet-spike-fwx -l "$AZLAB_REGION" --address-prefixes 10.252.0.0/16 \
     --subnet-name AzureFirewallSubnet --subnet-prefixes 10.252.0.0/26 --tags azlab:managed=true azlab:gate=fw -o none
  az network vnet subnet create -g "$net" --vnet-name vnet-spike-fwx -n AzureFirewallManagementSubnet \
     --address-prefixes 10.252.0.64/26 -o none
  if timed fw-crossrg stack_up "$SPIKE_RG" spike-fw "$LAB_DIR/infra/spike/fw.bicep" 2h \
       --parameters createVnet=false vnetResourceGroup="$net" vnetName=vnet-spike-fwx; then
    record fw PASS $T "firewall in $SPIKE_RG with its VNet in $net: ACCEPTED (deploy time)"
  else
    record fw INFO $T "cross-RG rejected: $(grep -oE '"message": ?"[^"]{0,200}' "$(spike_log fw-crossrg)" | head -1)"
    stack_down "$SPIKE_RG" spike-fw 2>/dev/null || true
    timed fw-samerg stack_up "$SPIKE_RG" spike-fw "$LAB_DIR/infra/spike/fw.bicep" 2h ||
      { record fw FAIL $T "same-RG deploy failed too"; return 1; }
    record fw PASS $T "firewall + VNet in one RG: deploy time"
  fi
  timed fw-delete stack_down "$SPIKE_RG" spike-fw && record fw PASS $T "stack delete time"
  az network vnet delete -g "$net" -n vnet-spike-fwx -o none 2>/dev/null || true
}

spike_vpn() {
  gate_cost vpn "VpnGw1AZ + zonal public IP for ~60-90 min: ≈ \$0.50"
  info "Gate (c): VpnGw1AZ deploy and delete times (long: run it in the background)"
  timed vpn-deploy stack_up "$SPIKE_RG" spike-vpn "$LAB_DIR/infra/spike/vpn.bicep" 3h ||
    { record vpn FAIL $T "deploy failed (.state/spike/vpn-deploy.log)"; return 1; }
  record vpn PASS $T "VpnGw1AZ (BGP) deploy time; BGP address $(stack_out "$SPIKE_RG" spike-vpn bgpPeeringAddress)"
  timed vpn-delete stack_down "$SPIKE_RG" spike-vpn && record vpn PASS $T "stack delete time"
}

spike_edge() {
  local sku=${1:-B1} edge app host code t0
  edge=$(rgn edge)
  gate_cost edge "Front Door Premium (\$330/month base, hourly) + App Service $sku for ~60 min: ≈ \$0.60"
  info "Gate (d): Front Door Premium -> App Service $sku over Private Link"
  timed edge-deploy stack_up "$edge" spike-edge "$LAB_DIR/infra/spike/edge.bicep" 3h \
    --parameters suffix="$AZLAB_SUFFIX" planSku="$sku" || { record edge FAIL $T "deploy failed (.state/spike/edge-deploy.log)"; return 1; }
  record edge INFO $T "profile, endpoint, origin ($sku), route deployed"
  app=$(stack_out "$edge" spike-edge appId); host=$(stack_out "$edge" spike-edge edgeHost)
  t0=$SECONDS
  local pending=''
  while [ $((SECONDS - t0)) -lt 900 ]; do
    pending=$(az network private-endpoint-connection list --id "$app" -o json 2>/dev/null |
              jq -r '[.[] | select(.properties.privateLinkServiceConnectionState.status == "Pending") | .id] | .[]')
    [ -n "$pending" ] && break; sleep 20
  done
  if [ -z "$pending" ]; then record edge FAIL $((SECONDS - t0)) "no pending Private Link connection on the app after 15 min"; return 1; fi
  record edge INFO $((SECONDS - t0)) "Private Link request arrived on the app (Pending)"
  while read -r c; do az network private-endpoint-connection approve --id "$c" --description "azlab spike" -o none; done <<<"$pending"
  t0=$SECONDS; code=000
  while [ $((SECONDS - t0)) -lt 2400 ]; do
    code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "https://$host/" || true)
    [ "$code" = 200 ] && break; sleep 30
  done
  if [ "$code" = 200 ]; then record edge PASS $((SECONDS - t0)) "HTTP 200 through https://$host after approval ($sku origin works)"
  else record edge FAIL $((SECONDS - t0)) "edge still answers $code after 40 min"; fi
  code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "https://$(stack_out "$edge" spike-edge appHost)/" || true)
  record edge INFO 0 "direct public origin answers HTTP $code (expect 403: public access disabled)"
  timed edge-delete stack_down "$edge" spike-edge && record edge PASS $T "stack delete time"
}

spike_clean() {
  info "Deleting every spike stack"
  local rg s
  for rg in "$SPIKE_RG" "$(rgn edge)"; do
    while IFS=$'\t' read -r s _; do
      [[ $s == spike-* ]] || continue
      echo "  - $rg/$s"; stack_down "$rg" "$s" || warn "delete of $s failed"
    done < <(stacks_in "$rg")
  done
  az network vnet delete -g "$(rgn net)" -n vnet-spike-fwx -o none 2>/dev/null || true
  az network watcher flow-log delete -l "$AZLAB_REGION" -n fl-azlab-spike -o none 2>/dev/null || true
  ok "spike stacks deleted"
}

spike_report() {
  [ -s "$SPIKE_RESULTS" ] || { echo "no results yet"; return 0; }
  printf '%-20s %-8s %-5s %8s  %s\n' UTC GATE RESULT TIME NOTE
  while IFS=$'\t' read -r t g r s n; do printf '%-20s %-8s %-5s %8s  %s\n' "$t" "$g" "$r" "$(dur "$s")" "$n"; done < "$SPIKE_RESULTS"
}

cmd_spike() {
  local g=${1:-report}; shift || true
  case $g in
    report) spike_report; return ;;
    prices) spike_prices; return ;;
  esac
  require_guard
  case $g in
    env) spike_env ;;
    quota) spike_quota ;;
    mgmt) spike_mgmt ;;
    observe) spike_observe ;;
    flowlog) spike_flowlog ;;
    reaper) spike_reaper ;;
    fw) spike_fw ;;
    vpn) spike_vpn ;;
    edge) spike_edge "$@" ;;
    clean) spike_clean ;;
    *) die "unknown gate '$g' (env quota prices mgmt observe flowlog reaper fw vpn edge [sku] clean report)" ;;
  esac
}
