BeforeAll {
    # Test an isolated copy without requiring administrator rights.
    $script:entry = Join-Path $TestDrive 'New-ADDomainController.ps1'
    Get-Content "$PSScriptRoot\..\New-ADDomainController.ps1" |
        Where-Object { $_ -ne '#Requires -RunAsAdministrator' } | Set-Content $script:entry

    function Get-NetIPInterface { @{ InterfaceIndex = 1 } }
    function Get-NetIPAddress { $scenario.address }
    function Get-WindowsFeature { @{ InstallState = $scenario.state } }
    function Install-WindowsFeature {
        param($name, [switch]$includeManagementTools)
        $scenario.feature = $name
        $scenario.tools = $includeManagementTools.IsPresent
        @{ Success = $scenario.success; RestartNeeded = $scenario.restart }
    }
    function Install-ADDSForest {
        param($domainName, $domainNetbiosName, [SecureString]$safeModeAdministratorPassword,
            [switch]$installDns, [switch]$createDnsDelegation, [switch]$noRebootOnCompletion, [switch]$force)
        $scenario.promotion = $PSBoundParameters
    }
}

Describe 'New forest creation' {
    BeforeEach {
        Mock Get-CimInstance { @{ Name = 'DC1'; PartOfDomain = $scenario.joined } }
        $script:scenario = @{
            state = 'Available'; success = $true; restart = 'No'
            address = @{ InterfaceIndex = 1; InterfaceAlias = 'Ethernet'; IPAddress = '192.0.2.1'; PrefixOrigin = 'Manual' }
        }
        $script:password = [SecureString]::new()
        $script:password.AppendChar('x')
    }

    It 'normalizes DNS and NetBIOS names and forwards the supplied SecureString when no restart is needed' {
        & $entry ' Corp.Example. ' $password -Confirm:$false
        $scenario.promotion.domainName | Should -BeExactly 'corp.example'
        $scenario.promotion.domainNetbiosName | Should -BeExactly 'CORP'
        $scenario.promotion.safeModeAdministratorPassword | Should -Be $password
        $scenario.tools | Should -BeFalse
        $scenario.feature | Should -Be 'AD-Domain-Services'
    }

    It 'requests management tools even with the role installed and warns about DHCP' {
        $scenario.state = 'Installed'
        $scenario.address.PrefixOrigin = 'Dhcp'
        $messages = (& $entry 'corp.example' $password -includeManagementTools -Confirm:$false 3>&1 6>&1) -join "`n"
        $messages | Should -Match 'Ethernet \(192\.0\.2\.1\) uses DHCP'
        $messages | Should -Match 'Management tools\s*: Include with AD DS'
        $scenario.tools | Should -BeTrue
    }

    It 'rejects <name> before installation' -ForEach @(
        @{ name = 'single' }, @{ name = 'a..example' }, @{ name = 'bad-.example' },
        @{ name = 'abcdefghijklmnop.example' }, @{ name = '192.0.2.1' }
    ) {
        { & $entry $name $password -Confirm:$false } | Should -Throw
        $scenario.tools | Should -BeNullOrEmpty
        $scenario.promotion | Should -BeNullOrEmpty
    }

    It 'stops on existing domain membership' {
        $scenario.joined = $true
        { & $entry 'corp.example' $password -Confirm:$false } | Should -Throw '*already a member*'
    }

    It 'rejects addresses on disconnected interfaces' {
        $scenario.address.InterfaceIndex = 2
        { & $entry 'corp.example' $password -Confirm:$false } | Should -Throw '*No usable IPv4*'
    }

    It 'does not promote after <reason>' -ForEach @(
        @{ reason = 'installation failure'; success = $false; restart = 'No'; message = '*installation failed*' }
        @{ reason = 'restart required'; success = $true; restart = 'Yes'; message = '*Restart the server*' }
    ) {
        $scenario.success = $success
        $scenario.restart = $restart
        { & $entry 'corp.example' $password -Confirm:$false } | Should -Throw $message
        $scenario.promotion | Should -BeNullOrEmpty
    }

    It 'shows the planned names and roles without Verbose and makes no changes under WhatIf' {
        $preview = (& $entry ' Ad.Corp.Example. ' $password -WhatIf 6>&1) -join "`n"
        $preview | Should -Match 'Domain type\s*: Forest root domain'
        $preview | Should -Match 'Role\s*: First domain controller and DNS server'
        $preview | Should -MatchExactly 'Forest\s*: ad\.corp\.example \(new\)'
        $preview | Should -MatchExactly 'Domain FQDN\s*: ad\.corp\.example'
        $preview | Should -MatchExactly 'Domain NetBIOS\s*: AD\b'
        $preview | Should -MatchExactly 'Controller FQDN\s*: DC1\.ad\.corp\.example'
        $preview | Should -Match 'preview \(no changes\)'
        $preview | Should -Match 'AD DS role state\s*: Available'
        $preview | Should -Match '192\.0\.2\.1 \(Ethernet, Static\)'
        $preview | Should -Match 'Management tools\s*: Not requested'
        $preview | Should -Match 'Restart\s*: Automatic after successful promotion'
        $scenario.tools | Should -BeNullOrEmpty
        $scenario.promotion | Should -BeNullOrEmpty
    }
}
