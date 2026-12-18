BeforeAll {
    $scriptPaths = @(
        (Join-Path $PSScriptRoot '..\New-ADDomainController.ps1')
        (Join-Path $PSScriptRoot '..\Rename-ActiveDirectoryDomain.ps1')
    )

    $script:scriptAsts = foreach ($scriptPath in $scriptPaths) {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $scriptPath,
            [ref]$tokens,
            [ref]$parseErrors
        )

        [pscustomobject]@{
            Path        = $scriptPath
            Ast         = $ast
            ParseErrors = $parseErrors
        }
    }
}

Describe 'Active Directory scripts' {
    It 'parses without syntax errors' {
        foreach ($script in $script:scriptAsts) {
            $script.ParseErrors | Should -BeNullOrEmpty -Because $script.Path
        }
    }

    It 'uses lower camelCase for script variables' {
        $automaticVariables = @('_', 'ErrorActionPreference', 'PSCmdlet', 'PSScriptRoot',
            'WhatIfPreference', 'LASTEXITCODE', 'ExecutionContext', 'PSBoundParameters')

        foreach ($script in $script:scriptAsts) {
            $variableNames = $script.Ast.FindAll(
                { param($node) $node -is [System.Management.Automation.Language.VariableExpressionAst] },
                $true
            ) | ForEach-Object { $_.VariablePath.UserPath }

            foreach ($variableName in $variableNames) {
                if ($variableName -in $automaticVariables) {
                    continue
                }

                $variableName | Should -MatchExactly '^[a-z][A-Za-z0-9]*$' -Because $script.Path
            }
        }
    }
}
