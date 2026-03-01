# ============================================================================
# dev-vm helper — start, stop, connect, resize your dev VM
# ============================================================================
# Usage:
#   .\vm.ps1 deploy       — Deploy/update the Bicep template
#   .\vm.ps1 start        — Start the VM
#   .\vm.ps1 stop         — Deallocate the VM ($0 compute cost)
#   .\vm.ps1 ssh          — SSH into the VM via Tailscale
#   .\vm.ps1 code         — Open VS Code via Remote-SSH over Tailscale
#   .\vm.ps1 status       — Show VM power state
#   .\vm.ps1 resize B4ms  — Resize (must be deallocated first)
#   .\vm.ps1 destroy      — Delete everything (asks for confirmation)
#   .\vm.ps1 serial       — Connect via Azure Serial Console (emergency)
#   .\vm.ps1 logs         — Show cloud-init log via serial console
# ============================================================================

param(
    [Parameter(Position = 0)]
    [string]$Command = "help",

    [Parameter(Position = 1)]
    [string]$Arg
)

$ErrorActionPreference = "Stop"

# --- Load config from .env ---
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$EnvFile = Join-Path $ScriptDir ".env"

if (Test-Path $EnvFile) {
    Get-Content $EnvFile | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith("#")) {
            $parts = $line -split "=", 2
            if ($parts.Count -eq 2) {
                [Environment]::SetEnvironmentVariable($parts[0].Trim(), $parts[1].Trim(), "Process")
            }
        }
    }
} else {
    Write-Host "No .env file found. Copy .env.example to .env and fill in your values." -ForegroundColor Yellow
    Write-Host "  cp .env.example .env"
    exit 1
}

# --- Defaults (overridden by .env) ---
$Subscription = $env:AZURE_SUBSCRIPTION
$RG           = if ($env:AZURE_DEV_RG)       { $env:AZURE_DEV_RG }       else { "dev-vm-rg" }
$VM           = if ($env:AZURE_DEV_VM)       { $env:AZURE_DEV_VM }       else { "dev-vm" }
$Location     = if ($env:AZURE_DEV_LOCATION) { $env:AZURE_DEV_LOCATION } else { "germanywestcentral" }
$AdminUser    = if ($env:AZURE_DEV_USER)     { $env:AZURE_DEV_USER }     else { "dev" }
$SshKey       = if ($env:SSH_KEY_PATH)       { $env:SSH_KEY_PATH }       else { "$env:USERPROFILE\.ssh\id_ed25519.pub" }
$TsKey        = $env:TAILSCALE_AUTH_KEY

# --- Helpers ---
function Info  { param($msg) Write-Host "$([char]0x25B8) $msg" -ForegroundColor Green }
function Warn  { param($msg) Write-Host "$([char]0x25B8) $msg" -ForegroundColor Yellow }
function Error { param($msg) Write-Host "$([char]0x25B8) $msg" -ForegroundColor Red }
function Hint  { param($msg) Write-Host "  $([char]0x21B3) $msg" -ForegroundColor Cyan }

function Set-Subscription {
    if ($Subscription) {
        az account set --subscription $Subscription 2>$null
    }
}

