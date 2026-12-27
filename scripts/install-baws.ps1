# Installs `baws`, the command-line program of blood-aws, on Windows, from the program a
# release carries: no Blood toolchain, no clone and no build. It is scripts/install-baws.sh
# for Windows, and does the same checks in the same order.
#
#   irm https://raw.githubusercontent.com/guizmaii-opensource/blood-aws/v1.1.0/scripts/install-baws.ps1 -OutFile install-baws.ps1; ./install-baws.ps1 -Version v1.1.0
#
# -Version vX.Y.Z is required, and is the tag of a release: there is no "latest".
# `baws version` prints this very line with its own version in it.
#
# What it does, and it stops at the first that fails:
#
#   1. takes baws-<version>-windows-x86_64.exe, the one program a release carries for
#      Windows. On another processor it ends with status 3 and the line that builds baws
#      from source;
#   2. fetches SHA256SUMS and that program from
#      https://github.com/$env:BAWS_REPOSITORY/releases/download/<version>/, over HTTPS with
#      TLS 1.2 or newer;
#   3. refuses the program when SHA256SUMS has no line for it, more than one, or another
#      SHA-256 than the file it fetched has (Get-FileHash);
#   4. puts it in place in one step: written beside its place under a name nobody could
#      tell, then moved over what was there;
#   5. prints where it is, its SHA-256, and the command that asks GitHub who built it.
#
# The program needs the Visual C++ runtime (VCRUNTIME140.dll), which the Visual Studio Build
# Tools that Blood itself needs on Windows bring, and so does the "Visual C++
# Redistributable" of Microsoft.
#
# Environment:
#
#   BAWS_INSTALL_DIR   where baws.exe goes. Default: %LOCALAPPDATA%\blood-aws\bin.
#   BAWS_REPOSITORY    OWNER/NAME of the repository. Default: guizmaii-opensource/blood-aws.
#   BAWS_RELEASE_BASE  FOR THE TESTS OF THIS SCRIPT ONLY: the address that stands in for
#                      https://github.com/OWNER/NAME/releases/download, as https://… or as a
#                      directory by its full path. The run says so in its first line.
#
# Status: 0 installed; 1 refused, or a step failed (nothing was installed); 2 usage;
# 3 no release carries a baws for this machine.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Version
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Install-Baws {
    param([string]$Version)

    $me = 'install-baws.ps1'
    $buildLine = 'blood build baws.main --release -o baws.exe'

    function Refuse([string[]]$Lines) {
        foreach ($line in $Lines) { [Console]::Error.WriteLine("${me}: $line") }
        [Console]::Error.WriteLine("${me}: nothing was installed.")
        exit 1
    }
    # A word as PowerShell takes it for one: between single quotes, each quote in it twice.
    function Quoted([string]$Word) {
        if ($Word -cmatch '^[A-Za-z0-9_./:\\+=-]+$') { return $Word }
        return "'" + ($Word -replace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'"
    }

    # The tag of a release and nothing else: it becomes part of an address and of a file name.
    if ($Version -cnotmatch '\Av[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?\z') {
        [Console]::Error.WriteLine("${me}: -Version takes the tag of a release, as v1.1.0: what it was given is none")
        exit 2
    }
    $repository = if ($env:BAWS_REPOSITORY) { $env:BAWS_REPOSITORY } else { 'guizmaii-opensource/blood-aws' }
    if ($repository -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9_.-]+\z') {
        [Console]::Error.WriteLine("${me}: BAWS_REPOSITORY takes OWNER/NAME, as guizmaii-opensource/blood-aws: what it holds is none")
        exit 2
    }

    # The processor of the system, which a program of 32 bits finds in the second variable.
    $processor = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    if (-not $onWindows -or $processor -notin @('AMD64', 'x86_64', 'x64')) {
        $what = if ($onWindows) { "Windows on $processor" } else { 'this system (this script is for Windows; scripts/install-baws.sh is for Linux and macOS)' }
        [Console]::Error.WriteLine("${me}: no release carries a baws for $what.")
        [Console]::Error.WriteLine("${me}: nothing was installed. Build it from source instead, in a clone of $Version (it needs Blood):")
        [Console]::Error.WriteLine("    $buildLine")
        exit 3
    }
    $asset = "baws-$Version-windows-x86_64.exe"

    $base = "https://github.com/$repository/releases/download"
    $fromDirectory = $false
    if ($env:BAWS_RELEASE_BASE) {
        if ($env:BAWS_RELEASE_BASE -cmatch '\Ahttps://.') {
            $base = $env:BAWS_RELEASE_BASE.TrimEnd('/')
        } elseif ([System.IO.Path]::IsPathRooted($env:BAWS_RELEASE_BASE) -and (Test-Path -LiteralPath $env:BAWS_RELEASE_BASE -PathType Container)) {
            $base = $env:BAWS_RELEASE_BASE.TrimEnd('\', '/')
            $fromDirectory = $true
        } else {
            [Console]::Error.WriteLine("${me}: BAWS_RELEASE_BASE, which is for the tests of this script, takes https://… or a directory by its full path")
            exit 2
        }
        [Console]::Error.WriteLine("${me}: BAWS_RELEASE_BASE IS SET: the release is read from $base, NOT from GitHub. That is for the tests of this script.")
    }

    $dir = if ($env:BAWS_INSTALL_DIR) { $env:BAWS_INSTALL_DIR } else {
        if (-not $env:LOCALAPPDATA) { Refuse @('neither BAWS_INSTALL_DIR nor LOCALAPPDATA is set: there is no place to install to') }
        Join-Path $env:LOCALAPPDATA 'blood-aws\bin'
    }
    if (-not [System.IO.Path]::IsPathRooted($dir)) { Refuse @("BAWS_INSTALL_DIR takes a directory by its full path: $dir is none") }
    $target = Join-Path $dir 'baws.exe'
    if (Test-Path -LiteralPath $target -PathType Container) { Refuse @("$target is a directory: baws cannot be put there") }

    # TLS 1.2 and newer, and nothing older, whatever this PowerShell would take by default.
    $protocols = [System.Net.SecurityProtocolType]::Tls12
    if ([System.Enum]::GetNames([System.Net.SecurityProtocolType]) -contains 'Tls13') {
        $protocols = $protocols -bor [System.Net.SecurityProtocolType]::Tls13
    }
    [System.Net.ServicePointManager]::SecurityProtocol = $protocols

    # Get NAME TO LIMIT: the file NAME of the release into TO, at most LIMIT bytes of it.
    function Get-ReleaseFile([string]$Name, [string]$To, [long]$Limit) {
        if ($fromDirectory) {
            $from = Join-Path (Join-Path $base $Version) $Name
            if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { Refuse @("the release $Version has no file $Name (looked for $from)") }
            Copy-Item -LiteralPath $from -Destination $To -Force
        } else {
            $url = "$base/$Version/$Name"
            if ($url -cnotmatch '\Ahttps://') { Refuse @("$url is not an address over HTTPS") }
            try {
                # Windows PowerShell 5.1 has no -HttpVersion and no -SslProtocol: the protocols are
                # set above for it. -UseBasicParsing is what it needs where no browser is set up.
                Invoke-WebRequest -Uri $url -OutFile $To -UseBasicParsing -MaximumRedirection 5 -TimeoutSec 600
            } catch {
                $status = $null
                if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
                if ($status -eq 404) {
                    Refuse @("the release $Version of $repository has no file $Name ($url answers 404)",
                        '    Releases before 1.1.0 carry no baws.')
                }
                Refuse @("could not fetch ${url}: $($_.Exception.Message)")
            }
        }
        if ((Get-Item -LiteralPath $To -Force).Length -gt $Limit) { Refuse @("$Name is larger than $Limit bytes: not what a release holds") }
    }

    $work = Join-Path ([System.IO.Path]::GetTempPath()) ('baws-install.' + [System.IO.Path]::GetRandomFileName())
    $new = $null
    try {
        New-Item -ItemType Directory -Path $work | Out-Null
        $sums = Join-Path $work 'SHA256SUMS'
        Get-ReleaseFile 'SHA256SUMS' $sums 1048576
        # The lines of this file and no other: a sum, two blanks (or a blank and a star), the name.
        $found = @()
        foreach ($line in [System.IO.File]::ReadAllLines($sums)) {
            $words = @($line -split '\s+' | Where-Object { $_ -ne '' })
            if ($words.Count -eq 2 -and ($words[1] -creplace '^\*', '') -ceq $asset) { $found += $words[0] }
        }
        if ($found.Count -eq 0) { Refuse @("SHA256SUMS of $Version has no line for ${asset}: there is nothing to hold the program against") }
        if ($found.Count -gt 1) { Refuse @("SHA256SUMS of $Version has more than one line for $asset") }
        $expected = $found[0]
        if ($expected -cnotmatch '\A[0-9a-f]{64}\z') { Refuse @("what SHA256SUMS of $Version has for $asset is no SHA-256") }

        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # Beside its place, so that the move is one step on one volume, under a name nobody could tell.
        $new = Join-Path $dir ('.baws.new.' + [System.IO.Path]::GetRandomFileName())
        Get-ReleaseFile $asset $new 268435456
        $actual = (Get-FileHash -LiteralPath $new -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -cne $expected) {
            Refuse @("$asset is not the file that was expected.", "    its SHA-256:  $actual", "    SHA256SUMS:   $expected")
        }
        # One step: what was there is replaced whole, or stays as it was. A baws.exe that
        # is running cannot be replaced on Windows, and the move then says so.
        try {
            Move-Item -LiteralPath $new -Destination $target -Force
        } catch {
            Refuse @("could not put $target in place: $($_.Exception.Message)")
        }
        $new = $null

        Write-Output "installed: $target"
        Write-Output "SHA-256:   $actual  (as SHA256SUMS of $Version lists it for $asset)"
        Write-Output 'To ask GitHub who built it (needs gh, logged in):'
        Write-Output "    gh attestation verify $(Quoted $target) --repo $repository --signer-workflow $repository/.github/workflows/release-crt.yml --source-ref refs/tags/$Version --deny-self-hosted-runners"
        $onPath = @($env:PATH -split ';' | Where-Object { $_.TrimEnd('\') -ieq $dir.TrimEnd('\') }).Count -gt 0
        if (-not $onPath) {
            Write-Output "$dir is not on your PATH. For this PowerShell:"
            Write-Output "    `$env:PATH = $(Quoted ($dir + ';')) + `$env:PATH"
        }
    } finally {
        # Also when the run is refused or interrupted: nothing of it stays behind.
        if ($new -and (Test-Path -LiteralPath $new)) { Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Install-Baws -Version $Version
