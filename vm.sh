#!/usr/bin/env bash
# ============================================================================
# dev-vm helper — start, stop, connect, resize your dev VM
# ============================================================================
# Usage:
#   ./vm.sh deploy       — Deploy/update the Bicep template
#   ./vm.sh start        — Start the VM
#   ./vm.sh stop         — Deallocate the VM ($0 compute cost)
#   ./vm.sh ssh          — SSH into the VM via Tailscale
#   ./vm.sh code [path]  — Open VS Code via Remote-SSH over Tailscale
#   ./vm.sh status       — Show VM power state
#   ./vm.sh resize B4ms  — Resize (must be deallocated first)
#   ./vm.sh destroy      — Delete everything (asks for confirmation)
#   ./vm.sh serial       — Connect via Azure Serial Console (emergency)
#   ./vm.sh logs         — Show cloud-init log via serial console
# ============================================================================

set -euo pipefail

# --- Load config from .env ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/.env" ]; then
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/.env"
else
  echo "⚠ No .env file found. Copy .env.example to .env and fill in your values."
  echo "  cp .env.example .env"
  exit 1
fi

# --- Defaults (overridden by .env) ---
SUBSCRIPTION="${AZURE_SUBSCRIPTION:-}"
RG="${AZURE_DEV_RG:-dev-vm-rg}"
VM="${AZURE_DEV_VM:-dev-vm}"
LOCATION="${AZURE_DEV_LOCATION:-germanywestcentral}"
ADMIN_USER="${AZURE_DEV_USER:-dev}"
SSH_KEY="${SSH_KEY_PATH:-$HOME/.ssh/id_ed25519.pub}"
TS_KEY="${TAILSCALE_AUTH_KEY:-}"

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${GREEN}▸${NC} $*"; }
warn()  { echo -e "${YELLOW}▸${NC} $*"; }
error() { echo -e "${RED}▸${NC} $*" >&2; }
hint()  { echo -e "${CYAN}  ↳${NC} $*"; }

ensure_subscription() {
  if [ -n "$SUBSCRIPTION" ]; then
    az account set --subscription "$SUBSCRIPTION" 2>/dev/null
  fi
}

