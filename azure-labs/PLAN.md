# azure-labs - plan (draft 2026-12-07, awaiting approval)

A **real-cloud** Azure platform-engineering course plus break/fix incidents. It is Bicep-first,
uses Azure DevOps for delivery, and treats network troubleshooting as the gate to finishing. It keeps the
workflow of `../terra-labs` and `../kubernetes-lab`:

```
./lab start W04        # the week's lab, or an incident (./lab start N05): ticket printed, fault injected
./lab probe vm-tools vm-app:8080    # a real probe from the real caller (Run Command, out of band)
./lab verify           # PASS / FAIL against live Azure, the course repo and your evidence files
./lab hint | solution | solve
./lab down             # tear down; prints every metered resource still left
```

Source: `Azure-Platform-Engineer-Education-Plan.pdf` (8-page instructor prompt, kept out of git, see §0).
This is the **first lab in the repo that spends money and needs accounts**. Everything below is shaped
by that: cost guardrails, an out-of-band management path, minutes instead of seconds per reset, and
grading that waits on eventually consistent systems.

---

## 0. Decisions (proposed defaults, confirm before Phase 0)

| # | Question | Proposed default | Why |
|---|---|---|---|
| D1 | Subscription | A **dedicated, disposable** subscription in its own tenant, ideally one with a **spending limit** (e.g. Visual Studio credits). `./lab` refuses any subscription without the tag `azlab=disposable` | A hard cap is the only real stop on spend. Budgets only alert. A corporate tenant may block policy at subscription scope, role assignments or device-code login |
| D2 | Monthly cap | Budget **$60/month**: alerts at 50/80/100 % actual and 100 % forecast; TTL reaper on every time-boxed addon | Expected course spend is ~$80-150 over 16 weeks (§9) |
| D3 | Region | **northeurope** (decided 2026-12-07: swedencentral was picked first, but it does not list Firewall Basic, see §13). One region for everything: Firewall Basic, VpnGw1AZ, zonal Standard public IPs, ADF managed VNet, Connection Monitor and Traffic Analytics must all be available. Candidates: `swedencentral`, `westeurope`, `northeurope` | Firewall Basic is limited to some regions. Flow-log storage must be in the VNet's region |
| D4 | Where `./lab` runs | Linux (the desktop VM, WSL2) **or Git Bash on Windows** (amended in Phase 0, §13). bash, jq, python3 and git; Azure CLI and Bicep pinned (§8) | Same house style. No Docker and nothing privileged on the host |
| D5 | Azure DevOps | A new free org with one project and an Azure Repos repo `azlab-platform`. **Self-hosted agent from day 1** (on the desktop for W02-W13, then moved into the tools spoke in W14). Request the free Microsoft-hosted grant in week 0 as a nice-to-have | New orgs don't get hosted parallelism automatically, and approval takes days. One self-hosted parallel job is free with unlimited minutes |
| D6 | Pipeline identity | A **user-assigned managed identity** with a workload-identity-federation service connection. No app registration and no client secret | Works even when you can't create app registrations. No secret to leak |
| D7 | Module registry (W02) | **ACR Basic** as a private Bicep registry (≈ $5/month) with semver tags. Alternative: template specs (`ts:`), which are free | ACR is what most platform teams use |
| D8 | Hybrid (W09) | **Real** VpnGw1AZ in a time-boxed window against an "on-prem" Linux router VM (strongSwan + FRR, BGP). Fallback: two FRR routers on the desktop, with the evidence **labelled simulated**. ExpressRoute is compared on paper and labelled untested | The PDF allows either. The real one costs ~$2 but takes 30-45 min to deploy |
| D9 | Custom domain (W13) | Optional. Without a domain, every custom-domain test is marked **pending** and the default-host path is used | As the PDF requires |
| D10 | The PDF | Stays untracked. The plan carries its requirements (§1); the PDF itself is not committed | Same as the terra-labs research PDFs |
| D11 | Who runs cloud gates | You run `./lab login` once on the machine I work on; I run the gates under your session with a cost cap per phase | I can't run selftests against your subscription without it |

## 1. What the PDF asks for, and where it lands

| PDF requirement | In the lab |
|---|---|
| 16-week Bicep-first course, 8-10 h/week, first runnable 90-min lab | Learn track **W01-W16** (§5). W01 is built and selftested first (§5.1) |
| One cumulative repo with `infra/ app/ data/ pipelines/ scripts/ evidence/` | The **course repo** (§3.2) in Azure Repos. `./lab checkpoint Wnn` rebuilds the start state of any week |
| Each lab: requirement, prerequisites, time, cost drivers, file paths, Bicep + params, pipeline step or CLI, diagram or packet-path table, baseline, controlled fault, evidence-led diagnosis, narrow repair, allowed and denied retest, cleanup, expected vs measured | Ticket template (§5.2). Expected observations are in the ticket; measured results go into `evidence/` (§7.1) |
| Pin API and module versions; scope and identity of each operation | `bicepconfig.json` linter + pinned API versions; the scope/identity matrix (§2.1) |
| Incremental change, deliberate removal of a superseded resource | W02: incremental mode leaves the orphan, then a deployment stack removes it (`--action-on-unmanage deleteResources`) |
| Bicep for desired state; CLI, PowerShell, KQL or guest commands for live tests and time-bound operations | House rule (§10.1). Packet captures, probes, scans and purges are never in Bicep |
| Assessment: symptom first, instructor key kept separately; caller, destination, hypothesis, decisive evidence, recovery | `ticket.md` vs `.lab/solution.md`; `evidence/<id>/diagnosis.md` and rubric (§7) |
| Weeks 1-8 network build, weeks 9-16 govern, release and recover | §5 |
| Pages 4-7 specs: VMs and peering, telemetry, policy, Front Door | Folded into W03-W08 and W11-W13 plus the incident domains (§6) |
| Page 8: release pipeline, analytics gate, KPIs, completion criteria | W14-W16, `./lab kpi`, `./lab progress` (§7.4-7.5) |
| Short windows for Firewall, VPN Gateway and Front Door; label simulations; list leftover metered resources | Addons with TTL (§2.3), the reaper, `./lab cost leftovers` (§2.5) |

## 2. Environment

### 2.1 Accounts, identities and scopes

