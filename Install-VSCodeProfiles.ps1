<#
.SYNOPSIS
Set up the Default, Lightweight, and Development VS Code profiles.

.DESCRIPTION
Copies the settings, keyboard shortcuts, tasks, snippets, and extension lists
in this repository into VS Code. Data only goes from the repository to the
machine. The files being replaced are backed up first. VS Code must be closed.

.PARAMETER TrustedMachine
Also apply settings\trusted-machine.json, which lets AI agents run without
permission prompts and turns off Workspace Trust. Use it only on machines you
fully control.

.PARAMETER Prune
Uninstall extensions that are not in this repository's lists.

.PARAMETER AllowSettingsSync
Continue on a machine that has used Settings Sync. VS Code then uploads the
result to the signed-in account.

.PARAMETER UserDataDir
VS Code user data folder. Defaults to the standard folder for this system.

.PARAMETER ExtensionsDir
VS Code extensions folder. Defaults to the one VS Code uses.

.PARAMETER CodeCommand
VS Code command-line program.

.OUTPUTS
[pscustomobject] One object per profile, with its extension counts.

.EXAMPLE
.\Install-VSCodeProfiles.ps1 -WhatIf
Shows what would change.

.EXAMPLE
.\Install-VSCodeProfiles.ps1
Sets up the profiles.

