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
Put settings for one machine in settings\local.json. Git ignores that file,
and it is applied last.
#>
#Requires -Version 7.4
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

#region Classes
<#
.SYNOPSIS
Reads the setup stored in this repository.
#>
class ProfileSource {
  [string]$Root

  ProfileSource([string]$root) {
    $this.Root = $root
  }

  <#
  .SYNOPSIS
  Read a JSON file as an ordered table.
  #>
  static [System.Collections.IDictionary] ReadJson([string]$path) {
    try {
      $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    }
    catch [System.ArgumentException] {
      throw "Process: Reading settings. Error: $path is not valid JSON. Cause: $($_.Exception.Message) Solution: Fix the file and run again."
    }
    if ($null -eq $data) { $data = [ordered]@{} }
    return $data
  }

  <#
  .SYNOPSIS
  Merge the shared, profile, trusted, and local settings. Later files win.
  #>
  [System.Collections.IDictionary] Settings([string]$profileName, [bool]$trusted) {
    $names = @('base', $profileName)
    if ($trusted) { $names += 'trusted-machine' }
    if (Test-Path -LiteralPath (Join-Path $this.Root 'settings/local.json')) { $names += 'local' }

    $merged = [ordered]@{}
    foreach ($name in $names) {
      $layer = [ProfileSource]::ReadJson((Join-Path $this.Root "settings/$name.json"))
      foreach ($key in $layer.Keys) { $merged[$key] = $layer[$key] }
    }
    return $merged
  }

  <#
  .SYNOPSIS
  Read a profile's extension IDs.
  #>
  [string[]] Extensions([string]$profileName) {
    $lines = Get-Content -LiteralPath (Join-Path $this.Root "extensions/$profileName.txt")
    return @($lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
  }
}

<#
.SYNOPSIS
Reads and writes one VS Code installation.
#>
class CodeInstallation {
  [string]$DataDir
  [string]$UserDir
  [string]$Command
  [string[]]$CommonArguments

  CodeInstallation([string]$dataDir, [string]$extensionsDir, [string]$command) {
    $this.DataDir = $dataDir
    $this.UserDir = Join-Path $dataDir 'User'
    $this.Command = $command
    $this.CommonArguments = @('--user-data-dir', $dataDir)
    if ($extensionsDir) { $this.CommonArguments += @('--extensions-dir', $extensionsDir) }
  }

  [string] StatePath() {
    return Join-Path $this.UserDir 'globalStorage/storage.json'
  }

  <#
  .SYNOPSIS
  Report whether VS Code is running with this data folder.
  #>
  [bool] IsRunning() {
    $lock = Join-Path $this.DataDir 'code.lock'
    $running = $false
    if (Test-Path -LiteralPath $lock) {
      $id = 0
      $text = (Get-Content -LiteralPath $lock -Raw) ?? ''
      if ([int]::TryParse($text.Trim(), [ref]$id)) {
        $process = Get-Process -Id $id -ErrorAction SilentlyContinue
        $running = $null -ne $process -and $process.ProcessName -like '*code*'
      }
    }
    return $running
  }

  <#
  .SYNOPSIS
  Report whether Settings Sync has been used with this data folder.
  #>
  [bool] HasSettingsSync() {
    $sync = Join-Path $this.UserDir 'sync'
    return (Test-Path -LiteralPath $sync) -and
      $null -ne (Get-ChildItem -LiteralPath $sync -Recurse -File -Filter 'lastSync*' | Select-Object -First 1)
  }

  <#
  .SYNOPSIS
  Read the profile list and folder associations.
  #>
  [System.Collections.IDictionary] ReadState() {
    $state = [ordered]@{}
    if (Test-Path -LiteralPath $this.StatePath()) { $state = [ProfileSource]::ReadJson($this.StatePath()) }
    if (-not $state.Contains('userDataProfiles')) { $state['userDataProfiles'] = @() }
    return $state
  }

  <#
  .SYNOPSIS
  Write text as UTF-8 through a temporary file, so a failure cannot truncate it.
  #>
  static [void] WriteText([string]$path, [string]$text) {
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $path)
    [System.IO.File]::WriteAllText("$path.new", $text)
    [System.IO.File]::Move("$path.new", $path, $true)
  }

  static [void] WriteJson([string]$path, [object]$data) {
    [CodeInstallation]::WriteText($path, (ConvertTo-Json -InputObject $data -Depth 50) + "`n")
  }

  <#
  .SYNOPSIS
  Copy every file this script can replace, and return the backup folder.
  #>
  [string] Backup() {
    $target = Join-Path $this.DataDir "ProfileBackups/$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')"
    $null = New-Item -ItemType Directory -Force -Path $target
    foreach ($item in 'settings.json', 'keybindings.json', 'tasks.json', 'snippets', 'globalStorage/storage.json') {
      $source = Join-Path $this.UserDir $item
      if (Test-Path -LiteralPath $source) {
        $copy = Join-Path $target $item
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $copy)
        Copy-Item -LiteralPath $source -Destination $copy -Recurse
      }
    }
    foreach ($directory in @(Get-ChildItem -Path (Join-Path $this.UserDir 'profiles') -Directory -ErrorAction SilentlyContinue)) {
      $copy = Join-Path $target "profiles/$($directory.Name)"
      $null = New-Item -ItemType Directory -Force -Path $copy
      Get-ChildItem -LiteralPath $directory.FullName -File -Filter '*.json' | Copy-Item -Destination $copy
    }
    return $target
  }

  <#
  .SYNOPSIS
  Build arguments for a profile. The Default profile takes no --profile option.
  #>
  hidden [string[]] _Arguments([string]$profileName) {
    $result = $this.CommonArguments
    if ($profileName -ne 'Default') { $result += @('--profile', $profileName) }
    return $result
  }

  <#
  .SYNOPSIS
  List a profile's extensions. A profile that does not exist yet has none.
  #>
  [string[]] InstalledExtensions([string]$profileName) {
    $PSNativeCommandUseErrorActionPreference = $false
    $arguments = $this._Arguments($profileName) + '--list-extensions'
    return @(& $this.Command @arguments 2>$null | Where-Object { $_ -match '^[\w-]+\.[\w.-]+$' })
  }

  <#
  .SYNOPSIS
  Install or uninstall extensions. VS Code stops at the first one it cannot
  handle, so the caller checks the result.
  #>
  [void] ChangeExtensions([string]$profileName, [string]$option, [string[]]$ids) {
    $PSNativeCommandUseErrorActionPreference = $false
    $arguments = $this._Arguments($profileName)
    foreach ($id in $ids) { $arguments += @($option, $id) }
    & $this.Command @arguments 2>&1 | ForEach-Object { Write-Verbose "$_" }
  }
}
#endregion Classes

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
