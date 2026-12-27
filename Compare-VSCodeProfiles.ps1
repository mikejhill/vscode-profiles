<#
.SYNOPSIS
Compare this machine's VS Code setup with this repository.

.DESCRIPTION
Lists the settings, keyboard shortcuts, tasks, snippets, and extensions that
differ between the Default and Development profiles on this machine and this
repository. With -Update, it also copies the differences into the repository's
files. It never changes VS Code, and it never commits or pushes.

This repository is public, so anything that looks private is held back:
credentials, email and network addresses, URLs, file paths, this machine's
user and computer names, and the terms in private-terms.txt. The check cannot
recognize everything, so read "git diff" before every commit.

.PARAMETER Update
Copy the differences that are not held back into the repository's files.

.PARAMETER UserDataDir
VS Code user data folder. Defaults to the standard folder for this system.

.PARAMETER ExtensionsDir
VS Code extensions folder. Defaults to the one VS Code uses.

.PARAMETER CodeCommand
VS Code command-line program.

.OUTPUTS
[pscustomobject] One object per difference: Change, Target, Item, Values,
Repository, Local, and HeldBack (the reason, or empty).

.EXAMPLE
.\Compare-VSCodeProfiles.ps1
Lists the differences.

.EXAMPLE
.\Compare-VSCodeProfiles.ps1 | Format-List
Lists the differences with their full values.

.EXAMPLE
.\Compare-VSCodeProfiles.ps1 -Update
Copies the differences into the repository's files, to review and commit.

.NOTES
settings/excluded.txt lists settings to ignore. Git ignores private-terms.txt,
which holds names that must never be published, such as an employer's.
#>
#Requires -Version 7.4
using module ./lib/VSCodeProfiles.psm1
[CmdletBinding(SupportsShouldProcess)]
param(
  [switch]$Update,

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
# Reason = pattern. The first match names the reason an item is held back.
[System.Collections.IDictionary]$PrivatePatterns = [ordered]@{
  'credential'      = '(?i)(password|passwd|secret|api[-_]?key|access[-_]?key|credential|bearer |(auth|access|refresh|api)[-_]?token)|\b(gh[pousr]_|github_pat_|sk-|xox[bap]-|AKIA)\w+|-----BEGIN'
  'email address'   = '[\w.+-]+@[\w-]+\.[\w.-]+'
  'network address' = '\b\d{1,3}(\.\d{1,3}){3}\b|(?i)\b[\w-]+\.(local|lan|internal|intranet|corp|home|ts\.net)\b'
  'URL'             = '(?i)\b[a-z][a-z0-9+.-]*://'
  'file path'       = '(?i)\b[a-z]:[\\/]|\\\\\\\\[\w.-]+|/(users|home|mnt|opt|srv|volumes)/|~[\\/]+(documents|desktop|onedrive|downloads)'
  'long random text' = '\b(?=\w*\d)(?=\w*[A-Za-z])\w{32,}\b'
}
#endregion Constants

#region Classes
<#
.SYNOPSIS
Writes JSON with sorted keys. ConvertTo-Json is too slow for thousands of calls.
#>
class CanonicalJson {
  static [string] Text([object]$value) {
    if ($value -is [System.Collections.IDictionary]) {
      $parts = foreach ($key in ($value.Keys | Sort-Object -CaseSensitive)) {
        "$([Newtonsoft.Json.JsonConvert]::ToString([string]$key)):$([CanonicalJson]::Text($value[$key]))"
      }
      return "{$($parts -join ',')}"
    }
    if ($value -is [System.Collections.IList]) {
      $parts = foreach ($item in $value) { [CanonicalJson]::Text($item) }
      return "[$($parts -join ',')]"
    }
    return [Newtonsoft.Json.JsonConvert]::ToString($value)
  }
}

<#
.SYNOPSIS
Decides whether text looks private.
#>
class PrivacyCheck {
  [System.Collections.IDictionary]$Patterns
  [string[]]$Terms

  PrivacyCheck([System.Collections.IDictionary]$patterns, [string[]]$terms) {
    $this.Patterns = $patterns
    $this.Terms = $terms
  }

  <#
  .SYNOPSIS
  Return why the text looks private, or an empty string.
  #>
  [string] Reason([string]$text) {
    foreach ($term in $this.Terms) {
      if ($text -match "(?<!\w)$([regex]::Escape($term))(?!\w)") { return 'private name' }
    }
    foreach ($name in $this.Patterns.Keys) {
      if ($text -cmatch $this.Patterns[$name]) { return $name }
    }
    return ''
  }
}

<#
.SYNOPSIS
One difference, with the repository file it belongs in.
#>
class Difference {
  [string]$Change
  [string]$Item
  [string]$Values
  [string]$Target
  [string]$Repository
  [string]$Local
  [string]$HeldBack
}
#endregion Classes

#region HelperFunctions
<#
.SYNOPSIS
Turn a value into JSON text that is equal for equal values, whatever the key order.
#>
function ConvertTo-CanonicalJson {
  param([object]$Value)

  return [CanonicalJson]::Text($Value)
}

<#
.SYNOPSIS
Read a text file's entries, without blank lines and # comments.
#>
function Get-Entry {
  param([string]$Path)

  if (Test-Path -LiteralPath $Path) {
    Get-Content -LiteralPath $Path | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
  }
}

<#
.SYNOPSIS
Describe one difference. Null means the item does not exist on that side.
#>
function New-Difference {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
    Justification = 'Creates an object only.')]
  param([string]$Item, [object]$Repository, [object]$Local, [string]$Target, [PrivacyCheck]$Privacy)

  $short = { param($text) if ($text.Length -gt 40) { $text.Substring(0, 37) + '...' } else { $text } }
  $result = [Difference]@{
    Change     = if ($null -eq $Repository) { 'Added' } elseif ($null -eq $Local) { 'Removed' } else { 'Changed' }
    Item       = $Item
    Target     = $Target
    Repository = if ($null -ne $Repository) { ConvertTo-CanonicalJson $Repository }
    Local      = if ($null -ne $Local) { ConvertTo-CanonicalJson $Local }
  }
  # Removing something from the repository cannot reveal anything.
  if ($null -ne $Local) { $result.HeldBack = $Privacy.Reason("$Item $($result.Local)") }
  if ($result.HeldBack) { $result.Target = "Held back: $($result.HeldBack)" }
  $result.Values = switch ($result.Change) {
    'Added' { & $short $result.Local }
    'Removed' { & $short $result.Repository }
    default { "$(& $short $result.Repository) -> $(& $short $result.Local)" }
  }
  return $result
}

