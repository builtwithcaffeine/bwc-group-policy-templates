<#
.SYNOPSIS
Creates the first domain controller in a new Active Directory forest.

.DESCRIPTION
Installs AD DS and DNS and restarts the server after promotion. Use -WhatIf
to inspect the proposed changes. If role installation requires a restart,
restart the server and rerun this script.

.PARAMETER domainName
DNS name of the new forest root domain, such as corp.example. The first
label becomes the uppercase NetBIOS name and must be at most 15 characters
and not entirely numeric.

.PARAMETER dsrmPassword
Directory Services Restore Mode password as a SecureString. Omit this
mandatory parameter during interactive use to receive a secure prompt.

.PARAMETER includeManagementTools
Requests AD DS management tools even if the role is already installed.

.EXAMPLE
.\New-ADDomainController.ps1 -domainName 'corp.example' -includeManagementTools -WhatIf

Prompts for the DSRM password and previews installation and promotion
without changing the server. The summary does not require -Verbose.

.EXAMPLE
$dsrmPassword = Read-Host 'Directory Services Restore Mode password' -AsSecureString
.\New-ADDomainController.ps1 -domainName 'corp.example' -dsrmPassword $dsrmPassword

Creates the forest after confirmation. Successful promotion restarts the server.
#>

#Requires -RunAsAdministrator
#Requires -Version 5.1

[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param (
    [Parameter(Mandatory)]
    [string]$domainName,

    [Parameter(Mandatory)]
    [ValidateScript({ $_.Length -gt 0 })]
    [SecureString]$dsrmPassword,

    [switch]$includeManagementTools
)

$ErrorActionPreference = 'Stop'

function Get-ValidatedDomainName {
    param([Parameter(Mandatory)][string]$domainName)

    $name = $domainName.Trim().ToLowerInvariant() -replace '\.$', ''
    $labels = $name.Split('.')
    if ($labels.Count -lt 2 -or $name.Length -gt 253 -or $name -match '^[0-9.]+$') {
        throw "Expected a fully qualified DNS domain name, not '$domainName'."
    }
    foreach ($label in $labels) {
        if ($label.Length -gt 63 -or $label -notmatch '^(?!-)[a-z0-9-]+(?<!-)$') {
            throw "Invalid DNS label in '$domainName'."
        }
    }
    if ($labels[0].Length -gt 15 -or $labels[0] -match '^\d+$') {
        throw "The first label must be a non-numeric NetBIOS name of at most 15 characters."
    }
    $name
}

$domainName = Get-ValidatedDomainName -domainName $domainName
$domainNetBiosName = $domainName.Split('.')[0].ToUpperInvariant()
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.PartOfDomain) {
    throw "This computer is already a member of domain '$($computer.Domain)'. This script only creates a new forest."
}

$connected = Get-NetIPInterface -AddressFamily IPv4 -ConnectionState Connected
$addresses = Get-NetIPAddress -AddressFamily IPv4 -AddressState Preferred |
Where-Object {
    $_.InterfaceIndex -in $connected.InterfaceIndex -and
    -not $_.SkipAsSource -and $_.IPAddress -notmatch '^(127\.|169\.254\.|0\.)'
}
if (-not $addresses) {
    throw 'No usable IPv4 address was found on a connected interface.'
}
$feature = Get-WindowsFeature -Name AD-Domain-Services
if ($feature.InstallState -notin 'Available', 'Installed') {
    throw "AD-Domain-Services is unavailable or in unexpected state '$($feature.InstallState)'."
}

$heading = if ($WhatIfPreference) { 'Active Directory preview (no changes)' } else { 'Active Directory deployment plan' }
$tools = if ($includeManagementTools) { 'Include with AD DS' } else { 'Not requested' }
$network = foreach ($address in $addresses) {
    $source = switch ($address.PrefixOrigin) {
        'Dhcp' { 'DHCP' }
        'Manual' { 'Static' }
        default { $address.PrefixOrigin }
    }
    "  IPv4 address     : $($address.IPAddress) ($($address.InterfaceAlias), $source)"
}

Write-Information -InformationAction Continue -MessageData @"

$heading

Current server
  Computer name    : $($computer.Name)
  AD DS role state : $($feature.InstallState)
$($network -join [Environment]::NewLine)

New forest
  Domain type      : Forest root domain
  Forest           : $domainName (new)
  Domain FQDN      : $domainName
  Domain NetBIOS   : $domainNetBiosName
  Functional levels: AD DS defaults for forest and domain

Promotion plan
  Controller FQDN  : $($computer.Name).$domainName
  Role             : First domain controller and DNS server
  Management tools : $tools
  Restart          : Automatic after successful promotion

"@

foreach ($address in $addresses) {
    if ($address.PrefixOrigin -eq 'Dhcp') {
        Write-Warning "$($address.InterfaceAlias) ($($address.IPAddress)) uses DHCP. Configure a static IP address before promotion."
    }
}

if ($feature.InstallState -eq 'Available' -or $includeManagementTools) {
    $action = 'Install AD DS'
    if ($includeManagementTools) {
        $action += ' including management tools'
    }
    if (-not $PSCmdlet.ShouldProcess($computer.Name, $action)) {
        if (-not $WhatIfPreference) { return }
    } else {
        $result = Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools:$includeManagementTools
        if (-not $result.Success) {
            throw 'AD DS feature installation failed.'
        }
        if ($result.RestartNeeded -eq 'Yes') {
            throw 'Restart the server after AD DS installation, then run this script again.'
        }
        if ($result.RestartNeeded -ne 'No') {
            throw "Unexpected restart status '$($result.RestartNeeded)'. Check the server before promotion."
        }
        Write-Information 'AD DS installation succeeded. No restart required before promotion.' -InformationAction Continue
    }
}

if ($PSCmdlet.ShouldProcess($computer.Name, "Create forest '$domainName' with DNS and restart the server")) {
    Install-ADDSForest -InstallDns -CreateDnsDelegation:$false `
        -DomainName $domainName -DomainNetbiosName $domainNetBiosName `
        -SafeModeAdministratorPassword $dsrmPassword -NoRebootOnCompletion:$false -Force
}