| Operation | Scope | Identity | Permission (least) |
|---|---|---|---|
| `./lab bootstrap`: register providers, RGs, budget, UAMI, federated credential, role grants, reaper | subscription | **you** (once) | Owner on the disposable subscription |
| Policy definitions and initiative (W11) | subscription | you, or the pipeline UAMI if delegated | Resource Policy Contributor at subscription |
| Policy assignment, exemption, remediation (W11) | `rg-azlab-policy` | pipeline UAMI | Resource Policy Contributor at RG; the assignment's own identity gets the roles in the definitions' `roleDefinitionIds` |
| Stack deploys (net, vms, observe, fw, vpn, app, edge, data) | each `rg-azlab-*` | `id-azlab-deploy` (UAMI) via the ADO service connection | Contributor on the lab RGs |
| Role assignments inside the lab (e.g. app MI → Storage Blob Data Reader) | lab RGs | `id-azlab-deploy` | Role Based Access Control Administrator **with a condition** limiting which roles it may assign |
| Probes, Run Command, serial console, Network Watcher diagnostics | VMs, NICs, `NetworkWatcherRG` | you (`./lab`) | VM Contributor + Network Contributor on lab RGs and `NetworkWatcherRG` |
| TTL reaper | time-boxed RGs and stacks | `aa-azlab-reaper` system MI | Contributor on those RGs only, never the subscription |
| Verify (read-only parts) | subscription | you | Reader + Log Analytics Reader |

Credentials: there are **no secrets in any repo**. `./lab login` runs `az login --use-device-code` with
`AZURE_CONFIG_DIR=.state/azure`, so `~/.azure` is never read. The VMs have no SSH keys or public IPs.
For a break-glass serial-console user, the lab generates a random password and keeps it only in `.state/`.

### 2.2 Topology (the one topology every week reuses)

```
learner desktop (Linux)  ./lab ── az (.state/azure) ──► ARM · Run Command · serial console   (out of band)
                         self-hosted ADO agent (W02-W13)
Azure DevOps  azlab-platform repo ── PR validation, deploy pipelines ── federated SC ──► id-azlab-deploy

subscription  tag azlab=disposable · budget · action group
├─ rg-azlab-platform   law-azlab (daily cap) · ag-azlab · aa-azlab-reaper · kv-azlab · acr (D7) · st-flowlogs · id-azlab-deploy
├─ rg-azlab-net
│   vnet-hub 10.10.0.0/16                       vnet-app 10.20.0.0/16
│     snet-probe 10.10.1.0/24  vm-hub  ◄─peer─►    snet-probe 10.20.1.0/24  vm-app :8080 :8081
│     AzureFirewallSubnet            10.10.0.0/26  snet-appint 10.20.2.0/24 (delegated, App Service)
│     AzureFirewallManagementSubnet  10.10.0.64/26 snet-pe 10.20.3.0/24 (private endpoints)
│     GatewaySubnet                  10.10.0.128/27
│     AzureBastionSubnet (optional)  10.10.0.192/26  vnet-tools 10.30.0.0/16
│                                     ◄─peer─►    snet-probe 10.30.1.0/24  vm-tools (client tests)
│   privatelink.* DNS zones (linked per VNet)      snet-agent 10.30.2.0/24  (private agent, W14)
│   [stack fw, TTL]  afw-hub (Basic) · afwp-hub · routes via 10.10.0.4
│   [stack vpn, TTL] vgw-hub VpnGw1AZ (BGP)  ═IPsec+BGP═  vm-onprem in vnet-onprem 10.99.0.0/16 (NOT peered)
├─ rg-azlab-app-dev / rg-azlab-app-test   plan B1 · app-<sfx>-<env> · PE(sites) · VNet integration · st-<sfx> PE(blob)
├─ rg-azlab-edge [TTL]   afd-<sfx> Premium · WAF policy · origins app-v1/app-v2 over Private Link
├─ rg-azlab-data          adf-<sfx> · managed VNet IR · managed PE → private Blob
├─ rg-azlab-policy        assignment scope and fixtures for W11
└─ NetworkWatcherRG (auto) NetworkWatcher_<region> · connection monitor · VNet flow logs  ← included in leftover checks
```

- VMs: one Linux VM per VNet (Ubuntu 24.04 LTS, pinned image version, small B-series). Each has a
  private NIC only, a system-assigned identity and boot diagnostics. cloud-init installs a tiny Python
  listener as systemd units: 8080 everywhere, plus 8081 on vm-app. The listener replies with JSON
  `{vm, port, version, run}` and writes each request to syslog with tag `azlab-listener`, so a probe's
  run ID shows up in Log Analytics.
- Fixed IPs: `.4` in each probe subnet (10.10.1.4, 10.20.1.4, 10.30.1.4). The firewall is 10.10.0.4.
- Global names use a suffix `uniqueString(subscription().id, 'azlab')` (storage, app, AFD endpoint, ACR, KV).
- DNS: Azure-provided (168.63.129.16) plus Private DNS zones linked per VNet. No DNS Private Resolver,
  because it costs about $130/month per endpoint. It is discussed in W09 and labelled untested.

### 2.3 Resource groups, deployment stacks, lifecycles

| Stack | RG | Owns | Lifecycle | Teardown |
|---|---|---|---|---|
| `platform` | rg-azlab-platform | LAW (daily cap 0.2 GB), action group, reaper, KV, ACR, flow-log storage, UAMI | Whole course | `./lab down --all` |
| `net` | rg-azlab-net | VNets, subnets, NSGs, route tables, peerings, private DNS zones | From W01 | Free while VMs are gone |
| `vms` | rg-azlab-net | NICs, VMs, disks, extensions, managed Run Commands, auto-shutdown schedules | W03 onward | `./lab pause` deallocates; `./lab down` deletes |
| `observe` | rg-azlab-net + NetworkWatcherRG | DCR + associations, connection monitor, flow logs, alerts | W06 onward | With `vms` |
| `fw` | rg-azlab-net | Firewall, policy, 2 public IPs, diagnostic settings; flips the `net` route mode | **TTL 4 h** | `./lab addon down fw` restores peering-only routing first |
| `vpn` | rg-azlab-net + vnet-onprem | Gateway, public IP, local network gateway, connection, vm-onprem | **TTL 4 h** | `./lab addon down vpn` |
| `app-dev`, `app-test` | rg-azlab-app-* | Plan, apps, PEs, storage, role assignments | W08 onward | Per week; redeploys in about 5 min |
| `edge` | rg-azlab-edge | AFD profile, WAF, origins, rules, two origin apps | **TTL 4 h** | `./lab addon down edge` |
| `data` | rg-azlab-data | ADF, IR, managed PE, storage | W15 | With the week |
| `policy-sub` / `policy-rg` | subscription / rg-azlab-policy | Definitions and initiative / assignment, exemption, remediation, fixtures | W11 | Stack delete |

