$location = "westus2" # any region that is available in your Azure subscription
$resourceGroupName = "mate-azure-task-17"

$virtualNetworkName = "todoapp"
$vnetAddressPrefix = "10.20.30.0/24"
$webSubnetName = "webservers"
$webSubnetIpRange = "10.20.30.0/26"
$mngSubnetName = "management"
$mngSubnetIpRange = "10.20.30.128/26"

$sshKeyName = "linuxboxsshkey"
$sshKeyPublicKey = Get-Content "~/.ssh/id_rsa.pub"

$vmImage = "Ubuntu2204"
$vmSize = "Standard_B2s"
$webVmName = "webserver"
$jumpboxVmName = "jumpbox"
$dnsLabel = "matetask" + (Get-Random -Count 1)

$privateDnsZoneName = "or.nottodo"


Write-Host "Creating a resource group $resourceGroupName ..."
New-AzResourceGroup -Name $resourceGroupName -Location $location

Write-Host "Creating web network security group..."
$webHttpRule = New-AzNetworkSecurityRuleConfig -Name "web" -Description "Allow HTTP" `
   -Access Allow -Protocol Tcp -Direction Inbound -Priority 100 -SourceAddressPrefix `
   Internet -SourcePortRange * -DestinationAddressPrefix * -DestinationPortRange 80,443
$webNsg = New-AzNetworkSecurityGroup -ResourceGroupName $resourceGroupName -Location $location -Name `
   $webSubnetName -SecurityRules $webHttpRule

Write-Host "Creating mngSubnet network security group..."
$mngSshRule = New-AzNetworkSecurityRuleConfig -Name "ssh" -Description "Allow SSH" `
   -Access Allow -Protocol Tcp -Direction Inbound -Priority 100 -SourceAddressPrefix `
   Internet -SourcePortRange * -DestinationAddressPrefix * -DestinationPortRange 22
$mngNsg = New-AzNetworkSecurityGroup -ResourceGroupName $resourceGroupName -Location $location -Name `
   $mngSubnetName -SecurityRules $mngSshRule

Write-Host "Creating a virtual network ..."
$webSubnet = New-AzVirtualNetworkSubnetConfig -Name $webSubnetName -AddressPrefix $webSubnetIpRange -NetworkSecurityGroup $webNsg
$mngSubnet = New-AzVirtualNetworkSubnetConfig -Name $mngSubnetName -AddressPrefix $mngSubnetIpRange -NetworkSecurityGroup $mngNsg
$virtualNetwork = New-AzVirtualNetwork -Name $virtualNetworkName -ResourceGroupName $resourceGroupName -Location $location -AddressPrefix $vnetAddressPrefix -Subnet $webSubnet,$mngSubnet

Write-Host "Creating a SSH key resource ..."
New-AzSshKey -Name $sshKeyName -ResourceGroupName $resourceGroupName -PublicKey $sshKeyPublicKey

Write-Host "Creating a web server VM ..."
# --- get VNet / subnets ---
$vnet = Get-AzVirtualNetwork -ResourceGroupName $resourceGroupName -Name $virtualNetworkName
$webSubnet = $vnet.Subnets | Where-Object { $_.Name -eq $webSubnetName }

# --- admin user
$adminUsername = "azureuser"
$adminPassword = ConvertTo-SecureString ("P@" + (New-Guid).Guid) -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential ($adminUsername, $adminPassword)

# --- WEB NIC (NO Public IP) ---
$webIpCfg = New-AzNetworkInterfaceIpConfig -Name "ipconfig1" -SubnetId $webSubnet.Id
$webNic = New-AzNetworkInterface -Name "$webVmName-nic" -ResourceGroupName $resourceGroupName -Location $location -IpConfiguration $webIpCfg

# --- WEB VM config ---
$webVmConfig = New-AzVMConfig -VMName $webVmName -VMSize $vmSize |
  Set-AzVMOperatingSystem -Linux -ComputerName $webVmName -Credential $cred -DisablePasswordAuthentication |
  Set-AzVMSourceImage -PublisherName Canonical -Offer "0001-com-ubuntu-server-jammy" -Skus "22_04-lts-gen2" -Version "latest" |
  Add-AzVMNetworkInterface -Id $webNic.Id |
  Add-AzVMSshPublicKey -KeyData $sshKeyPublicKey -Path "/home/$adminUsername/.ssh/authorized_keys"

New-AzVM -ResourceGroupName $resourceGroupName -Location $location -VM $webVmConfig
$Params = @{
    ResourceGroupName  = $resourceGroupName
    VMName             = $webVmName
    Name               = 'CustomScript'
    Publisher          = 'Microsoft.Azure.Extensions'
    ExtensionType      = 'CustomScript'
    TypeHandlerVersion = '2.1'
    Settings          = @{fileUris = @('https://raw.githubusercontent.com/KyryloKilin/azure_task_17_work_with_dns/main/install-app.sh'); commandToExecute = './install-app.sh'}
 }
Set-AzVMExtension @Params

Write-Host "Creating a public IP ..."
$publicIP = New-AzPublicIpAddress -Name $jumpboxVmName -ResourceGroupName $resourceGroupName -Location $location -Sku Standard -AllocationMethod Static -DomainNameLabel $dnsLabel
Write-Host "Creating a management VM ..."
New-AzVm `
-ResourceGroupName $resourceGroupName `
-Name $jumpboxVmName `
-Location $location `
-image $vmImage `
-size $vmSize `
-SubnetName $mngSubnetName `
-VirtualNetworkName $virtualNetworkName `
-SshKeyName $sshKeyName `
-PublicIpAddressName $jumpboxVmName `
-Credential $cred


# Write your code here  -> 
Write-Host "Creating Private DNS zone..."
$dnsZone = New-AzPrivateDnsZone -ResourceGroupName $resourceGroupName -Name $privateDnsZoneName

Write-Host "Linking Private DNS zone to VNet with auto-registration..."
$vnet = Get-AzVirtualNetwork -ResourceGroupName $resourceGroupName -Name $virtualNetworkName

New-AzPrivateDnsVirtualNetworkLink `
  -ResourceGroupName $resourceGroupName `
  -ZoneName $privateDnsZoneName `
  -Name "${virtualNetworkName}-link" `
  -VirtualNetworkId $vnet.Id `
  -EnableRegistration

Write-Host "Creating CNAME todo -> webserver.$privateDnsZoneName ..."
$rs = New-AzPrivateDnsRecordSet `
  -ResourceGroupName $resourceGroupName `
  -ZoneName $privateDnsZoneName `
  -Name "todo" `
  -RecordType CNAME `
  -Ttl 3600

$rs = Add-AzPrivateDnsRecordConfig -RecordSet $rs -Cname "$webVmName.$privateDnsZoneName"
Set-AzPrivateDnsRecordSet -RecordSet $rs