# --- Commands ---
switch ($Command) {

    "deploy" {
        if (-not $TsKey) {
            Error "TAILSCALE_AUTH_KEY is not set in .env"
            Write-Host ""
            Write-Host "To generate one:"
            Write-Host "  1. Go to https://login.tailscale.com/admin/settings/keys"
            Write-Host "  2. Click 'Generate auth key'"
            Write-Host "  3. Enable 'Reusable' (recommended)"
            Write-Host "  4. Paste the key into .env"
            exit 1
        }
        if (-not (Test-Path $SshKey)) {
            Error "SSH public key not found at $SshKey"
            Write-Host "Generate one with: ssh-keygen -t ed25519"
            exit 1
        }

        Set-Subscription
        Info "Creating resource group $RG in $Location..."
        az group create -n $RG -l $Location --output none 2>$null

        Info "Deploying Bicep template..."
        $pubKey = Get-Content $SshKey -Raw
        az deployment group create `
            -g $RG `
            -f (Join-Path $ScriptDir "main.bicep") `
            -p sshPublicKey=$pubKey `
            -p tailscaleAuthKey=$TsKey `
            -p vmName=$VM `
            --query "properties.outputs" `
            -o table

        Write-Host ""
        Info "Deployment complete!"
        Info "Cloud-init is now provisioning the VM (takes ~5 min)."
        Info "Once ready, connect with: .\vm.ps1 ssh"
        Hint "Check Tailscale admin: https://login.tailscale.com/admin/machines"
        Hint "If stuck, check logs: .\vm.ps1 serial"
    }

    "start" {
        Set-Subscription
        Info "Starting $VM..."
        az vm start -g $RG -n $VM
        Info "VM started. Tailscale will reconnect in ~10 seconds."
        Hint "Connect with: .\vm.ps1 ssh"
    }

    "stop" {
        Set-Subscription
        Info "Deallocating $VM (compute cost -> `$0)..."
        az vm deallocate -g $RG -n $VM
        Info "VM deallocated. Storage cost only (~`$5/mo)."
    }

    "ssh" {
        Info "Connecting via Tailscale to ${AdminUser}@${VM}..."
        ssh -o ConnectTimeout=10 "${AdminUser}@${VM}"
        if ($LASTEXITCODE -ne 0) {
            Error "Connection failed. Possible causes:"
            Write-Host "  - VM is deallocated (run: .\vm.ps1 start)"
            Write-Host "  - Tailscale not connected (check: tailscale status)"
            Write-Host "  - VM still provisioning (wait a few minutes)"
            exit 1
        }
    }

    "code" {
        Info "Opening VS Code via Remote-SSH to ${VM}..."
        code --remote "ssh-remote+${AdminUser}@${VM}" /home/${AdminUser}/projects
    }

    "status" {
        Set-Subscription
        $state = az vm get-instance-view -g $RG -n $VM `
            --query "instanceView.statuses[?starts_with(code, 'PowerState/')].displayStatus" -o tsv 2>$null
        if (-not $state) { $state = "unknown" }
        Write-Host "Azure:     $state"

        if (Get-Command tailscale -ErrorAction SilentlyContinue) {
            $tsStatus = tailscale status 2>$null | Select-String $VM
            if ($tsStatus) {
                Write-Host "Tailscale: $tsStatus"
            } else {
                Write-Host "Tailscale: not found"
            }
        }
    }

    "resize" {
        if (-not $Arg) {
            Write-Host "Usage: .\vm.ps1 resize <size>"
            Write-Host "Examples: B2s, B2ms, B4ms, D4s_v5"
            exit 1
        }
        $size = $Arg
        if (-not $size.StartsWith("Standard_")) { $size = "Standard_$size" }

        Set-Subscription
        Warn "Resizing to $size (VM must be deallocated)..."
        az vm resize -g $RG -n $VM --size $size
        Info "Resized to $size. Run .\vm.ps1 start to boot."
    }

    "serial" {
        Set-Subscription
        Info "Connecting via Azure Serial Console (emergency access)..."
        Hint "This works even without Tailscale or SSH."
        az serial-console connect -g $RG -n $VM
    }

    "logs" {
        Set-Subscription
        Info "Fetching cloud-init log via serial run-command..."
        az vm run-command invoke -g $RG -n $VM `
            --command-id RunShellScript `
            --scripts "tail -50 /var/log/cloud-init-output.log" `
            --query "value[0].message" -o tsv
    }

    "destroy" {
        Warn "This will DELETE the resource group '$RG' and EVERYTHING in it."
        Warn "This includes: VM, disks, NAT gateway, virtual network."
        $confirm = Read-Host "Type the resource group name to confirm"
        if ($confirm -eq $RG) {
            Set-Subscription
            az group delete -n $RG --yes --no-wait
            Info "Deletion started (runs in background)."
            Hint "Also remove the machine from Tailscale: https://login.tailscale.com/admin/machines"
        } else {
            Error "Aborted."
        }
    }

    default {
        Write-Host "Usage: .\vm.ps1 <command>"
        Write-Host ""
        Write-Host "Commands:"
        Write-Host "  deploy       Deploy/update the Bicep template"
        Write-Host "  start        Start the VM"
        Write-Host "  stop         Deallocate the VM (`$0 compute)"
        Write-Host "  ssh          SSH into the VM via Tailscale"
        Write-Host "  code         Open VS Code Remote-SSH via Tailscale"
        Write-Host "  status       Show VM power state + Tailscale status"
        Write-Host "  resize SIZE  Resize VM (e.g., resize B4ms)"
        Write-Host "  serial       Azure Serial Console (emergency access)"
        Write-Host "  logs         View cloud-init provisioning log"
        Write-Host "  destroy      Delete everything"
        Write-Host ""
        Write-Host "Config: edit .env (copy from .env.example)"
    }
}
