<#
.SYNOPSIS
Runs one confirmed stage of a single-domain forest rename.
.DESCRIPTION
Use an elevated Enterprise Admin session on a domain member control station
with AD, DNS, rendom and Group Policy management tools. Use a new, local,
administrator-protected directory and retain it through all stages.
Verify system-state backups, recovery procedures, application compatibility,
DNS, SYSVOL and replication health before starting. The PDC must host DNS.

Run Plan, Dns, Upload, Prepare, Execute, Repair, Clean, End separately.
Review Domainlist.xml before Upload. Verify DNS replication and delegation
before Upload and AD replication before Prepare and Execute. Execute restarts
DCs. Wait for convergence and verify every DC before Repair. Check DNS suffixes,
client restarts, GPOs, trusts and applications before removing aliases with
Clean. Verify replication before End. Never discard state or retry blindly
after a partial failure; inspect Dclist.xml and the actual forest first.

.PARAMETER stage
Runs one stage in order: Plan, Dns, Upload, Prepare, Execute, Repair, Clean,
End. Execute restarts domain controllers. Verify the forest between stages.

.PARAMETER workDirectory
Local directory for the XML files and saved rename state. Plan requires a
path that does not yet exist. Use the same protected directory for every stage.

.PARAMETER newDomain
Required for Plan and not accepted for later stages. Supply a DNS name that
differs from the current domain. The first label becomes the uppercase NetBIOS
name and must be at most 15 characters and not entirely numeric.

.EXAMPLE
.\Rename-ActiveDirectoryDomain.ps1 -stage Plan -newDomain corp.example -workDirectory C:\Rename01

Exports the current forest and prepares the rename plan for review.

.EXAMPLE
.\Rename-ActiveDirectoryDomain.ps1 -stage Dns -workDirectory C:\Rename01 -WhatIf

Previews the DNS stage after Plan without creating a zone or advancing the stage.

.NOTES
Original author: Simon Lee
#>

#Requires -RunAsAdministrator
#Requires -Version 5.1