Deployment stacks (`az stack group|sub create ... --action-on-unmanage deleteResources`) make teardown
exact and make "remove a superseded resource" a deliberate act. `deny-settings-mode none` throughout, so
a deny setting never locks you out of a broken lab.

### 2.4 The management path never shares the data path

This mirrors kubernetes-lab's rule that you keep SSH from the host even while a node is partitioned.

| Need | Mechanism | Cost |
|---|---|---|
| Scripted probes, guest facts, `verify` | `az vm run-command invoke`, and Bicep-managed `virtualMachines/runCommands` for the smoke probe | Free |
| Interactive shell | `./lab console <vm>` → serial console (needs boot diagnostics, uses the break-glass user) | Free |
| Comfortable SSH (optional) | `./lab addon up bastion` → **Bastion Standard** with a TTL, `az network bastion ssh` with Entra ID login | Paid per hour. Developer SKU supports neither peering nor the native client (sources in §12) |

Phase 0 must prove that Run Command still works with a deny-all NSG and a `0.0.0.0/0` UDR pointing at
a missing next hop. Incidents rely on this.

### 2.5 Cost guardrails (in depth)

1. **Subscription guard.** `./lab` refuses to act unless the subscription ID matches `.state/config` and
   the subscription has the tag `azlab=disposable`. It deletes only `rg-azlab-*` resources and stacks
   tagged `azlab:managed=true`.
2. **Budget and alerts** (`Microsoft.Consumption/budgets`, subscription scope), deployed by bootstrap.
3. **TTL on time-boxed addons.** Every addon stack and RG carries `azlab:expires=<UTC>`. The reaper
   (Automation runbook, hourly, managed identity scoped to those RGs) deletes expired ones. `./lab addon extend fw 1h`.
4. **Auto-shutdown** for every VM at a fixed local time (`Microsoft.DevTestLab/schedules`). `./lab pause`
   deallocates on demand. Note that managed disks keep billing while a VM is deallocated.
5. **Every `./lab` command prints a cost banner**: the addons that are up, how long they've been up,
   their estimated $/h, and time left on the TTL.
6. **`./lab cost estimate [week|stack] [hours]`** reads the public Azure Retail Prices API for the
   chosen region (these are the "regional price-estimation inputs"). `./lab cost actual` reads
   Cost Management, which lags 8-24 h. `./lab cost leftovers` runs a Resource Graph query for every
   metered type, including `NetworkWatcherRG` children, and is the cleanup evidence.
7. **LA daily cap** of 0.2 GB, Syslog limited to the lab facilities, Traffic Analytics off by default (on
   for one W06 run at a 60-min interval).

### 2.6 Reset ladder (cloud edition)

| Level | Used for | Mechanism | Target |
|---|---|---|---|
| guest | Listener, guest firewall, routes inside the VM | Run Command restores the cloud-init state | ≤ 1 min |
| fault | Most incidents | The scenario's own `undo` (an out-of-band `az` revert), then redeploy the touched stack from the checkpoint ref | 1-5 min |
| stack | Anything Bicep-shaped | `az stack group create` of the known-good ref with `deleteResources`, which also removes strays | 3-10 min (fw ~10, AFD ~10-15) |
| env | W16 rebuild, catastrophes | Delete all stacks and RGs except platform, rebuild from Git, run `doctor` | 20-30 min (+30-45 with VPN) |

## 3. Two repositories

### 3.1 Framework: `azure-labs/` in this repo (same anatomy as the siblings)

```
azure-labs/
├── lab                     CLI (bash); ./lab help
├── versions.env            az CLI, Bicep, API versions, VM image, AVM/ADF-utilities versions, region allow-list
├── lib/{common,az,probe,ado,cost,modes}.sh
├── infra/bootstrap/        platform stack, budget, reaper runbook, provider registration
├── starter/                the course repo's initial commit (layout of §3.2, with TODOs)
├── learn/W01-.../ … W16-…/ scenario.yaml · ticket.md · hints.md · .lab/{setup,verify,solve}.sh · solution.md · overlay/
├── scenarios/<ID>-<name>/  same anatomy; .lab/ also holds the fault and its undo
├── tools/{catalog.py,prices.py}
└── docs/{CATALOG,FAULTS,COSTS,INTERVIEW-QUESTIONS}.md
.state/  (az config, config, run IDs, break-glass password; gitignored)   workspace/ (the course repo clone; gitignored)
```

- `learn/Wnn/.lab/overlay/` holds the reference files that week adds. `./lab checkpoint Wnn` builds the
  start of week n as `starter/` plus overlays W01..W(n-1), commits it as `lab: checkpoint Wnn`, pushes
  it to a branch and deploys it. That's how someone who fell behind (or broke the repo) rejoins the
  same topology.
- `scenario.yaml` adds: `needs: [net, vms, observe, fw, vpn, app, edge, data, ado]`, `min_week`,
  `reset: guest|fault|stack|env`, `est`, `cost_usd` (estimate) and `window` (longest bounded wait).

### 3.2 Course repo: `workspace/` = Azure Repos `azlab-platform` (the PDF's starter layout)

```
infra/
  bicepconfig.json                linter as errors, module aliases (br: registry), pinned compiler
  modules/network/{vnet,subnet,nsg,route-table,peering,private-dns}.bicep
  modules/compute/vm.bicep        NIC + VM + identity + boot diag + cloud-init + run command
  modules/monitor/{dcr,connection-monitor,flow-log,alert}.bicep
  stacks/{net,vms,observe,fw,vpn,app,edge,data,policy-sub,policy-rg}/main.bicep
  env/{dev,test}/<stack>.bicepparam   named inputs for tenant-specific values (tenantId, objectIds, region, suffix)
app/            listener (Python) · web app v1/v2 (synthetic, versioned, reads one Blob fixture)
data/           fixtures: good batch (100 rows) · bad-schema · duplicate-id · stale · adf/ (factory JSON)
pipelines/      pr-validation.yml · infra-deploy.yml · app-release.yml · adf-release.yml · templates/
scripts/        probe.sh · matrix.sh · collect-evidence.sh · kql/*.kql · rollback.sh
evidence/       Wnn/*.json (machine records) · Wnn/diagnosis.md · scorecard/week-nn.md
```

