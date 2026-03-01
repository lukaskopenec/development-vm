# Azure Dev VM — Claude Code + VS Code Remote SSH over Tailscale

A Bicep template for a zero-public-IP Azure dev VM, connected entirely via Tailscale. Optimized for AI-assisted development with Claude Code.

## What's included

- **Ubuntu 24.04 LTS** on Standard_B2ms (2 vCPU / 8 GB RAM)
- **64 GB Premium SSD** for fast npm/pip installs and builds
- **Node.js 22 LTS**, **Python 3**, **Docker**, **Git**, **tmux**
- **Claude Code** pre-installed globally
- **Tailscale SSH** for private networking — no public IP, zero attack surface
- **SSH agent forwarding** — your Git credentials never touch the VM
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

### 1. Create account and install

Go to [tailscale.com](https://tailscale.com) and sign up (free tier is plenty). Download and install Tailscale on your dev machine, then run `tailscale up`.

### 2. Generate auth key

- Go to [admin.tailscale.com/settings/keys](https://login.tailscale.com/admin/settings/keys)
- Click **Generate auth key**
- Enable **Reusable** (so the VM can reconnect after reboots)
- Optionally add a tag like `tag:dev-vm`
- Set expiry to 90 days (you'll need to rotate it after that)
- Copy the key — it starts with `tskey-auth-`

### 3. Enable MagicDNS

- Go to [admin.tailscale.com/dns](https://login.tailscale.com/admin/dns)
- Ensure MagicDNS is enabled
- This lets you `ssh dev@dev-vm` instead of using IP addresses

### 4. Configure Tailscale ACL for SSH

Go to [login.tailscale.com/admin/acls](https://login.tailscale.com/admin/acls) and ensure your policy includes an `ssh` section that allows access. Replace the default `ssh` section with:

```jsonc
"ssh": [
    {
        "action": "accept",
        "src":    ["autogroup:member"],
        "dst":    ["tag:dev-vm"],
        "users":  ["autogroup:nonroot", "root"]
    }
]
```

This scopes SSH access to devices tagged `tag:dev-vm` only. The tag is assigned automatically when the VM authenticates with an auth key that has the tag applied (see step 2). Using `accept` instead of `check` avoids browser re-authentication prompts that would break VS Code Remote-SSH.

## One-time local SSH setup

SSH agent forwarding lets the VM use your local SSH keys for Git operations (GitHub, Azure DevOps, etc.) without ever copying credentials to the VM. Your private key never leaves your local machine.

### Windows

In an **admin PowerShell**, enable the system-wide SSH agent:

```powershell
Set-Service ssh-agent -StartupType Automatic
Start-Service ssh-agent
ssh-add $env:USERPROFILE\.ssh\id_ed25519
```

Verify from **any new terminal** (PowerShell, VS Code terminal):

```powershell
ssh-add -l
# Should show your key
```

> **Note:** Git Bash ships its own SSH client that doesn't use the Windows agent. Use PowerShell or VS Code's terminal instead.

### macOS / Linux

The agent usually runs automatically. If not:

```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/id_ed25519
```

To persist across reboots, add to `~/.ssh/config`:

```
AddKeysToAgent yes
```

On macOS, also add:

```
UseKeychain yes
```

### SSH config (all platforms)

Add this to your SSH config file:
- **Windows:** `%USERPROFILE%\.ssh\config`
- **macOS/Linux:** `~/.ssh/config`

```
Host dev-vm
    HostName dev-vm
    User dev
    ForwardAgent yes
```

Note: no `IdentityFile` is needed — Tailscale SSH handles authentication via your Tailscale identity. `ForwardAgent yes` forwards your local SSH keys to the VM for Git operations.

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

# 6. Verify agent forwarding (on the VM)
ssh-add -l            # Should show your local key
ssh -T git@github.com # Should greet you by name

# 7. First-time Claude Code setup (on the VM)
claude                # Follow the login prompt
```

## Git authentication via agent forwarding

Your local SSH key is forwarded to the VM through the Tailscale SSH tunnel. This means you can clone and push to any Git host where your key is registered — without storing any credentials on the VM.

### GitHub

Add your public key at [github.com/settings/keys](https://github.com/settings/keys), then on the VM:

```bash
cd ~/projects
git clone git@github.com:your-org/your-repo.git
```

### Azure DevOps (on-prem or hosted)

Add your public key in Azure DevOps → User settings → **SSH Public Keys**, then use the SSH clone URL:

```bash
cd ~/projects
git clone ssh://devops.yourcompany.com:22/Collection/Project/_git/RepoName
```

### Verify it works

On the VM, run:

```bash
ssh-add -l              # Shows your forwarded key
ssh -T git@github.com   # "Hi <user>! You've successfully authenticated..."
```

If `ssh-add -l` says "Could not open a connection to your authentication agent," your local SSH agent isn't running — see the local SSH setup section above.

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
2. Ensure your `~/.ssh/config` has the `dev-vm` entry (see above)
3. Connect via Remote-SSH (or just run `./vm.sh code`)
4. Install the **Claude Code** extension on the remote
5. Open extension settings → enable **"Allow Dangerously Skip Permissions"**

VS Code automatically forwards any ports your dev server listens on (Storybook, Vite, Next.js, etc.). Check the **Ports panel** in VS Code to see active forwards.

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
| `ssh-add -l` fails on VM | Local SSH agent not running — see local SSH setup section |
| `ssh-add -l` works locally but not on VM | Disconnect and reconnect with `ssh -A dev@dev-vm` or check `ForwardAgent yes` in SSH config |
| Agent works in PowerShell but not Git Bash | Git Bash uses its own SSH client — use PowerShell or VS Code terminal |
| SSH access denied by Tailscale policy | Update ACL at login.tailscale.com/admin/acls — see Tailscale ACL section |
| Need emergency access | `./vm.sh serial` — Azure Serial Console works without any network |
| Auth key expired | Generate a new key, update `.env`, run `./vm.sh deploy` |
| Port forwarding not working | Check the Ports panel in VS Code (Ctrl+Shift+P → "Ports: Focus") |
| SSH daemon crashed / can't reconnect | Use `./vm.sh serial`, then `sudo systemctl restart ssh` |
| Out of memory (OOM) | Consider resizing to B4ms, or reduce concurrent processes |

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
- **Tailscale SSH** handles authentication — no SSH keys stored on the VM
- **SSH agent forwarding** for Git — credentials never leave your local machine
- **NAT Gateway** for outbound internet (apt, npm, Docker pulls)
- **Azure Serial Console** as out-of-band emergency access
