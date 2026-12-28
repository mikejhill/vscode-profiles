<#
.SYNOPSIS
Classes shared by the install and compare scripts.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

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
  Read a JSON file. Objects become ordered tables.
  #>
  static [object] ReadJson([string]$path) {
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

  <#
  .SYNOPSIS
  Write JSON with VS Code's indentation of 4 spaces.
  #>
  static [void] WriteJson([string]$path, [object]$data) {
    $json = ConvertTo-Json -InputObject $data -Depth 50
    $json = [regex]::Replace($json, '(?m)^ +', { param($match) $match.Value * 2 }).ReplaceLineEndings("`n")
    [CodeInstallation]::WriteText($path, "$json`n")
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
    # The lists name every wanted extension, so a pack must not add others, such
    # as Pylance with the Python extension.
    if ($option -eq '--install-extension') { $arguments += '--do-not-include-pack-dependencies' }
    foreach ($id in $ids) { $arguments += @($option, $id) }
    & $this.Command @arguments 2>&1 | ForEach-Object { Write-Verbose "$_" }
  }
}
#endregion Classes