case "${1:-help}" in

  deploy)
    # Validate required config
    if [ -z "$TS_KEY" ]; then
      error "TAILSCALE_AUTH_KEY is not set in .env"
      echo ""
      echo "To generate one:"
      echo "  1. Go to https://login.tailscale.com/admin/settings/keys"
      echo "  2. Click 'Generate auth key'"
      echo "  3. Enable 'Reusable' (recommended)"
      echo "  4. Paste the key into .env"
      exit 1
    fi
    if [ ! -f "$SSH_KEY" ]; then
      error "SSH public key not found at $SSH_KEY"
      echo "Generate one with: ssh-keygen -t ed25519"
      exit 1
    fi

    ensure_subscription
    info "Creating resource group $RG in $LOCATION..."
    az group create -n "$RG" -l "$LOCATION" --output none 2>/dev/null || true

    info "Deploying Bicep template..."
    az deployment group create \
      -g "$RG" \
      -f "$SCRIPT_DIR/main.bicep" \
      -p sshPublicKey="$(cat "$SSH_KEY")" \
      -p tailscaleAuthKey="$TS_KEY" \
      -p vmName="$VM" \
      --query "properties.outputs" \
      -o table

    echo ""
    info "Deployment complete!"
    info "Cloud-init is now provisioning the VM (takes ~5 min)."
    info "Once ready, connect with: ${GREEN}./vm.sh ssh${NC}"
    hint "Check Tailscale admin: https://login.tailscale.com/admin/machines"
    hint "If stuck, check logs: ./vm.sh serial"
    ;;

  start)
    ensure_subscription
    info "Starting $VM..."
    az vm start -g "$RG" -n "$VM"
    info "VM started. Tailscale will reconnect in ~10 seconds."
    hint "Connect with: ./vm.sh ssh"
    ;;

  stop)
    ensure_subscription
    info "Deallocating $VM (compute cost → \$0)..."
    az vm deallocate -g "$RG" -n "$VM"
    info "VM deallocated. Storage cost only (~\$5/mo)."
    ;;

  ssh)
    info "Connecting via Tailscale to ${ADMIN_USER}@${VM}..."
    ssh -o ConnectTimeout=10 "${ADMIN_USER}@${VM}" || {
      error "Connection failed. Possible causes:"
      echo "  - VM is deallocated (run: ./vm.sh start)"
      echo "  - Tailscale not connected (check: tailscale status)"
      echo "  - VM still provisioning (wait a few minutes)"
      echo "  - Try with IP: ssh ${ADMIN_USER}@\$(tailscale status | grep ${VM} | awk '{print \$1}')"
      exit 1
    }
    ;;

  code)
    # Optional path argument: ./vm.sh code projects/repo-name
    # Paths are relative to /home/$ADMIN_USER/ (the home directory)
    REMOTE_PATH="${2:-projects}"
    # Strip leading slash or ~/ if provided
    REMOTE_PATH="${REMOTE_PATH#/}"
    REMOTE_PATH="${REMOTE_PATH#~/}"
    FULL_PATH="/home/${ADMIN_USER}/${REMOTE_PATH}"

    info "Opening VS Code via Remote-SSH to ${VM}:${FULL_PATH}..."
    # VS Code resolves Tailscale MagicDNS hostnames via SSH
    code --remote "ssh-remote+${ADMIN_USER}@${VM}" "${FULL_PATH}"
    ;;

  status)
    ensure_subscription
    STATE=$(az vm get-instance-view -g "$RG" -n "$VM" \
      --query "instanceView.statuses[?starts_with(code, 'PowerState/')].displayStatus" -o tsv 2>/dev/null)
    echo -e "Azure:     ${STATE:-unknown}"

    # Also check Tailscale status if available
    if command -v tailscale &>/dev/null; then
      TS_STATUS=$(tailscale status 2>/dev/null | grep "$VM" || echo "not found")
      echo -e "Tailscale: ${TS_STATUS}"
    fi
    ;;

  resize)
    SIZE="${2:-}"
    if [ -z "$SIZE" ]; then
      echo "Usage: ./vm.sh resize <size>"
      echo "Examples: B2s, B2ms, B4ms, D4s_v5"
      exit 1
    fi
    [[ "$SIZE" == Standard_* ]] || SIZE="Standard_${SIZE}"
    ensure_subscription
    warn "Resizing to ${SIZE} (VM must be deallocated)..."
    az vm resize -g "$RG" -n "$VM" --size "$SIZE"
    info "Resized to ${SIZE}. Run ./vm.sh start to boot."
    ;;

  serial)
    ensure_subscription
    info "Connecting via Azure Serial Console (emergency access)..."
    hint "This works even without Tailscale or SSH."
    az serial-console connect -g "$RG" -n "$VM"
    ;;

  logs)
    ensure_subscription
    info "Fetching cloud-init log via serial run-command..."
    az vm run-command invoke -g "$RG" -n "$VM" \
      --command-id RunShellScript \
      --scripts "tail -50 /var/log/cloud-init-output.log" \
      --query "value[0].message" -o tsv
    ;;

  destroy)
    warn "This will DELETE the resource group '${RG}' and EVERYTHING in it."
    warn "This includes: VM, disks, NAT gateway, virtual network."
    read -rp "Type the resource group name to confirm: " CONFIRM
    if [ "$CONFIRM" = "$RG" ]; then
      ensure_subscription
      az group delete -n "$RG" --yes --no-wait
      info "Deletion started (runs in background)."
      hint "Also remove the machine from Tailscale: https://login.tailscale.com/admin/machines"
    else
      error "Aborted."
    fi
    ;;

  help|*)
    echo "Usage: ./vm.sh <command>"
    echo ""
    echo "Commands:"
    echo "  deploy       Deploy/update the Bicep template"
    echo "  start        Start the VM"
    echo "  stop         Deallocate the VM (\$0 compute)"
    echo "  ssh          SSH into the VM via Tailscale"
    echo "  code [path]  Open VS Code Remote-SSH (e.g., code projects/repo)"
    echo "  status       Show VM power state + Tailscale status"
    echo "  resize SIZE  Resize VM (e.g., resize B4ms)"
    echo "  serial       Azure Serial Console (emergency access)"
    echo "  logs         View cloud-init provisioning log"
    echo "  destroy      Delete everything"
    echo ""
    echo "Config: edit .env (copy from .env.example)"
    ;;
esac
