# VS Code Profiles

My VS Code setup for machines that don't use my Settings Sync: work machines, VMs, and new installs. My own PCs get the same setup through Settings Sync.

`Install-VSCodeProfiles.ps1` copies this repository to a machine. `Compare-VSCodeProfiles.ps1` shows how my own PC differs, so I can update the repository. Neither one commits or pushes.

## Profiles

| Profile | Purpose | Contents |
| --- | --- | --- |
| Default | Lean base for working with AI agents | 7 extensions |
| Lightweight | What new windows open with | Inherits everything from Default |
| Development | Coding by hand | 33 extensions and its own settings; inherits Default's shortcuts, snippets, and tasks |

## Set Up a Machine

You need VS Code with its `code` command on `PATH`, and [PowerShell 7.4 or later](https://learn.microsoft.com/powershell/scripting/install/installing-powershell).

1. Clone this repository, or download it as a ZIP file, and open PowerShell 7 in it. No GitHub sign-in is needed.
2. Add any settings only this machine needs, such as a proxy, to `settings/local.json`. Git ignores that file.
3. Close every VS Code window.
4. Preview the changes:

   ```powershell
   .\Install-VSCodeProfiles.ps1 -WhatIf
   ```

5. Apply them. The first run took about 5 minutes, mostly downloading extensions:

   ```powershell
   .\Install-VSCodeProfiles.ps1
   ```

The table at the end lists any extension that is missing, or installed but not in the lists. To update a machine later, pull and run the script again.

| Option | Effect |
| --- | --- |
| `-TrustedMachine` | Lets AI agents run without permission prompts and turns off Workspace Trust. Use it only on machines you fully control. |
| `-Prune` | Uninstalls extensions that aren't in the lists |
| `-AllowSettingsSync` | Runs on a machine that has used Settings Sync, which the script otherwise refuses. VS Code then uploads the result to the signed-in account. |

`Get-Help .\Install-VSCodeProfiles.ps1 -Full` describes the rest.

## Change the Setup

| Path | Holds |
| --- | --- |
| `settings/base.json` | Settings shared by all profiles |
| `settings/default.json`, `settings/development.json` | Settings for one profile |
| `settings/trusted-machine.json` | AI permission settings, applied only with `-TrustedMachine` |
| `settings/local.json` | Settings for this machine only, applied last; ignored by Git |
| `settings/excluded.txt` | Settings that the comparison ignores because they differ per machine |
| `extensions/*.txt` | Extension IDs for each profile, one per line |
| `user/` | Keyboard shortcuts, tasks, and snippets |
| `private-terms.txt` | Names that must never be published, one per line; ignored by Git |

A later file replaces a setting from an earlier one: base, profile, trusted machine, then local.

### Copy Changes From VS Code

Run this on a personal PC, not a work machine. VS Code can stay open.

1. List employer names, PC names, and similar in `private-terms.txt`, so they are never copied.
2. See what differs. Add `| Format-List` for full values:

   ```powershell
   .\Compare-VSCodeProfiles.ps1
   ```

3. Copy the differences into this repository's files:

   ```powershell
   .\Compare-VSCodeProfiles.ps1 -Update
   ```

4. Read `git diff`, undo anything that shouldn't be public, then commit and push.

Anything that looks private stays out and is marked `Held back`: credentials, email and network addresses, URLs, file paths, this PC's user and computer names, and `private-terms.txt` entries. The check can't recognize everything, so step 4 matters. To publish a held-back item anyway, edit the file by hand. To stop seeing one, add it to `settings/excluded.txt`, unless its name is private.

### Keep Out

This repository is public. Keep these out of it: `mcp.json`, API keys, internal addresses, anything from an employer, and paths that exist on only one machine.

## Undo

Each run first copies the files it replaces to `ProfileBackups` in VS Code's user data folder (`%APPDATA%\Code` on Windows). To go back, close VS Code and copy a backup's contents over the `User` folder. Extensions aren't part of the backup.
