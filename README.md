# BWC: Group Policy Templates

This repository contains standalone PowerShell scripts for setting up or
renaming an Active Directory domain. No Group Policy templates are included yet.

| Script | Use it to |
| --- | --- |
| [New-ADDomainController.ps1](./scripts/New-ADDomainController.ps1) | Create a new forest with its first domain controller and DNS. It does not add a controller to an existing domain. |
| [Rename-ActiveDirectoryDomain.ps1](./scripts/Rename-ActiveDirectoryDomain.ps1) | Rename a single-domain forest in eight separately confirmed stages. Multi-domain forests are not supported. |

Download just the script you need. Run the examples from its download directory
in an elevated PowerShell 5.1 or later session on Windows. Both scripts support
`-WhatIf` and `-Confirm`. A preview runs read-only checks but does not make changes.

To read the full help for either downloaded script, including examples, run:

```powershell
Get-Help .\New-ADDomainController.ps1 -Full
Get-Help .\Rename-ActiveDirectoryDomain.ps1 -Full
```

## Domain naming rules

Both scripts trim surrounding whitespace, remove one trailing dot and convert
the DNS name to lowercase. They apply the following checks before making changes:

- Use at least two DNS labels separated by dots, up to 253 characters in total.
- Each label must contain 1-63 letters (`a-z`), digits or hyphens. A hyphen
  cannot be the first or last character.
- The first label must be at most 15 characters and cannot be all digits.
  Its uppercase form becomes the NetBIOS name. For example, `ad.corp.example`
  becomes `AD`, not `CORP`.

## Create a forest

Use a Windows Server that is not already joined to a domain. Configure a static
IPv4 address and ensure the Server Manager PowerShell tools are available.

| Parameter | Type | Required | Purpose |
| --- | --- | --- | --- |
| `-domainName` | String | Yes | DNS name of the new forest root domain. |
| `-dsrmPassword` | SecureString | Yes | Directory Services Restore Mode (DSRM) password. Use the secure prompt below rather than putting it in the command line. |
| `-includeManagementTools` | Switch | No | Request AD DS management tools, even if the role is already installed. |

Before prompting, the script shows the current AD DS role state and IPv4
addresses, followed by the proposed forest, controller name and restart plan.
The summary appears without `-Verbose`, including during `-WhatIf` previews.

```powershell
$dsrmPassword = Read-Host 'Directory Services Restore Mode password' -AsSecureString
.\New-ADDomainController.ps1 -domainName 'corp.example' -dsrmPassword $dsrmPassword -includeManagementTools -WhatIf
```

### Example preview

On a server named `DC1` with the AD DS role available but not yet installed,
the command above prints this summary before PowerShell's `What if:` messages:

```text
Active Directory preview (no changes)

Current server
  Computer name    : DC1
  AD DS role state : Available
  IPv4 address     : 192.0.2.10 (Ethernet, Static)

New forest
  Domain type      : Forest root domain
  Forest           : corp.example (new)
  Domain FQDN      : corp.example
  Domain NetBIOS   : CORP
  Functional levels: AD DS defaults for forest and domain

Promotion plan
  Controller FQDN  : DC1.corp.example
  Role             : First domain controller and DNS server
  Management tools : Include with AD DS
  Restart          : Automatic after successful promotion
```

Remove `-WhatIf` to proceed. If role installation requires a restart, restart
the server and rerun the script. **Successful promotion automatically restarts
the server.**

## Rename a single-domain forest

Use an Enterprise Admin account on a domain member management computer with
the Active Directory, DNS Server and Group Policy management tools, including
`rendom.exe` and `gpfixup.exe`. The PDC emulator must host DNS.

Before starting, verify system-state backups, recovery procedures, application
compatibility, DNS, SYSVOL and AD replication. Test the procedure in an isolated
lab first.

| Parameter | Type | Required | Purpose |
| --- | --- | --- | --- |
| `-stage` | String | Yes | Run one stage from the ordered table below. |
| `-workDirectory` | String | Yes | New local directory for `Plan`. Reuse the same path for every subsequent stage. |
| `-newDomain` | String | `Plan` only | New DNS name. It must differ from the current domain. Omit it after `Plan`. |

```powershell
.\Rename-ActiveDirectoryDomain.ps1 -stage Plan -newDomain 'corp.example' -workDirectory 'C:\Rename01'
```

`Plan` creates a new working directory. Restrict access to administrators,
keep the directory through all stages and review `Domainlist.xml` without
editing it. Supply `-newDomain` only during `Plan`. Preview the next stage with:

```powershell
.\Rename-ActiveDirectoryDomain.ps1 -stage Dns -workDirectory 'C:\Rename01' -WhatIf
```

Remove `-WhatIf` to run that stage. Continue one stage at a time using the
same directory, changing only `-stage`:

| Stage | What happens |
| --- | --- |
| `Plan` | Exports the current forest, saves the original XML and prepares the proposed names. |
| `Dns` | Creates the target DNS zone. Stops if the zone already exists. |
| `Upload` | Uploads the plan. Verify DNS replication and delegation first. |
| `Prepare` | Checks domain controller readiness. Verify AD replication before proceeding. |
| `Execute` | Applies the rename and **restarts domain controllers**. Wait for replication to converge. |
| `Repair` | Verifies the new names on each controller and repairs Group Policy references. |
| `Clean` | Removes old aliases. First verify client restarts, DNS suffixes, policies, trusts and applications. |
| `End` | Ends the rename operation after a final replication check. |

If a stage fails, preserve the working directory and inspect the forest and
`Dclist.xml` (if present) before retrying. A failed stage can leave partial changes.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| DHCP warning | The script warns but does not block promotion. Check the named interface and configure a stable IPv4 address before proceeding. |
| No usable IPv4 address | Check that the interface is connected and has a preferred, non-loopback IPv4 address. The script excludes `169.254.*` addresses and addresses marked `SkipAsSource`. |
| Role change in progress or restart required | Let any running role installation finish. If Windows requires a restart, restart the server and rerun the creation script. An installed AD DS role alone does not mean promotion succeeded. |
| Other promotion prerequisite failures | Read the specific `Install-ADDSForest` error and review `%SystemRoot%\debug\dcpromo.log`. Check DNS and the server's domain membership before retrying. `-WhatIf` does not run the promotion prerequisite checks. |
| Rename reports an unexpected stage or changed XML | Check the working directory and the last successful stage. Compare the saved state with the live forest. Do not edit the state file or XML to bypass the check. |

## Run the tests

With Pester 6 installed, run this command from the repository root:

```powershell
Invoke-Pester -Path .\scripts\tests -Output Detailed
```

The [tests](./scripts/tests) check syntax, lower camelCase naming and both
workflows using simulated server commands and temporary files. They do not
perform a live promotion or domain rename.