## 4. Traffic matrix (the acceptance tests every week re-runs)

The callers are real VMs, probed through Run Command. Each probe records the resolver answer, the
destination IP, the TCP result (`connected | refused | reset | timeout`), the HTTP status and the
responder's `vm` field.

| # | Caller → destination | Port | Stage | Expected |
|---|---|---|---|---|
| M0 | each VM → itself; vm-app also :8081 | 8080 | before peering | 200 with its own name (proves the listener before blaming the network) |
| M1-M4 | hub → app · app → hub · hub → tools · tools → hub | 8080 | reciprocal hub↔spoke peering | 200 |
| M5 | tools → app | 8080 | peering, no transit | **timeout**: next hop for 10.20.1.4 from tools is `None` (no route), which is the decisive evidence |
| M6 | tools → app | 8080 | symmetric UDRs through the hub firewall | 200; firewall `AZFWNetworkRule` shows Allow |
| M7 | tools → app (new connection) | 8081 | via firewall | **denied** (timeout + firewall Deny); vm-app:8081 checked locally first |
| M8 | tools → allowed FQDN / any other FQDN | 443 | via firewall | allowed / denied (`AZFWApplicationRule`) |
| M9 | tools → app private endpoint and SCM | 443 | W08 / W14 | resolves to 10.20.3.x; 200 / SCM reachable only privately |
| M10 | app (VNet integration) → Blob PE | 443 | W08 | fixture read through the app |
| M11 | internet → app default host and SCM | 443 | W08 | 403 / denied |
| M12 | AFD edge → origins v1/v2 (Private Link) | 443 | W12-W13 | origin version through the edge; direct public origin denied |
| M13 | vm-onprem ↔ vm-app over VPN/BGP | 8080 | W09 | 200 both ways once the prefix is learned and the return path exists |

`./lab matrix [stage]` prints expected vs measured side by side and writes one evidence record per row.

## 5. Course: the 16-week learn track (W01-W16)

The budget is 8-10 h a week: the 90-min cloud lab, 2-3 incidents from that week's domain
(about 1.5 h), Microsoft Learn reading (about 2 h), and evidence and diagnosis write-ups (about 1 h).
The "On" column is what's metered while the lab runs. Costs are approximate list prices (§9).

| Wk | Lab | Build | Controlled fault → evidence | On | ≈ $ |
|---|---|---|---|---|---|
| W01 | Deploy from Git | `rg-azlab-net`, Azure Repos repo, hub VNet + probe subnet; `bicep build`, what-if, deploy, then all three again | No fault: compare resource IDs, then a second what-if that shows no changes (or explained noise) | nothing | 0 |
| W02 | Reusable modules | vnet/subnet/vm modules; dev/test `.bicepparam`; module published as `br:…/vnet:1.0.0`; PR build validation (lint, build, what-if) | A failed type check, then a corrected run; the same module deployed with two parameter sets; an incremental orphan removed via a stack | ACR | 1 |
| W03 | Three private VMs | vm-hub/app/tools, NSGs, listener, serial console and Run Command access; guest `tcpdump` + Network Watcher packet capture (time-limited, CLI) | Timeout vs refused vs reset vs HTTP from a real caller; a healthy trace saved | 3 VMs | 2 |
| W04 | Reciprocal peering | 4 `virtualNetworkPeerings` with the right parent and remote ID; no transit | One direction only → Initiated; reciprocal → Connected; address-space change → sync; M1-M5 incl. the M5 failure explained | VMs | 2-3 |
| W05 | Routes and NSG decisions | Probe-subnet route table; NSG rules | (a) a more-specific discard route, (b) a shadowing NSG rule, in separate runs. Predict first, then prove it with effective routes, next hop, the winning NSG rule and IP flow verify; restore via Git | VMs | 2-3 |
| W06 | Observe the live network | Network Watcher (reused), NW extension, connection monitor, AMA + DCR (Syslog) + DCRA, VNet flow logs, action group, scheduled-query alert | A stopped listener → probes fail → timestamped alert → recovery; ingestion latency and alert latency measured separately | VMs, LAW, flow logs | 3-5 |
| W07 | Hub firewall | `fw` addon: Firewall Basic, policy, spoke UDRs, `allowForwardedTraffic` on the receiving sides | Allow tools→app:8080 and one FQDN; break a return route; trace both directions and correlate with `AZFW*` logs; restore; denied control M7 | **fw TTL** | 4-6 |
| W08 | Private platform services | App Service B1 + inbound PE, VNet integration (all traffic), Blob PE + zones, MI with data-plane role on one container; access restrictions on main and SCM separately | Read the fixture through the app; unlink a DNS zone, prove which caller breaks (app vs vm-tools), relink | plan, PEs | 5-10 |
| W09 | Hybrid routing | `vpn` addon (D8): VpnGw1AZ with BGP ↔ vm-onprem (strongSwan + FRR) | Missing BGP prefix: learned vs advertised routes on both sides, return path; ExpressRoute compared on paper (labelled) | **vpn TTL** | 3-6 |
| W10 | **Blind network practical** | `./lab practical`: 3 unseen faults (DNS · routing/peering · filtering), 30 min each | Localize each within 30 min; one rejected explanation, the fix, both control tests. **Pass is required to finish the course** | VMs, app | 3-5 |
| W11 | Policy as code | Custom storage-public-access definition (alias checked) + built-in tag inheritance (Modify) in an initiative; RG assignment with identity and location; `guid()` role assignments; remediation; exemption with expiry; DeployIfNotExists diagnostic setting | Audit → compliance state; Deny → denial with the assignment ID; compliant positive control; remediation fails on a missing role, then succeeds; DINE writes a real log row | storage | 1-2 |
| W12 | Front Door Premium | `edge` addon: profile, endpoint, origin group, 2 origins (v1/v2) over Private Link + approval, HTTPS probes, routes `/demo/*` `/assets/*`, rule set, WAF policy (custom rule `X-Lab-Block: 1`) + security policy; default host only | Version returned through the edge; direct public origin denied; WAF in detection, then prevention | **edge TTL** | 5-8 |
| W13 | Operate the edge | Custom domain (TXT + CNAME + managed TLS) or **pending**; BYOC via Key Vault variant; cache, compression, purge as a release action; AFD diagnostics + origin-health alert | Timed incident: one origin's health fails → failover → restore (uncached); tell apart an unmatched route, a WAF block, an origin error and a TLS/domain problem | **edge TTL** | 5-8 |
| W14 | Release through Azure DevOps | Private agent in `snet-agent`; federated SC; environments dev/test with approvals and checks; artifact zip + sha256 digest; bounded retries; structured evidence | Resolve app and SCM privately from the agent; the **same digest** in dev and test; trace a rollback to the commit and the known-good artifact | agent VM, apps | 5-10 |
| W15 | Gate an analytics deployment | ADF + private storage (Bicep); managed-VNet IR + approved managed PE; scoped Blob roles; ADF Utilities validate and export in the pipeline | Bad schema, duplicate ID and stale batch each blocked independently; replaying a good batch makes no duplicates | ADF, IR | 3-8 |
| W16 | Rebuild and recover | `./lab final`: delete everything except platform, rebuild from Git (timed), release, one unseen fault, scorecard | Recover the previous release, verify the original request, measured recovery time; `cost leftovers` = empty | all, briefly | 8-15 |

