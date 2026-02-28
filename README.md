# Azure Dev VM — Claude Code + VS Code Remote SSH over Tailscale

A Bicep template for a zero-public-IP Azure dev VM, connected entirely via Tailscale. Optimized for AI-assisted development with Claude Code.

## What's included

- **Ubuntu 24.04 LTS** on Standard_B2ms (2 vCPU / 8 GB RAM)
- **64 GB Premium SSD** for fast npm/pip installs and builds
- **Node.js 22 LTS**, **Python 3**, **Docker**, **Git**, **tmux**
- **Claude Code** pre-installed globally
- **Tailscale** for private networking — no public IP, zero attack surface
- **NAT Gateway** for outbound internet access
- **Auto-shutdown at 22:00 CET** (safety net)
- **Azure Serial Console** as emergency backdoor (works without network)

## Cost estimate

| Scenario | Monthly cost |
|---|---|
| Running 24/7 | ~$65 (VM $60 + NAT GW ~$4 + disk) |
| Running 12h/day (with auto-shutdown) | ~$40 |
| Deallocated (storage + NAT GW) | ~$9 |

## Prerequisites

1. [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) installed and logged in (`az login`)
2. An SSH key pair (`ssh-keygen -t ed25519` if you don't have one)
3. [Tailscale](https://tailscale.com/download) installed on your local machine
4. A Tailscale auth key (see setup below)

## One-time Tailscale setup

1. **Create account**: Go to [tailscale.com](https://tailscale.com) and sign up (free tier is plenty)
2. **Install locally**: Download and install Tailscale on your dev machine, then run `tailscale up`
3. **Generate auth key**:
   - Go to [admin.tailscale.com/settings/keys](https://login.tailscale.com/admin/settings/keys)
   - Click **Generate auth key**
   - Enable **Reusable** (so the VM can reconnect after reboots)
   - Optionally add a tag like `tag:dev-vm`
   - Set expiry to 90 days (you'll need to rotate it after that)
   - Copy the key — it starts with `tskey-auth-`
4. **Enable MagicDNS** (should be on by default):
   - Go to [admin.tailscale.com/dns](https://login.tailscale.com/admin/dns)
   - Ensure MagicDNS is enabled
   - This lets you `ssh dev@dev-vm` instead of using IP addresses

## Quick start

```bash
# 1. Configure
cp .env.example .env
# Edit .env — fill in AZURE_SUBSCRIPTION and TAILSCALE_AUTH_KEY

# 2. Deploy
chmod +x vm.sh
./vm.sh deploy

# 3. Wait ~5 minutes for cloud-init to finish
#    Check progress at: https://login.tailscale.com/admin/machines
#    The VM will appear as "dev-vm" once Tailscale connects.

# 4. Connect
./vm.sh ssh

# 5. Verify everything is installed (on the VM)
node --version        # v22.x
docker --version      # Docker 27.x
claude --version      # Claude Code
python3 --version     # Python 3.12+
tmux -V               # tmux 3.4+
tailscale status      # Should show connected

# 6. First-time Claude Code setup (on the VM)
claude                # Follow the login prompt
```

## Daily workflow

```bash
# Morning: start VM and open VS Code
./vm.sh start
# Wait ~10 seconds for Tailscale to reconnect
./vm.sh code          # Opens VS Code Remote-SSH via Tailscale

# Work all day with Claude Code in VS Code...
# Port forwarding happens automatically — open localhost:3000 in your local browser

# Evening: VM auto-shuts down at 22:00 CET
# Or manually: ./vm.sh stop
```

## VS Code setup (first time)

1. Install the **Remote - SSH** extension in VS Code
2. Add the VM to your SSH config (`~/.ssh/config`):
   ```
   Host dev-vm
     HostName dev-vm
     User dev
     IdentityFile ~/.ssh/id_ed25519
   ```
3. Connect via Remote-SSH (or just run `./vm.sh code`)
4. Install the **Claude Code** extension on the remote
5. Open extension settings → enable **"Allow Dangerously Skip Permissions"**

VS Code automatically forwards any ports your dev server listens on.

## tmux for Claude Code agent teams

Run multiple Claude instances in parallel:

```bash
# Create a named session
tmux new-session -s work

# Split into panes: Ctrl+A then | for vertical, Ctrl+A then - for horizontal
# (these are the custom bindings from the included .tmux.conf)

# In each pane, run Claude on a different task:
claude --dangerously-skip-permissions "implement the auth module"
# (in another pane)
claude --dangerously-skip-permissions "write tests for the API endpoints"
```

## Resizing on the fly

```bash
./vm.sh stop                    # Must deallocate first
./vm.sh resize B4ms             # Upgrade to 4 vCPU / 16 GB
./vm.sh start                   # Boot with new size (~$120/mo rate)

# When done, resize back:
./vm.sh stop
./vm.sh resize B2ms
./vm.sh start
```

## Troubleshooting

| Problem | Solution |
|---|---|
| Can't SSH after deploy | Wait 5 min for cloud-init, check Tailscale admin for the machine |
| VM not in Tailscale | Check auth key validity, run `./vm.sh logs` to see cloud-init output |
| Tailscale connected but SSH hangs | Ensure `tailscale up` is running on your local machine |
| Need emergency access | `./vm.sh serial` — Azure Serial Console works without any network |
| Auth key expired | Generate a new key, update `.env`, run `./vm.sh deploy` |
| Port forwarding not working | Check the Ports panel in VS Code (Ctrl+Shift+P → "Ports: Focus") |

## Rotating the Tailscale auth key

Auth keys expire (default 90 days). When yours expires:

1. Generate a new key at [admin.tailscale.com/settings/keys](https://login.tailscale.com/admin/settings/keys)
2. Update `TAILSCALE_AUTH_KEY` in `.env`
3. The existing VM keeps working (it's already authenticated) — the key is only needed for new deployments

## File structure

```
├── main.bicep        # Azure infrastructure (VM, NAT GW, NSG, vnet)
├── cloud-init.yaml   # First-boot provisioning (Node, Docker, Tailscale, Claude)
├── vm.sh             # Helper script for daily operations
├── .env.example      # Configuration template
├── .env              # Your config (git-ignored, contains secrets)
└── README.md         # This file
```

## Security model

- **No public IP** on the VM — zero internet-facing attack surface
- **All inbound traffic denied** at the NSG level
- **Tailscale** provides encrypted WireGuard tunnel for all access
- **SSH key auth only** — no passwords
- **NAT Gateway** for outbound internet (apt, npm, Docker pulls)
- **Azure Serial Console** as out-of-band emergency access
