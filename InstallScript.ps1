# Install into registered Reallusion applications. Install.bat requests elevation.
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$package = 'Blender Pipeline Plugin'
$source = $PSScriptRoot
$sourceIsGit = Test-Path -LiteralPath (Join-Path $source '.git')
$registryKeys = @(
    'HKLM:\SOFTWARE\Reallusion\iClone\8.0'
    'HKLM:\SOFTWARE\Reallusion\Character Creator\4.0'
    'HKLM:\SOFTWARE\Reallusion\Character Creator\5.0'
)
$overlay = Join-Path $source 'btp\_hub_registration.py'
$expectedOverlay = $null
$plans = @()
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'

foreach ($key in $registryKeys) {
    if (-not (Test-Path -LiteralPath $key)) { continue }
    $bin = [IO.Path]::GetFullPath((Get-ItemPropertyValue -LiteralPath $key -Name 'Install Path'))
    $open = Join-Path $bin 'OpenPlugin'
    $active = Join-Path $open $package
    # Enumerate rather than Test-Path to include a junction with a missing target.
    $children = @(if (Test-Path -LiteralPath $open) { Get-ChildItem -LiteralPath $open -Directory -Force })
    $prior = @($children | Where-Object { $_.Name -eq $package -or $_.Name -match '^Blender Pipeline Plugin\.pre-junction-backup-\d{8}-\d{6}$' })
    $current = $prior | Where-Object { $_.Name -eq $package }
    $correct = $sourceIsGit -and $current -and $current.LinkType -eq 'Junction' -and $current.Target -contains $source
    foreach ($item in $prior) {
        $entry = Join-Path $item.FullName 'main.py'
        if (-not (Test-Path -LiteralPath $entry -PathType Leaf)) { continue }
        $priorOverlay = Join-Path $item.FullName 'btp\_hub_registration.py'
        $hasOverlay = Test-Path -LiteralPath $priorOverlay -PathType Leaf
        $registrationFile = if ($hasOverlay) { $priorOverlay } else { $entry }
        $code = [IO.File]::ReadAllText($registrationFile).Replace([string][char]13,'')
        if ($code -notmatch '(?m)^rl_plugin\s*=\s*\{') {
            if ($hasOverlay) { throw "Incomplete Hub registration in $priorOverlay" }
            continue
        }
        $first = $code.IndexOf('product_name = ')
        $last = if ($hasOverlay) { $code.Length } else { $code.IndexOf('def initialize_plugin():') }
        if ($first -lt 0 -or $last -le $first) { throw "Unrecognized Hub entry point in $entry" }
        $registration = $code.Substring($first, $last - $first).TrimEnd()
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($registration))).Replace('-','') }
        finally { $sha.Dispose() }
        # The registration block is identical on the supported CC/iClone Hub packages.
        # A changed block needs review before it can be loaded as Python.
        if ($digest -ne '7AF2298DD3B6DDDF7E686DF013D5A5BA95363E649D747B2712964D4A6A6E3E39') {
            throw "Unrecognized Reallusion Hub registration block in $entry"
        }
        $expectedOverlay = "import RLPy" + [char]10 + [char]10 + $registration + [char]10
    }
    $retire = @($prior | Where-Object { -not ($correct -and $_.Name -eq $package) })
    $plans += [pscustomobject]@{
        Open = $open; Active = $active; Create = -not $correct; Retire = $retire
        Archive = Join-Path $bin "Blender Pipeline Plugin Backups\$stamp"
    }
}
if (-not $plans) { throw 'No supported Reallusion installation was found.' }
if ($expectedOverlay -and (Test-Path -LiteralPath $overlay)) {
    $existing = [IO.File]::ReadAllText($overlay).Replace([string][char]13,'')
    if ($existing -cne $expectedOverlay) { throw "Registration already exists and differs: $overlay" }
}
$changes = @($plans | Where-Object { $_.Create -or $_.Retire.Count })
if ($WhatIfPreference) {
    $plans | Select-Object Active, Create, @{Name='Retire';Expression={ $_.Retire.Name -join ', ' }}
    return
}
if ($changes.Count -and -not $PSCmdlet.ShouldProcess(($changes.Active -join ', '), 'Install Blender Pipeline Plugin')) { return }
if ($changes.Count -and (Get-Process -Name iClone,CharacterCreator -ErrorAction SilentlyContinue)) {
    throw 'Close Character Creator and iClone before changing their startup plugins.'
}
if ($expectedOverlay -and -not (Test-Path -LiteralPath $overlay)) {
    [IO.File]::WriteAllText($overlay, $expectedOverlay, [Text.UTF8Encoding]::new($false))
}
$moved = @()
$created = @()
try {
    foreach ($plan in $changes) {
        [IO.Directory]::CreateDirectory($plan.Open) | Out-Null
        foreach ($item in $plan.Retire) {
            # Only children of the registry-derived OpenPlugin folder can be moved.
            if ($item.Parent.FullName -ne $plan.Open) { throw "Unexpected plugin path $($item.FullName)" }
            [IO.Directory]::CreateDirectory($plan.Archive) | Out-Null
            $saved = Join-Path $plan.Archive $item.Name
            [IO.Directory]::Move($item.FullName, $saved)
            $moved += [pscustomobject]@{ Current=$saved; Original=$item.FullName }
        }
        if (-not $plan.Create) { continue }
        if ($sourceIsGit) {
            New-Item -ItemType Junction -Path $plan.Active -Target $source | Out-Null
        } else {
            [IO.Directory]::CreateDirectory($plan.Active) | Out-Null
        }
        $created += $plan
        if (-not $sourceIsGit) {
            foreach ($name in 'btp','icons','scripts','main.py','README.md','LICENSE') {
                Copy-Item -LiteralPath (Join-Path $source $name) -Destination $plan.Active -Recurse
            }
        }
        if (-not (Test-Path -LiteralPath (Join-Path $plan.Active 'btp\vars.py') -PathType Leaf)) {
            throw "Installed package verification failed: $($plan.Active)"
        }
    }
} catch {
    [array]::Reverse($created)
    foreach ($plan in $created) {
        if ($sourceIsGit) {
            [IO.Directory]::Delete($plan.Active)
        } else {
            # Retain only this attempted copy, outside the plugin search path.
            [IO.Directory]::CreateDirectory($plan.Archive) | Out-Null
            [IO.Directory]::Move($plan.Active, (Join-Path $plan.Archive 'Failed installation'))
        }
    }
    [array]::Reverse($moved)
    foreach ($item in $moved) { [IO.Directory]::Move($item.Current,$item.Original) }
    throw
}
$plans | ForEach-Object { Write-Output "Installed: $($_.Active)" }