### 5.1 W01, the first runnable 90-minute lab (built and selftested first)

- **Requirement.** "The platform team needs the hub network defined in Git and deployed
  reproducibly: same input, same resource IDs, no changes on the second run."
- **Prerequisites.** `./lab login` + `./lab bootstrap` done; Azure DevOps project and the empty
  `azlab-platform` repo; `./lab doctor` green. Cost: none (VNets and subnets are free).
- **Files.** `infra/stacks/net/main.bicep`, `infra/env/dev/net.bicepparam`, `infra/bicepconfig.json`,
  `evidence/W01/`.
- **Steps.** `az bicep build`; `az deployment group what-if -g rg-azlab-net …` (expect Create ×2);
  `az deployment group create … --name net-<shortsha>` (tag `azlab:commit`); what-if again (expect
  NoChange, or explained noise); deploy again; push to Azure Repos.
- **Test.** `vnet-hub` is exactly 10.10.0.0/16 with `snet-probe` 10.10.1.0/24; the last deployment's
  `azlab:commit` is on `origin/main`; a fresh what-if from a clean checkout shows no change to the VNet;
  `evidence/W01/` holds both resource IDs and the two preview outcomes with their timestamps.
- **Cleanup.** None needed. The VNet stays for W02.

### 5.2 Ticket anatomy (every learn lab and incident)

`ticket.md` (learner) contains: the requirement or incident symptom first · caller and environment ·
prerequisites · est. time · **cost drivers and window** · files to touch · diagram or packet-path table ·
**Expected observations** (learn labs only) · constraints (repair through Git, no portal hot-fixes) ·
cleanup · **Test** line.
`.lab/solution.md` (instructor): fault key · first decisive observation · rejected explanations ·
narrow repair diff · allowed and denied retests · the expected observations *of the fault*.

## 6. Incident catalog (symptom-first; root cause = spoiler)