.NOTES
Put settings for one machine in settings/local.json. Git ignores that file,
and it is applied last.
#>
#Requires -Version 7.4
using module ./lib/VSCodeProfiles.psm1
[CmdletBinding(SupportsShouldProcess)]
param(
  [switch]$TrustedMachine,

  [switch]$Prune,

  [switch]$AllowSettingsSync,

  [ValidateNotNullOrEmpty()]
  [string]$UserDataDir = $(
    if ($IsWindows) { Join-Path $env:APPDATA 'Code' }
    elseif ($IsMacOS) { Join-Path $HOME 'Library/Application Support/Code' }
    else { Join-Path $HOME '.config/Code' }
  ),

  [string]$ExtensionsDir = '',

  [ValidateNotNullOrEmpty()]
  [string]$CodeCommand = 'code'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

#region Constants
[string[]]$InheritEverything = @(
  'settings', 'keybindings', 'prompts', 'mcp', 'languageModels', 'snippets', 'tasks', 'extensions'
)
[string[]]$InheritEditing = @('keybindings', 'snippets', 'tasks')
#endregion Constants

#region HelperFunctions
<#
.SYNOPSIS
Add or update a named profile in VS Code's state, and return its folder name.
#>
function Set-ProfileEntry {
  [CmdletBinding(SupportsShouldProcess)]
  param([System.Collections.IDictionary]$State, [string]$Name, [string[]]$Inherit)

  $entry = $State['userDataProfiles'] | Where-Object { $_['name'] -eq $Name } | Select-Object -First 1
  if ($null -eq $entry) {
    $entry = [ordered]@{ location = $Name.ToLowerInvariant(); name = $Name }
    $State['userDataProfiles'] = @($State['userDataProfiles']) + $entry
  }
  $flags = [ordered]@{}
  foreach ($part in $Inherit) { $flags[$part] = $true }
  if ($PSCmdlet.ShouldProcess($Name, 'Set inherited parts')) { $entry['useDefaultFlags'] = $flags }
  return $entry['location']
}

<#
.SYNOPSIS
Warn about settings on this machine that the new file does not have.
#>
function Show-DroppedSetting {
  param([string]$Path, [System.Collections.IDictionary]$New, [string]$ProfileName)

  if (Test-Path -LiteralPath $Path) {
    $dropped = @([ProfileSource]::ReadJson($Path).Keys | Where-Object { -not $New.Contains($_) })
    if ($dropped.Count) {
      Write-Warning "$ProfileName has settings that are not in this repository: $($dropped -join ', '). To keep any, copy them to settings/local.json."
    }
  }
}

<#
.SYNOPSIS
Make a profile's extensions match its list.
#>
function Sync-Extension {
  [CmdletBinding(SupportsShouldProcess)]
  param([CodeInstallation]$Code, [string]$ProfileName, [string[]]$Wanted, [switch]$Prune)

  $installed = $Code.InstalledExtensions($ProfileName)
  $missing = @($Wanted | Where-Object { $_ -notin $installed })
  if ($missing.Count -and $PSCmdlet.ShouldProcess("$ProfileName profile", "Install $($missing.Count) extensions")) {
    $Code.ChangeExtensions($ProfileName, '--install-extension', $missing)
    # One bad extension can stop the batch, so retry the rest one at a time.
    $installed = $Code.InstalledExtensions($ProfileName)
    $retry = @($missing | Where-Object { $_ -notin $installed })
    foreach ($id in $retry) { $Code.ChangeExtensions($ProfileName, '--install-extension', @($id)) }
    if ($retry.Count) { $installed = $Code.InstalledExtensions($ProfileName) }
  }

  # Extensions that others depend on only uninstall after those are gone.
  $previous = -1
  $extra = @($installed | Where-Object { $_ -notin $Wanted })
  while ($Prune -and $extra.Count -and $extra.Count -ne $previous -and
    $PSCmdlet.ShouldProcess("$ProfileName profile", "Uninstall $($extra -join ', ')")) {
    $previous = $extra.Count
    foreach ($id in $extra) { $Code.ChangeExtensions($ProfileName, '--uninstall-extension', @($id)) }
    $installed = $Code.InstalledExtensions($ProfileName)
    $extra = @($installed | Where-Object { $_ -notin $Wanted })
  }

  [pscustomobject]@{
    Profile = $ProfileName
    Wanted  = $Wanted.Count
    Missing = @($Wanted | Where-Object { $_ -notin $installed })
    Extra   = $extra
  }
}
#endregion HelperFunctions

#region Main
function Main {
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [string]$Root, [switch]$TrustedMachine, [switch]$Prune, [switch]$AllowSettingsSync,
    [string]$UserDataDir, [string]$ExtensionsDir, [string]$CodeCommand
  )

  if (-not (Get-Command $CodeCommand -ErrorAction SilentlyContinue)) {
    throw "Process: Finding VS Code. Error: '$CodeCommand' was not found. Cause: VS Code is missing or not on PATH. Solution: Install VS Code, or pass -CodeCommand with its path."
  }
  $code = [CodeInstallation]::new($UserDataDir, $ExtensionsDir, $CodeCommand)
  if ($code.IsRunning() -and -not $WhatIfPreference) {
    throw 'Process: Checking VS Code. Error: VS Code is open. Cause: It overwrites profile changes when it closes. Solution: Close every VS Code window and run again.'
  }
  if ($code.HasSettingsSync() -and -not $AllowSettingsSync) {
    throw 'Process: Checking Settings Sync. Error: This machine has used Settings Sync. Cause: VS Code would upload the result to the signed-in account. Solution: Let Settings Sync deliver the setup, or pass -AllowSettingsSync.'
  }

  # Read everything first, so a bad file stops the run before any change.
  $source = [ProfileSource]::new($Root)
  $default = $source.Settings('default', $TrustedMachine)
  $development = $source.Settings('development', $TrustedMachine)
  $lists = [ordered]@{ Default = $source.Extensions('default'); Development = $source.Extensions('development') }
  $state = $code.ReadState()
  $null = Set-ProfileEntry -State $state -Name 'Lightweight' -Inherit $InheritEverything -WhatIf:$false
  $location = Set-ProfileEntry -State $state -Name 'Development' -Inherit $InheritEditing -WhatIf:$false

  $defaultPath = Join-Path $code.UserDir 'settings.json'
  $developmentPath = Join-Path $code.UserDir "profiles/$location/settings.json"
  Show-DroppedSetting -Path $defaultPath -New $default -ProfileName 'Default'
  Show-DroppedSetting -Path $developmentPath -New $development -ProfileName 'Development'

  if ($PSCmdlet.ShouldProcess($code.UserDir, 'Back up and replace settings, shortcuts, tasks, snippets, and profiles')) {
    $backup = $code.Backup()
    Write-Information "Backup: $backup" -InformationAction Continue
    [CodeInstallation]::WriteJson($defaultPath, $default)
    [CodeInstallation]::WriteJson($developmentPath, $development)
    $userFiles = Join-Path $Root 'user'
    foreach ($file in Get-ChildItem -LiteralPath $userFiles -File -Recurse) {
      $relative = [System.IO.Path]::GetRelativePath($userFiles, $file.FullName)
      [CodeInstallation]::WriteText((Join-Path $code.UserDir $relative), (Get-Content -LiteralPath $file.FullName -Raw))
    }
    [CodeInstallation]::WriteJson($code.StatePath(), $state)
  }

  $results = foreach ($name in $lists.Keys) {
    Sync-Extension -Code $code -ProfileName $name -Wanted $lists[$name] -Prune:$Prune
  }
  $results
  $missing = @($results | ForEach-Object { $_.Missing } | Select-Object -Unique)
  if ($missing.Count -and -not $WhatIfPreference) {
    Write-Warning "These extensions did not install: $($missing -join ', '). Run again, or install them in VS Code."
  }
}

$mainParameters = @{
  Root              = $PSScriptRoot
  TrustedMachine    = $TrustedMachine
  Prune             = $Prune
  AllowSettingsSync = $AllowSettingsSync
  UserDataDir       = $UserDataDir
  ExtensionsDir     = $ExtensionsDir
  CodeCommand       = $CodeCommand
}
Main @mainParameters
#endregion Main