<#
.SYNOPSIS
Remove the settings and entries that settings/excluded.txt names.
#>
function Remove-ExcludedSetting {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
    Justification = 'Changes a table in memory only.')]
  param([System.Collections.IDictionary]$Settings, [string[]]$Excluded)

  foreach ($pattern in $Excluded) {
    $name, $entry = $pattern -split '\s+>\s+', 2
    foreach ($key in @($Settings.Keys | Where-Object { $_ -like $name })) {
      if (-not $entry) { $Settings.Remove($key) }
      elseif ($Settings[$key] -is [System.Collections.IDictionary]) {
        foreach ($child in @($Settings[$key].Keys | Where-Object { $_ -like $entry })) { $Settings[$key].Remove($child) }
        if ($Settings[$key].Count -eq 0) { $Settings.Remove($key) }
      }
    }
  }
}

<#
.SYNOPSIS
Compare settings, and put accepted changes into the layers in memory.
#>
function Compare-Setting {
  param(
    [System.Collections.IDictionary]$Layers, [System.Collections.IDictionary]$Local,
    [System.Collections.IDictionary]$Machine, [PrivacyCheck]$Privacy
  )

  $names = @($Layers.Values; $Local.Values) | ForEach-Object { $_.Keys } | Sort-Object -Unique -CaseSensitive
  foreach ($name in $names) {
    $trusted = $Layers['trusted-machine'].Contains($name)
    $repository = @{}
    foreach ($layer in 'default', 'development') {
      $repository[$layer] = foreach ($source in 'trusted-machine', $layer, 'base') {
        if ($Layers[$source].Contains($name)) { , $Layers[$source][$name]; break }
      }
    }

    # Find what each profile should hold. Unset opt-in settings and this
    # machine's own overrides are not differences.
    $wanted = @{}
    $changed = @()
    foreach ($layer in 'default', 'development') {
      $value = if ($Local[$layer].Contains($name)) { , $Local[$layer][$name] }
      $isOverride = $Machine.Contains($name) -and
        (ConvertTo-CanonicalJson $Machine[$name]) -ceq (ConvertTo-CanonicalJson $value)
      if (($null -eq $value -and $trusted) -or $isOverride) { $value = $repository[$layer] }
      $wanted[$layer] = $value
      if ((ConvertTo-CanonicalJson $value) -cne (ConvertTo-CanonicalJson $repository[$layer])) { $changed += $layer }
    }
    if (-not $changed) { continue }

    $same = (ConvertTo-CanonicalJson $wanted['default']) -ceq (ConvertTo-CanonicalJson $wanted['development'])
    $file = if ($trusted) { 'trusted-machine' } elseif ($same) { 'base' } else { '' }
    $differences = foreach ($layer in $(if ($file -and $changed.Count -eq 2) { 'default' } else { $changed })) {
      $target = "settings/$(if ($file) { $file } else { $layer }).json"
      New-Difference -Item $name -Repository $repository[$layer] -Local $wanted[$layer] -Target $target -Privacy $Privacy
    }
    if ($trusted -and -not $same) {
      foreach ($difference in $differences) {
        $difference.HeldBack = 'profiles disagree'
        $difference.Target = 'Held back: profiles disagree'
      }
    }
    $differences
    if (@($differences | Where-Object HeldBack).Count) { continue }

    if ($trusted) { $Layers['trusted-machine'][$name] = $wanted['default']; continue }
    foreach ($layer in 'base', 'default', 'development') { $Layers[$layer].Remove($name) }
    if ($same) {
      if ($null -ne $wanted['default']) { $Layers['base'][$name] = $wanted['default'] }
    }
    else {
      foreach ($layer in 'default', 'development') {
        if ($null -ne $wanted[$layer]) { $Layers[$layer][$name] = $wanted[$layer] }
      }
    }
  }
}

