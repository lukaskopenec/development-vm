// ============================================================================
// Azure Dev VM — Claude Code + VS Code Remote SSH over Tailscale
// ============================================================================
// Deploy:
//   az deployment group create -g <rg> -f main.bicep \
//     -p sshPublicKey="$(cat ~/.ssh/id_ed25519.pub)" \
//     -p tailscaleAuthKey="tskey-auth-xxxxx"
//
// No public IP — all access is via Tailscale.
// Outbound internet is provided by a NAT Gateway.
// ============================================================================

@description('Name of the virtual machine (also used as Tailscale hostname)')
param vmName string = 'dev-vm'

@description('VM size (resize anytime while deallocated)')
@allowed([
  'Standard_B2s'
  'Standard_B2ms'
  'Standard_B4ms'
  'Standard_D4s_v5'
])
param vmSize string = 'Standard_B2ms'

@description('Admin username')
param adminUsername string = 'dev'

@description('SSH public key (paste your ~/.ssh/id_ed25519.pub content)')
@secure()
param sshPublicKey string

@description('Tailscale auth key (generate at https://login.tailscale.com/admin/settings/keys)')
@secure()
param tailscaleAuthKey string

@description('Auto-shutdown time in HHmm format (UTC). 2100 UTC = 22:00 CET')
param autoShutdownTime string = '2100'

@description('Auto-shutdown timezone')
param autoShutdownTimezone string = 'Central European Standard Time'

@description('OS disk size in GB')
param osDiskSizeGB int = 64

@description('Email for auto-shutdown notification (15 min warning)')
param notificationEmail string = ''

@description('Location (defaults to resource group location)')
param location string = resourceGroup().location

// ============================================================================
// Variables
// ============================================================================

var vnetName = '${vmName}-vnet'
var subnetName = '${vmName}-subnet'
var nsgName = '${vmName}-nsg'
var nicName = '${vmName}-nic'
var natGwName = '${vmName}-natgw'
var natGwIpName = '${vmName}-natgw-pip'
var osDiskName = '${vmName}-osdisk'

// Inject Tailscale auth key and hostname into cloud-init
var cloudInitRaw = loadTextContent('cloud-init.yaml')
var cloudInitWithKey = replace(
  replace(cloudInitRaw, '__TAILSCALE_AUTH_KEY__', tailscaleAuthKey),
  '__VM_HOSTNAME__', vmName
)

// ============================================================================
// Network Security Group — deny all inbound (Tailscale uses outbound only)
// ============================================================================

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-01-01' = {
  name: nsgName
  location: location
  properties: {
    securityRules: [
      {
        name: 'Deny-All-Inbound'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// ============================================================================
// NAT Gateway — provides outbound internet (no public IP on the VM)
// ============================================================================

resource natGwIp 'Microsoft.Network/publicIPAddresses@2024-01-01' = {
  name: natGwIpName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource natGw 'Microsoft.Network/natGateways@2024-01-01' = {
  name: natGwName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIpAddresses: [
      {
        id: natGwIp.id
      }
    ]
    idleTimeoutInMinutes: 10
  }
}

// ============================================================================
// Virtual Network + Subnet (with NAT Gateway)
// ============================================================================

resource vnet 'Microsoft.Network/virtualNetworks@2024-01-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.0.0.0/24'
      ]
    }
    subnets: [
      {
        name: subnetName
        properties: {
          addressPrefix: '10.0.0.0/24'
          networkSecurityGroup: {
            id: nsg.id
          }
          natGateway: {
            id: natGw.id
          }
        }
      }
    ]
  }
}

// ============================================================================
// Network Interface (private IP only — no public IP)
// ============================================================================

resource nic 'Microsoft.Network/networkInterfaces@2024-01-01' = {
  name: nicName
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: {
            id: vnet.properties.subnets[0].id
          }
          privateIPAllocationMethod: 'Dynamic'
        }
      }
    ]
  }
}

// ============================================================================
// Virtual Machine
// ============================================================================

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: vmName
  location: location
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: vmName
      adminUsername: adminUsername
      customData: base64(cloudInitWithKey)
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        name: osDiskName
        createOption: 'FromImage'
        diskSizeGB: osDiskSizeGB
        managedDisk: {
          storageAccountType: 'Premium_LRS'
        }
        deleteOption: 'Delete'
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
          properties: {
            deleteOption: 'Delete'
          }
        }
      ]
    }
    diagnosticsProfile: {
      bootDiagnostics: {
        enabled: true
      }
    }
  }
}

// ============================================================================
// Auto-shutdown schedule
// ============================================================================

resource autoShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = {
  name: 'shutdown-computevm-${vmName}'
  location: location
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: {
      time: autoShutdownTime
    }
    timeZoneId: autoShutdownTimezone
    notificationSettings: {
      status: empty(notificationEmail) ? 'Disabled' : 'Enabled'
      timeInMinutes: 15
      notificationLocale: 'en'
      emailRecipient: notificationEmail
    }
    targetResourceId: vm.id
  }
}

// ============================================================================
// Outputs
// ============================================================================

output vmName string = vm.name
output adminUsername string = adminUsername
output resourceGroupName string = resourceGroup().name
output tailscaleConnect string = 'ssh ${adminUsername}@${vmName}'
output startCommand string = 'az vm start -g ${resourceGroup().name} -n ${vm.name}'
output stopCommand string = 'az vm deallocate -g ${resourceGroup().name} -n ${vm.name}'
output resizeCommand string = 'az vm resize -g ${resourceGroup().name} -n ${vm.name} --size Standard_B4ms'
output serialConsole string = 'az serial-console connect -g ${resourceGroup().name} -n ${vm.name}'