[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param (
    [Parameter(Mandatory)]
    [ValidateSet('Plan', 'Dns', 'Upload', 'Prepare', 'Execute', 'Repair', 'Clean', 'End')]
    [string]$stage,

    [Parameter(Mandatory)]
    [string]$workDirectory,

    [string]$newDomain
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

function Invoke-RenameTool {
    param([string]$tool, [string[]]$arguments)
    & $tool @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$tool $arguments failed with exit code $LASTEXITCODE. Inspect the rename state before retrying."
    }
}

function ConvertTo-RenamePlanXml {
    param([string]$path, $plan)

    $document = [xml]::new()
    $document.XmlResolver = $null
    $document.Load($path)
    $entries = @($document.Forest.Domain)
    $root = @($entries | Where-Object { $_.DNSname -eq $plan.oldDomain })
    if ($root.Count -ne 1 -or $root[0].NetBiosName -ne $plan.oldNetBios) {
        throw 'Domainlist.xml does not uniquely identify the expected domain.'
    }
    $root[0].DNSname = $plan.newDomain
    $root[0].NetBiosName = $plan.newNetBios
    foreach ($entry in $entries) {
        foreach ($partition in 'DomainDnsZones', 'ForestDnsZones') {
            if ($entry.DNSname -eq "$partition.$($plan.oldDomain)") {
                $entry.DNSname = "$partition.$($plan.newDomain)"
            }
        }
    }
    $writer = [System.Xml.XmlTextWriter]::new($path, [Text.Encoding]::Unicode)
    try {
        $writer.Formatting = 'Indented'
        $document.Save($writer)
    } finally { $writer.Dispose() }
}

$nextStage = @{
    Plan = 'Dns'; Dns = 'Upload'; Upload = 'Prepare'; Prepare = 'Execute'
    Execute = 'Repair'; Repair = 'Clean'; Clean = 'End'; End = 'Complete'
}
$workDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($workDirectory)
$stateFile = Join-Path $workDirectory 'RenameState.json'
$xmlFile = Join-Path $workDirectory 'Domainlist.xml'
if ($stage -eq 'Plan') {
    if (-not $newDomain) { throw 'Plan requires -newDomain.' }
    $newDomain = Get-ValidatedDomainName -domainName $newDomain
    if (Test-Path -LiteralPath $workDirectory) { throw 'Choose a new working directory for Plan.' }
} else {
    if ($PSBoundParameters.ContainsKey('newDomain')) { throw 'Specify -newDomain only for Plan.' }
    $plan = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    if ($plan.nextStage -ne $stage) { throw "Expected stage '$($plan.nextStage)', not '$stage'." }
    if ((Get-FileHash -LiteralPath $xmlFile).Hash -ne $plan.xmlHash) {
        throw 'Domainlist.xml changed after Plan. Inspect the working directory.'
    }
}

$domain = Get-ADDomain
$forest = Get-ADForest
if (@($forest.Domains).Count -ne 1 -or $forest.RootDomain -ne $domain.DNSRoot -or -not $domain.DNSRoot) {
    throw 'Only single-domain forests are supported.'
}
if ($stage -eq 'Plan') {
    if ($newDomain -eq $domain.DNSRoot) { throw 'The new domain must differ from the current domain.' }
    $plan = [pscustomobject]@{
        domainId   = [string]$domain.ObjectGUID
        oldDomain  = $domain.DNSRoot
        oldNetBios = $domain.NetBIOSName
        newDomain  = $newDomain
        newNetBios = $newDomain.Split('.')[0].ToUpperInvariant()
        xmlHash    = $null
        nextStage  = $null
    }
}
$afterRename = $stage -in 'Repair', 'Clean', 'End'
$expectedDomain = if ($afterRename) { $plan.newDomain } else { $plan.oldDomain }
$expectedNetBios = if ($afterRename) { $plan.newNetBios } else { $plan.oldNetBios }
if ([string]$domain.ObjectGUID -ne $plan.domainId -or $domain.DNSRoot -ne $expectedDomain -or
    $domain.NetBIOSName -ne $expectedNetBios) {
    throw "The current domain does not match the expected identity for $stage."
}
if (Get-ADReplicationFailure -Target $forest.RootDomain -Scope Forest) {
    throw 'Resolve AD replication failures before proceeding.'
}
if ($afterRename) {
    $controllers = @(Get-ADDomainController -Filter *)
    if (-not $controllers.Count) { throw 'No domain controllers were found.' }
    foreach ($controller in $controllers) {
        $replica = Get-ADDomain -Server $controller.HostName
        if ($replica.DNSRoot -ne $expectedDomain -or $replica.NetBIOSName -ne $expectedNetBios -or
            [string]$replica.ObjectGUID -ne $plan.domainId) {
            throw "Rename not verified on '$($controller.HostName)'."
        }
    }
}

$target = "$($plan.oldDomain) ($($plan.oldNetBios)) -> $($plan.newDomain) ($($plan.newNetBios))"
$action = switch ($stage) {
    'Execute' { 'Execute forest rename and restart domain controllers' }
    'Clean' { 'Remove old domain aliases after verifying all clients and applications' }
    default { "Run rename stage $stage" }
}
if (-not $PSCmdlet.ShouldProcess($target, $action)) { return }
if ($stage -eq 'Plan') {
    Get-Command rendom.exe, gpfixup.exe -CommandType Application -ErrorAction Stop | Out-Null
    New-Item -Path $workDirectory -ItemType Directory | Out-Null
}
Push-Location -LiteralPath $workDirectory
try {
    switch ($stage) {
        'Plan' {
            Invoke-RenameTool rendom.exe /list
            Copy-Item -LiteralPath $xmlFile -Destination 'Domainlist.original.xml'
            ConvertTo-RenamePlanXml $xmlFile $plan
            Invoke-RenameTool rendom.exe /showforest
            $plan.xmlHash = (Get-FileHash -LiteralPath $xmlFile).Hash
        }
        'Dns' {
            $zones = Get-DnsServerZone -ComputerName $domain.PDCEmulator
            if ($zones | Where-Object { $_.ZoneName -eq $plan.newDomain }) {
                throw 'The target DNS zone already exists. Verify ownership and configuration before proceeding.'
            }
            Add-DnsServerPrimaryZone -ComputerName $domain.PDCEmulator -Name $plan.newDomain `
                -ReplicationScope Forest -DynamicUpdate Secure
        }
        'Repair' {
            $options = @("/olddns:$($plan.oldDomain)", "/newdns:$($plan.newDomain)")
            if ($plan.oldNetBios -ne $plan.newNetBios) {
                $options += "/oldnb:$($plan.oldNetBios)", "/newnb:$($plan.newNetBios)"
            }
            Invoke-RenameTool gpfixup.exe $options
        }
        default { Invoke-RenameTool rendom.exe "/$($stage.ToLowerInvariant())" }
    }
    $plan.nextStage = $nextStage[$stage]
    $plan | ConvertTo-Json | Set-Content -LiteralPath $stateFile -Encoding UTF8
    Write-Output "Stage $stage succeeded. Next: $($plan.nextStage)."
} finally { Pop-Location }