<#
.SYNOPSIS
Compare two lists of entries, and return the differences.
#>
function Compare-Entry {
  param([object[]]$Repository, [object[]]$Local, [scriptblock]$Label, [string]$Target, [PrivacyCheck]$Privacy)

  $repositoryTexts = @($Repository | ForEach-Object { ConvertTo-CanonicalJson $_ })
  $localTexts = @($Local | ForEach-Object { ConvertTo-CanonicalJson $_ })
  foreach ($entry in $Local) {
    if ((ConvertTo-CanonicalJson $entry) -cnotin $repositoryTexts) {
      New-Difference -Item (& $Label $entry) -Local $entry -Target $Target -Privacy $Privacy
    }
  }
  foreach ($entry in $Repository) {
    if ((ConvertTo-CanonicalJson $entry) -cnotin $localTexts) {
      New-Difference -Item (& $Label $entry) -Repository $entry -Target $Target -Privacy $Privacy
    }
  }
}
#endregion HelperFunctions

#region Main
function Main {
  [CmdletBinding(SupportsShouldProcess)]
  [OutputType([System.Collections.Generic.List[object]])]
  param([string]$Root, [switch]$Update, [string]$UserDataDir, [string]$ExtensionsDir, [string]$CodeCommand)

  if (-not (Get-Command $CodeCommand -ErrorAction SilentlyContinue)) {
    throw "Process: Finding VS Code. Error: '$CodeCommand' was not found. Cause: VS Code is missing or not on PATH. Solution: Install VS Code, or pass -CodeCommand with its path."
  }
  $code = [CodeInstallation]::new($UserDataDir, $ExtensionsDir, $CodeCommand)
  $development = $code.ReadState()['userDataProfiles'] | Where-Object { $_['name'] -eq 'Development' } | Select-Object -First 1
  $paths = @{
    default     = Join-Path $code.UserDir 'settings.json'
    development = if ($development) { Join-Path $code.UserDir "profiles/$($development['location'])/settings.json" }
  }
  if (-not $development -or -not (Test-Path -LiteralPath $paths['default']) -or -not (Test-Path -LiteralPath $paths['development'])) {
    throw "Process: Reading VS Code. Error: The Default and Development settings were not both found in $UserDataDir. Cause: The profiles are not set up here. Solution: Run Install-VSCodeProfiles.ps1 first, or pass -UserDataDir."
  }

  $source = [ProfileSource]::new($Root)
  $terms = @(
    [Environment]::UserName, [Environment]::MachineName, [Environment]::UserDomainName
    Get-Entry (Join-Path $Root 'private-terms.txt')
  ) | Where-Object { $_ } | Select-Object -Unique
  $privacy = [PrivacyCheck]::new($PrivatePatterns, $terms)
  $all = [System.Collections.Generic.List[object]]::new()
  $writes = [ordered]@{}

  # Settings
  $layers = [ordered]@{}
  foreach ($name in 'base', 'default', 'development', 'trusted-machine') {
    $layers[$name] = [ProfileSource]::ReadJson((Join-Path $Root "settings/$name.json"))
  }
  $excluded = @(Get-Entry (Join-Path $Root 'settings/excluded.txt'))
  $local = [ordered]@{}
  foreach ($name in 'default', 'development') {
    $local[$name] = [ProfileSource]::ReadJson($paths[$name])
    Remove-ExcludedSetting -Settings $local[$name] -Excluded $excluded
  }
  $machinePath = Join-Path $Root 'settings/local.json'
  $machine = if (Test-Path -LiteralPath $machinePath) { [ProfileSource]::ReadJson($machinePath) } else { [ordered]@{} }
  foreach ($difference in Compare-Setting -Layers $layers -Local $local -Machine $machine -Privacy $privacy) {
    $all.Add($difference)
  }
  foreach ($name in $layers.Keys) {
    $sorted = [ordered]@{}
    foreach ($key in ($layers[$name].Keys | Sort-Object { $_.ToLowerInvariant() })) { $sorted[$key] = $layers[$name][$key] }
    $writes["settings/$name.json"] = $sorted
  }

  # Shortcuts are compared one by one. Tasks and snippets are compared by file.
  $target = 'user/keybindings.json'
  $repositoryKeys = @([ProfileSource]::ReadJson((Join-Path $Root $target)))
  $keysPath = Join-Path $code.UserDir 'keybindings.json'
  $localKeys = @(if (Test-Path -LiteralPath $keysPath) { [ProfileSource]::ReadJson($keysPath) })
  $keyDifferences = @(Compare-Entry -Repository $repositoryKeys -Local $localKeys -Target $target -Privacy $privacy -Label {
      param($entry) "$($entry['key']): $($entry['command'])"
    })
  $all.AddRange($keyDifferences)
  if ($keyDifferences.Count) {
    $heldBack = @($keyDifferences | Where-Object HeldBack | ForEach-Object Local)
    $writes[$target] = @($localKeys | Where-Object { (ConvertTo-CanonicalJson $_) -cnotin $heldBack })
  }

  $userFiles = Join-Path $Root 'user'
  $files = @(
    'tasks.json'
    foreach ($folder in $userFiles, $code.UserDir) {
      Get-ChildItem -Path (Join-Path $folder 'snippets') -File -ErrorAction SilentlyContinue |
        ForEach-Object { "snippets/$($_.Name)" }
    }
  ) | Select-Object -Unique
  foreach ($file in $files) {
    $sides = foreach ($folder in $userFiles, $code.UserDir) {
      $path = Join-Path $folder $file
      @{ Data = if (Test-Path -LiteralPath $path) { [ProfileSource]::ReadJson($path) } }
    }
    if ((ConvertTo-CanonicalJson $sides[0].Data) -cne (ConvertTo-CanonicalJson $sides[1].Data)) {
      $difference = New-Difference -Item $file -Repository $sides[0].Data -Local $sides[1].Data -Target "user/$file" -Privacy $privacy
      $all.Add($difference)
      if (-not $difference.HeldBack) { $writes["user/$file"] = $sides[1].Data }
    }
  }

  # Extensions
  foreach ($name in 'default', 'development') {
    $target = "extensions/$name.txt"
    $profileName = if ($name -eq 'default') { 'Default' } else { 'Development' }
    $installed = @($code.InstalledExtensions($profileName) | Sort-Object)
    if (-not $installed.Count) {
      Write-Warning "VS Code listed no extensions for $profileName, so they were not compared."
      continue
    }
    $listed = $source.Extensions($name)
    $differences = @(Compare-Entry -Repository $listed -Local $installed -Label { param($entry) $entry } -Target $target -Privacy $privacy)
    $all.AddRange($differences)
    if ($differences.Count) {
      $heldBack = @($differences | Where-Object HeldBack | ForEach-Object Item)
      $writes[$target] = (@($installed | Where-Object { $_ -notin $heldBack }) -join "`n") + "`n"
    }
  }

  $all
  if (-not $all.Count) {
    Write-Information 'This machine matches the repository.' -InformationAction Continue
  }
  if (-not $Update) { return }

  $touched = @($all | Where-Object { -not $_.HeldBack } | ForEach-Object Target)
  if ($touched -match '^settings/') { $touched += $layers.Keys | ForEach-Object { "settings/$_.json" } }
  foreach ($file in @($writes.Keys | Where-Object { $_ -in $touched })) {
    $path = Join-Path $Root $file
    if ($null -eq $writes[$file]) {
      if ($PSCmdlet.ShouldProcess($path, 'Delete')) { Remove-Item -LiteralPath $path -WhatIf:$false }
    }
    elseif ($PSCmdlet.ShouldProcess($path, 'Update')) {
      if ($file.EndsWith('.txt')) { [CodeInstallation]::WriteText($path, $writes[$file]) }
      else { [CodeInstallation]::WriteJson($path, $writes[$file]) }
    }
  }
  if ($touched.Count -and -not $WhatIfPreference) {
    Write-Information 'Repository files updated. Nothing was committed. Read "git diff" for private details before you commit.' -InformationAction Continue
  }
}

# Four columns keep the default output a table. The rest are still available.
Update-TypeData -TypeName 'Difference' -DefaultDisplayPropertySet Change, Target, Item, Values -Force -WhatIf:$false
Main -Root $PSScriptRoot -Update:$Update -UserDataDir $UserDataDir -ExtensionsDir $ExtensionsDir -CodeCommand $CodeCommand
#endregion Main
