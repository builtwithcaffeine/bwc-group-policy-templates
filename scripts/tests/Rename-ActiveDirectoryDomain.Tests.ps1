BeforeAll {
    $script:renameScript = Join-Path $TestDrive 'Rename-ActiveDirectoryDomain.ps1'
    Get-Content "$PSScriptRoot\..\Rename-ActiveDirectoryDomain.ps1" |
        Where-Object { $_ -ne '#Requires -RunAsAdministrator' } | Set-Content $script:renameScript

    function Get-ADDomain { $fixture.domain }
    function Get-ADForest { @{ Domains = $fixture.domains; RootDomain = $fixture.domain.DNSRoot } }
    function Get-ADReplicationFailure { $fixture.failure }
    function Get-ADDomainController { @{ HostName = 'dc1' } }
    function Get-DnsServerZone { $fixture.zone }
    function Add-DnsServerPrimaryZone {
        param($computerName, $name, $replicationScope, $dynamicUpdate)
        $fixture.created = $PSBoundParameters
    }
    function rendom.exe {
        $fixture.calls += $args[0]
        if ($args[0] -eq '/list') {
            @'
<Forest>
  <Domain><DNSname>old.example</DNSname><NetBiosName>OLD</NetBiosName></Domain>
  <Domain><DNSname>ForestDnsZones.old.example</DNSname></Domain>
  <Domain><DNSname>DomainDnsZones.old.example</DNSname></Domain>
  <Domain><DNSname>other.oldXexample</DNSname></Domain>
</Forest>
'@ | Set-Content .\Domainlist.xml
        }
        Set-Variable -Scope 1 -Name LASTEXITCODE -Value ([int]($args[0] -eq $fixture.failAt))
    }
    function gpfixup.exe {
        $fixture.repair = $args
        Set-Variable -Scope 1 -Name LASTEXITCODE -Value ([int]($fixture.failAt -eq 'gpfixup'))
    }
    function Invoke-TestStage {
        param($stage)
        $options = @{ stage = $stage; workDirectory = $fixture.path; Confirm = $false }
        if ($stage -eq 'Plan') { $options.newDomain = 'Corp.Example' }
        & $renameScript @options
    }
}

Describe 'Single-domain forest rename' {
    BeforeEach {
        Mock Get-Command { } -ParameterFilter { $Name -contains 'rendom.exe' }
        $script:fixture = @{
            domain = @{ DNSRoot = 'old.example'; NetBIOSName = 'OLD'; ObjectGUID = 'domain-1'; PDCEmulator = 'dc1' }
            domains = @('old.example')
            path = Join-Path $TestDrive ([guid]::NewGuid().ToString())
            calls = @()
        }
    }

    It 'updates only the domain and DNS partitions and preserves the original export' {
        Invoke-TestStage Plan
        $xml = [xml](Get-Content "$($fixture.path)\Domainlist.xml" -Raw)
        $xml.Forest.Domain[0].NetBiosName | Should -BeExactly 'CORP'
        $xml.Forest.Domain.DNSname | Should -Be @('corp.example', 'ForestDnsZones.corp.example',
            'DomainDnsZones.corp.example', 'other.oldXexample')
        Get-Content "$($fixture.path)\Domainlist.original.xml" -Raw | Should -Match '<DNSname>old\.example</DNSname>'
    }

    It 'rejects multi-domain forests before calling rendom' {
        $fixture.domains += 'child.old.example'
        { Invoke-TestStage Plan } | Should -Throw '*single-domain*'
        $fixture.calls | Should -BeNullOrEmpty
    }

    It 'does not change anything in WhatIf mode' {
        & $renameScript -stage Plan -newDomain corp.example -workDirectory $fixture.path -WhatIf
        Test-Path $fixture.path | Should -BeFalse
        $fixture.calls | Should -BeNullOrEmpty
    }

    It 'blocks planning when replication failures are reported' {
        $fixture.failure = @{ FailureCount = 1 }
        { Invoke-TestStage Plan } | Should -Throw '*replication failures*'
        $fixture.calls | Should -BeNullOrEmpty
    }

    It 'does not overwrite existing DNS zones or allow skipping stages' {
        Invoke-TestStage Plan
        $fixture.zone = @{ ZoneName = 'corp.example' }
        { Invoke-TestStage Dns } | Should -Throw '*already exists*'
        $fixture.created | Should -BeNullOrEmpty
        { Invoke-TestStage Upload } | Should -Throw '*Expected stage*'
    }

    It 'blocks upload after edits to the reviewed XML' {
        Invoke-TestStage Plan
        Invoke-TestStage Dns
        Add-Content "$($fixture.path)\Domainlist.xml" ' '
        { Invoke-TestStage Upload } | Should -Throw '*changed after Plan*'
    }

    It 'stops on native failure, restores location and blocks Execute' {
        $original = Get-Location
        $fixture.failAt = '/prepare'
        'Plan', 'Dns', 'Upload' | ForEach-Object { Invoke-TestStage $_ }
        { Invoke-TestStage Prepare } | Should -Throw '*exit code 1*'
        (Get-Location).Path | Should -Be $original.Path
        { Invoke-TestStage Execute } | Should -Throw '*Expected stage*'
        $fixture.calls | Should -Not -Contain '/execute'
    }

    It 'requires verified new names before Group Policy repair and cleanup' {
        'Plan', 'Dns', 'Upload', 'Prepare', 'Execute' | ForEach-Object { Invoke-TestStage $_ }
        { Invoke-TestStage Repair } | Should -Throw '*expected identity*'
        $fixture.domain.DNSRoot = 'corp.example'
        $fixture.domain.NetBIOSName = 'CORP'
        $fixture.domains = @('corp.example')
        $fixture.failAt = 'gpfixup'
        { Invoke-TestStage Repair } | Should -Throw '*gpfixup.exe*exit code 1*'
        { Invoke-TestStage Clean } | Should -Throw '*Expected stage*'
        $fixture.failAt = $null
        'Repair', 'Clean', 'End' | ForEach-Object { Invoke-TestStage $_ }
        $fixture.created.name | Should -Be 'corp.example'
        $fixture.created.computerName | Should -Be 'dc1'
        $fixture.created.replicationScope | Should -Be 'Forest'
        $fixture.created.dynamicUpdate | Should -Be 'Secure'
        $fixture.repair | Should -Be @('/olddns:old.example', '/newdns:corp.example', '/oldnb:OLD', '/newnb:CORP')
        $fixture.calls | Should -Be @('/list', '/showforest', '/upload', '/prepare', '/execute', '/clean', '/end')
    }
}
