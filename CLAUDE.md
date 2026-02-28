# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Azure Dev VM — an Infrastructure-as-Code project that deploys a secure, private Azure Ubuntu VM for Claude Code development via VS Code Remote-SSH over Tailscale. Zero public IP attack surface; all access through encrypted Tailscale tunnel.

## Key Files

- **main.bicep** — Azure infrastructure definition (VM, VNet, NSG, NAT Gateway, auto-shutdown)
- **cloud-init.yaml** — First-boot provisioning (Node.js 22, Docker, Python 3, Tailscale, Claude Code, tmux)
- **vm.sh** — Bash CLI for VM lifecycle management
- **.env** / **.env.example** — Configuration (Azure subscription, Tailscale auth key, SSH key path)

## Commands (via vm.sh)

```bash
./vm.sh deploy          # Deploy/update Bicep template to Azure
./vm.sh start           # Start deallocated VM
./vm.sh stop            # Deallocate VM (storage-only cost)
./vm.sh ssh             # SSH into VM via Tailscale
./vm.sh code            # Open VS Code Remote-SSH
./vm.sh status          # Show Azure + Tailscale status
./vm.sh resize <SIZE>   # Change VM size (B2s/B2ms/B4ms/D4s_v5)
./vm.sh logs            # View cloud-init provisioning logs
./vm.sh serial          # Azure Serial Console (emergency access)
./vm.sh destroy         # Delete entire resource group
```

Deployment requires: `cp .env.example .env`, fill in `AZURE_SUBSCRIPTION` and `TAILSCALE_AUTH_KEY`, then `./vm.sh deploy`.

## Architecture

**Security model**: NSG denies all inbound traffic. VM has only a private IP (10.0.0.0/24). Outbound internet via NAT Gateway. All SSH/VS Code access through Tailscale MagicDNS (`ssh dev@dev-vm`).

**Infrastructure**: Bicep deploys a single resource group containing: VM (Ubuntu 24.04 LTS), VNet, NSG, NAT Gateway, NIC, and auto-shutdown schedule (22:00 CET).

**Provisioning**: cloud-init runs once on first boot — installs packages, configures Tailscale, sets up tmux/git, creates workspace at `/home/dev/projects`, reboots.

**Cost pattern**: Deallocate when idle (`./vm.sh stop`) to pay only storage (~$9/mo vs ~$65/mo running 24/7). Resize on-demand for heavier workloads.

## Working with This Codebase

- **Bicep changes** in `main.bicep` are applied via `./vm.sh deploy` (incremental deployment)
- **Provisioning changes** in `cloud-init.yaml` only run on first boot; existing VMs need `./vm.sh destroy` + redeploy or manual SSH configuration
- **vm.sh** sources `.env` for all configuration; validate with `./vm.sh status`
- `.env` is git-ignored and contains secrets (Tailscale auth key, Azure subscription ID)
- The Tailscale auth key must be a **reusable** key for cloud-init to auto-connect