All incidents run on the current baseline (`min_week`). The fault arrives either **out of band**
(an `az` change, playing a colleague's portal hot-fix) or as a **merged commit** (a bad PR). The
fix must go through Git and the pipeline. Verify checks the Activity Log caller (the pipeline UAMI)
and that the deployment's `azlab:commit` is on `origin/main`.

| Domain | IDs | Examples (ticket symptom → root cause) | Needs | Wave |
|---|---|---|---|---|
| **N** Network core | N01-N11 | hub→app works one way (peering Initiated) · new app subnet unreachable (address space not synced) · Disconnected after remote VNet recreated · one probe subnet can't reach app (discard UDR) · 8080 times out everywhere, listener fine (shadowing NSG) · **reset** instead of timeout (guest nftables reject; IP flow verify says Allow) · connection refused (listener bound to 127.0.0.1) · subnet NSG allows, NIC NSG denies · ASG membership lost on NIC recreate · portal NSG hot-fix vanishes each run (inline `securityRules` are authoritative) · all egress and telemetry dead (0/0 to a missing next hop) | net, vms | 1 |
| **O** Observability | O01-O06 | no Syslog rows (DCR association missing; check agent → DCR → ingestion timing) · connection monitor green while app is down (wrong port) · alert never fired (window/aggregation) · alert never resolves (`autoMitigate`) · flow logs empty (storage in another region / disabled) · ingestion stops at noon (daily cap) | observe | 1 |
| **F** Firewall | F01-F05 | Allow in the log but timeout (missing return route, asymmetric) · telemetry stops after the firewall rollout (AMA egress not allowed) · allowed FQDN denied (network rules are evaluated before application rules) · forwarded traffic dropped (`allowForwardedTraffic` on the wrong side) · rule change has no effect (policy not associated / RCG priority) | fw | 1 |
| **P** Private platform | P01-P06 | app 500 on fixture (zone unlinked from the app's VNet → public IP → storage denies) · vm-tools resolves app publicly (zone not linked) · 403 AuthorizationPermissionMismatch (Reader instead of a data-plane role) · default host or SCM reachable from internet · agent deploy fails on SCM (missing `scm` record) · PE stuck Pending (connection not approved) | app | 1 |
| **H** Hybrid | H01-H04 | on-prem reaches hub, not app (gateway transit / `useRemoteGateways`) · prefix missing (FRR prefix-list) · BGP down (ASN or peer IP) · one-way traffic (no return route on-prem) | vpn or simulated | 2 |
| **G** Governance | G01-G06 | remediation Failed (assignment MI lacks a role) · public storage reported compliant (wrong alias/condition) · Deny blocks the pipeline (fix the template, not an exemption) · DINE never deploys (`existenceCondition`) · diagnostic setting flips every run (two owners) · surprise non-compliance (exemption expired / wrong scope) | policy | 2 |
| **E** Edge | E01-E09 | 502 on /demo (Private Link pending) · origin "unhealthy", app fine (probe path/protocol) · App Service 404 via AFD (origin host header) · stale assets after release (no purge / query-string key) · API responses cached · legit requests 403 (WAF rule too broad) · direct origin still public · 404 with no origin log (unmatched route) · domain stuck Pending (TXT name) | edge | 2 |
| **D** Delivery | D01-D07 | "no matching federated identity record" (issuer/subject copied wrong) · private agent can't resolve SCM · test runs a different build than dev (rebuild per stage) · PR merged without what-if (path filter) · release waits forever (check misconfigured) · rollback shipped the wrong version (re-ran the pipeline instead of redeploying the artifact) · retries hide failures (unbounded, exit code swallowed) | ado, app | 2 |
| **A** Analytics | A01-A06 | ADF run fails (managed PE not approved) · bad batch passed (column count, not schema) · duplicates after replay (append, not idempotent) · stale batch accepted (file mtime vs manifest timestamp) · ADF changes vanish after release (publish path) · IR outside the managed VNet | data | 2 |
| **B** Practical / final | B01-B02 | W10 practical (3 drawn from N/P/F pools: DNS, routing/peering, filtering) · W16 final (rebuild + unseen fault + rollback) | varies | 1/2 |

That is **~55 incidents** plus 16 learn labs. Wave 1 (~32): N, O, F, P, B01. Wave 2: the rest.

## 7. Assessment

### 7.1 Evidence records

`./lab evidence -- <command>` (and every `./lab probe`/`matrix`) writes
`evidence/<lab>/<run-id>.json`. Each record holds: `run_id` (UTC time + random, also sent as
`X-Lab-Run`), `commit`, `environment`, `timestamp`, `caller` (VM or agent or edge + the az
identity), `command`, `exit`, `expected` (from the ticket) and `measured` (from the output), plus
`simulated` (true/false) and `status` (pass/fail/pending). Expected and measured are always
separate fields.

### 7.2 Diagnosis file and rubric

`evidence/<id>/diagnosis.md`, headings fixed by the template:

| Field | 0 | 1 | 2 |
|---|---|---|---|
| Caller | missing | named | exact source (VM, NIC IP, identity) |
| Destination | missing | name or IP | name → resolver answer → IP:port |
| Hypothesis | none | stated | stated + **one rejected explanation** with the evidence that rejected it |
| Decisive evidence | none | some output | the **first decisive observation**: command, excerpt, timestamp |
| Repair | portal / out of band | via Git, broad | via Git, **narrow** diff, deployed by the pipeline |
| Retest | none | allowed path | allowed path **and** denied control |
| Recovery | not shown | stated | measured (probe and pipeline timestamps) |

`./lab verify` checks the machine-checkable parts: fields present, the commit exists, live state is
correct, probes pass, the denied control is still denied. `./lab grade` prints the rubric with the
auto-checked cells filled in, leaving the narrative cells for review.

### 7.3 Practice modes

- `./lab practical` (W10): 3 hidden faults from the DNS, routing/peering and filtering pools,
  30 min each, scored. A localization over 30 min counts as a fail for that fault.
- `./lab final` (W16): a clean rebuild timed from Git, a release, one unseen fault and a rollback.

### 7.4 Weekly KPIs (`./lab kpi` → `evidence/scorecard/week-nn.md`)

| KPI | Computation | Source |
|---|---|---|
| Bicep adoption | Stack- or deployment-managed resources / in-scope resources in `rg-azlab-*` | Resource Graph vs `az stack list` and deployment history |
| Required-check coverage | Promotions with all checks recorded / attempts reaching the protected stage, split into passed / blocked / missing | Azure DevOps REST (runs, approvals, checks) |
| Change fail rate and recovery | Releases needing intervention / promoted releases; time to verified recovery | Pipeline timestamps + connection-monitor results |
| Private-path availability | Passing / completed probes per path; missed probes, window and sample size shown separately | `NWConnectionMonitorTestResult` (KQL) |

### 7.5 Completion criteria (`./lab progress`)

Clean rebuild (W16) · four Connected peerings (W04) · hub and spoke traffic tests (W04) · denied flow
(W07) · working alert (W06) · policy denial and remediation (W11) · private-origin failover (W13) ·
blocked bad-data release (W15) · verified rollback (W14/W16) · 30-min fault localization (W10) ·
simulations and untested dependencies labelled · metered leftovers listed after cleanup (W16).

## 8. Framework

| Area | Commands |
|---|---|
| Account and safety | `login`, `init` (subscription, region, suffix, ADO org/project), `doctor` (tools, login, guard tag, quotas, provider registration, region SKUs, budget, reaper, ADO, leftovers), `bootstrap` |
| Lifecycle | `up`, `pause`, `resume`, `down [--all]`, `addon up\|down\|extend <fw\|vpn\|edge\|bastion> [--ttl]`, `checkpoint Wnn` |
| Scenario core (same as the siblings) | `list`, `start <id\|random>`, `ticket`, `hint`, `verify`, `diff`, `solution`, `solve`, `reset`, `stop`, `status`, `selftest <id\|wave1\|learn\|addon:fw>` |
| Diagnosis helpers | `probe <caller> <dst:port>`, `matrix`, `run <vm> '<cmd>'`, `console <vm>`, `capture <vm> <secs>`, `kql <file>`, `evidence -- <cmd>` |
| Assessment | `grade`, `practical`, `final`, `kpi`, `progress` |
| Cost | `cost estimate\|actual\|leftovers` |

Verify helpers (`lib/az.sh`): `peering_state`, `effective_routes`, `next_hop`, `ip_flow`,
`effective_nsg`, `probe_json`, `kql_rows` (with a bounded wait), `stack_clean` (no drift for one stack,
using targeted property checks because what-if noise is a known limit), `deployed_from_main`,
`activity_caller`, `policy_state`, `afd_probe_state`, plus the shared `check`, `check_eventually` and
`verdict` from `lib/common.sh`.

Pinned tools (`versions.env`): Azure CLI (in a venv under `cache/`, or a system package checked by
`doctor`; decided in Phase 0) · Bicep CLI (sha256-checked in `cache/bin`, and/or compiler pinning
through `bicepconfig.json` if the Dec 2026 CLI feature fits) · `azure-devops` CLI extension ·
`@microsoft/azure-data-factory-utilities` (runs on the agent) · Ubuntu image version · every
`resourceType@apiVersion` the course uses.

## 9. Costs

List prices in USD, pay-as-you-go, **measured 2026-12-07** with `./lab cost estimate northeurope` (the lab region) and
`./lab cost compare swedencentral northeurope westeurope` (public Retail Prices API). Only Firewall Basic differs
materially between the three regions (VM and Log Analytics differ by a few percent).

| Metered item | List price | Exists | Teardown |
|---|---|---|---|
| VM Standard_B2ats_v2 (×3-5) | $0.0102/h running (swedencentral $0.00972, westeurope $0.0108); OS disk E4 $2.40/month, billed even when deallocated | W03 onward | `pause` / `down` |
| Standard public IP | $0.005/h ($3.65/month) | with fw, vpn, vm-onprem | with its stack |
| Log Analytics | first 5 GB/month free, then $2.76/GB ($2.99 in swedencentral); daily cap 0.2 GB | W06 onward | platform |
| VNet flow logs / Traffic Analytics | first 5 GB free, then $0.50/GB / $2.30/GB at 60-min ($3.50 at 10-min) | W06 runs | `observe` |
| Connection Monitor | first 10 tests free, then $0.30/test/month; the list also shows a "Standard Connection Monitoring" meter at $3.00 per unit - what it counts is checked when W06 is built | W06 onward | `observe` |
| Azure Firewall **Basic** (+2 public IPs) | $0.395/h + $0.065/GB - listed in **northeurope** (the lab region), westeurope and 6 other EU regions, **not in swedencentral** (only the Virtual WAN hub variant) | **TTL windows** W07, W10, W16 | `addon down fw` |
| Azure Firewall Standard (fallback) | $1.25/h + $0.07/h per capacity unit + $0.016/GB | same windows | same |
| VPN Gateway VpnGw1AZ (+ public IP, vm-onprem) | $0.21/h; S2S connection $0.015/h | **TTL window** W09 | `addon down vpn` |
| Front Door Premium | **$330/month base** (commercial zones; US Gov $412.50), billed hourly while the profile exists, even if disabled | **TTL windows** W12-W13, W16 | `addon down edge` |
| App Service B1 Linux | $0.018/h ($13.14/month) | W08-W16 | per week |
| Private endpoint | $0.01/h each ($7.30/month) + $0.01/GB | W08 onward | with app/data |
| Private DNS zone | $0.50/zone/month (first 25) | W08 onward | with `net` |
| ADF managed VNet | pipeline activity $1/h, data movement $0.25/h (keep IR TTL short) | W15 | `data` |
| ACR Basic (D7) | $0.1666/day (~$5/month) | W02 onward | platform |
| Bastion Standard (optional) | $0.29/h | on demand | `addon down bastion` |

**Course total**, if addons stay inside their windows and VMs are paused: **≈ $80-150 over 16 weeks**.
The failure mode is forgetting things: AFD Premium ≈ $11/day, Firewall Standard ≈ $30/day, idle
private endpoints add up. That's why D1 (hard cap), D2 and the reaper exist.
**Building the lab** (my selftests) costs extra: Phase 0 is capped at $5 (fw and edge gates deferred to Phases 2 and 4), and each phase gate is
estimated and reported (§10).

## 10. Build plan (phases with gates, like the siblings)

| Phase | Deliverable | **Gate** |
|---|---|---|
| **0 Cloud spike** (cap $5; fw and edge deferred, §13) | `versions.env`, `lib/common.sh` (copied), `lib/az.sh`, `./lab login/init/doctor/bootstrap/cost`, platform stack, reaper | Proven and logged: (a) `AZURE_CONFIG_DIR` isolation and the subscription guard; (b) Run Command and serial console survive a deny-all NSG and a 0/0 UDR to a missing hop; (c) deploy/delete times for net+vms and VpnGw1AZ (fw Basic → Phase 2, AFD + Private Link → Phase 4); (f) the reaper deletes an expired test stack; (g) `cost leftovers` sees NetworkWatcherRG children; (h) LA ingestion and alert latency measured, so ticket windows are real; (i) ADO federated SC with a UAMI (issuer/subject format of the day); (j) quotas on your subscription |
| **1 Framework + W01-W03** | Full CLI, ticket template, evidence writer, `checkpoint`, `matrix`, pilots N05 + N06 | `selftest W01 W02 W03 N05 N06` all `broken:ok fixed:ok`; incident start ≤ 5 min; `down` → zero leftovers |
| **2 Network** | W04-W08; wave-1 N, O, F, P; `practical` | **First, before W07 is written** (deferred from Phase 0, `./lab spike fw`): (e) Firewall Basic deploys in northeurope, and whether it must share the VNet's RG; fw deploy/delete times. Then `selftest wave1` green; fw selftests in one batched window; gate cost reported |
| **3 Hybrid + governance** | W09-W11; H, G; simulated FRR variant | `selftest` green; simulated evidence labelled |
| **4 Edge** | W12-W13; E (domain tests auto-pending without a domain) | **First, before W12 is written** (deferred from Phase 0, `./lab spike edge`, deleted the same session): (d) **AFD Private Link to an App Service B1 origin works**, otherwise which tier is needed; AFD deploy/delete times. Then `selftest addon:edge` in ≤ 2 windows |
| **5 Delivery + data** | W14-W16; D, A; `kpi`, `progress`, `final` | `final` run end to end, rebuild time recorded; `kpi` scorecard produced |
| **6 Docs** | README, CATALOG (generated), FAULTS (fidelity, what isn't real), COSTS, INTERVIEW-QUESTIONS (AZ-104/AZ-700/AZ-400 style, linked to labs); root README: "five offline labs + one cloud lab" with a cost warning | Links valid; every catalog row has a scenario |

## 11. Risks

| Risk | Mitigation |
|---|---|
| Spend runs away (a forgotten AFD or firewall) | Hard cap (D1), budget alerts, TTL reaper, cost banner on every command, `cost leftovers` in W16 |
| Reaper deletes the firewall but spoke UDRs still point at 10.10.0.4 | `doctor` detects "route to a missing firewall"; `./lab up` restores peering-only routing. F-incidents teach the same blackhole |
| Eventual consistency (LA ingestion, policy scans, AFD propagation, PE approval) | Every wait is `check_eventually` with a window measured in Phase 0; selftest uses short windows only for the known-broken run |
| SKU and API churn (non-AZ VPN SKUs retired Sept 2026, NSG flow logs retiring, Bicep releases) | Pins in `versions.env`, `doctor` checks, Phase 0 re-verification, `selftest` after bumps |
| New-subscription quotas (vCPU, public IPs) | `doctor` checks quotas; small SKUs; at most 5 VMs |
| Corporate tenant restrictions | D1: a separate tenant |
| Free hosted parallelism not granted | Self-hosted agent from day 1 (D5) |
| Global name collisions and soft delete (KV, LA) | Suffix from `uniqueString`; no purge protection in the lab KV; LA deleted with `--force` |
| what-if noise read as drift | Stack-scoped targeted checks; what-if's limits are taught explicitly in W01 |
| Spoilers | `.lab/` convention plus a CATALOG spoiler banner, as in the siblings |
| Selftest cost and time | Batches grouped by addon window; gate cost logged per phase |

## 12. Verified constraints and sources (checked 2026-12-07; re-verified in Phase 0)

| Constraint | Source |
|---|---|
| Bastion Developer: no VNet peering, no native-client (CLI) connections; native client needs Standard+ | [Bastion SKU comparison](https://learn.microsoft.com/en-us/azure/bastion/bastion-sku-comparison) |
| App Service private endpoints: Basic, Standard, PremiumV2/V3/V4, IsolatedV2 | [App Service private endpoints](https://learn.microsoft.com/en-us/azure/app-service/overview-private-endpoint) |
| Private Link to origin requires **AFD Premium**; App Service supported as an origin (not slots). Whether a B1 plan works as an AFD Private Link origin conflicts between sources → **Phase 0 (d)** | [AFD Private Link](https://learn.microsoft.com/en-us/azure/frontdoor/private-link) |
| AFD Premium base fee $330/month, billed hourly while the profile exists | [AFD pricing](https://azure.microsoft.com/en-us/pricing/details/frontdoor/) · [Understanding pricing](https://learn.microsoft.com/en-us/azure/frontdoor/understanding-pricing) |
| Firewall Basic needs `AzureFirewallManagementSubnet` (/26) and a management NIC; limited regions | [Firewall management NIC](https://learn.microsoft.com/en-us/azure/firewall/management-nic) · [Firewall design guide](https://learn.microsoft.com/en-us/azure/networking/design-guide/azure-firewall) |
| Firewall stop/start (deallocate) is a PowerShell operation; structured `AZFW*` tables recommended | [Firewall FAQ](https://learn.microsoft.com/en-us/azure/firewall/firewall-faq) · [Firewall log tables](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/microsoft-network-azurefirewalls) |
| VPN Gateway non-AZ SKUs (VpnGw1-5) retire Sept 2026 → use AZ SKUs; Basic can't be upgraded | [VPN Gateway what's new](https://learn.microsoft.com/en-us/azure/vpn-gateway/whats-new) · [SKU upgrade](https://learn.microsoft.com/en-us/azure/vpn-gateway/gateway-sku-upgrade) |
| NSG flow logs: no new ones since 30 Jun 2025, retire 30 Sep 2027 → VNet flow logs | [Network monitoring guide](https://learn.microsoft.com/en-us/azure/networking/design-guide/monitor) |
| Private projects: one free hosted job (60 min/run, 1,800 min/month) only after a grant request; self-hosted job free | [Microsoft-hosted agents](https://learn.microsoft.com/en-us/azure/devops/pipelines/agents/hosted?view=azure-devops) |
| Course references named in the PDF (Bicep, what-if limits, AZ-700 exercises, peering, routing, NSG, PE DNS, Connection Monitor, DCR, flow logs, packet capture, policy, AFD, ADF, approvals, DORA) | Linked per ticket, next to the constraint they back |

---

## 13. History and phase results

### Phase 0 (started 2026-12-07): offline part done, cloud gates wait for a subscription

Answers to §0: D3 region swedencentral first, then **northeurope** after the Firewall finding below; D1 no subscription yet;
D5 an Azure DevOps org is being created; downloads approved into the gitignored `cache/`.

Built: `lab` (tools, login, init, bootstrap, doctor, status, cost, spike, console, env, sh, down),
`lib/{common,az,fetch,cost,spike}.sh`, `versions.env`, `infra/bootstrap/` (subscription stack: 8 RGs,
workspace, action group, deployer UAMI, reaper Logic App, conditional RBAC delegation, budget),
`infra/spike/` (mgmt, fw, vpn, edge, reaper-test), `infra/cloud-init/listener.yaml`, `infra/prices.tsv`.

| Gate | Result |
|---|---|
| Tools | **PASS**: az 2.93.0 (Windows ZIP, Content-MD5 checked, sha256 pinned), Bicep 0.49.2, jq 1.8.2, ShellCheck 0.11.0 (each pinned to its GitHub release digest), 577 MB in `cache/`; az uses the pinned Bicep (`bicep.use_binary_from_path`) |
| Offline | **PASS**: all 8 templates build and lint clean (API versions bumped to the linter's recent list: Network 2026-03-01, Compute 2026-04-01, Web 2025-03-01, Storage 2025-06-01, DCR 2024-03-11, budgets 2026-06-01); ShellCheck clean |
| (k) prices | **PASS**: §9 now holds measured list prices. Finding: **Firewall Basic has no price in swedencentral** (only "Basic Secured Virtual Hub"), so it is very probably not offered there: W07 would need Standard ($1.25/h vs $0.395/h, ≈ +$10 over the course and ≈ +$10 for the selftests) or the region moves to northeurope/westeurope (all other prices equal). **Decision: northeurope** (default in `versions.env`, `./lab init` uses it). Every catalog item has a northeurope price; the fw gate still proves Basic deploys there |
| (a)-(c), (f)-(j) | Waiting for a subscription and `./lab login` |
| (d), (e) | **Deferred** (decided 2026-12-10): Front Door and Firewall are the costly gates (AFD Premium bills $330/month base while it exists, Firewall Basic $0.395/h). (e) moves to the start of Phase 2, (d) to the start of Phase 4; `infra/spike/{fw,edge}.bicep` stay as they are. Risk accepted: W07 and W12 designs assume Basic deploys in northeurope and AFD Private Link reaches a B1 origin until those gates run. Phase 0 cap lowered to $5 |

Deviations and lessons:
* **D4 amended**: Phase 0 runs in **Git Bash on Windows** (the machine Claude works on). The lab
  supports both: `MSYS_NO_PATHCONV=1`; az is run as `python.exe -IBm azure.cli` (not through `az.cmd`,
  which mangles quotes); CRLF is stripped from az and jq output; native ucrt64 `curl`/`openssl` get Windows
  paths or stdin. `.gitattributes` forces LF.
* Global meters in the Retail Prices API include US Gov and operator zones: the price tool keeps
  `Global`/`Zone 1` only (AFD Premium showed $412.50 before that fix).
* New subnets are private by default, so `infra/spike/mgmt.bicep` sets `defaultOutboundAccess` explicitly
  per gate. Gates (b) and (h) decide the course's egress design before W03.
