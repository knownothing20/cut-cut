param([switch]$Check, [switch]$BuildOnly, [switch]$Verify, [switch]$FromSource, [switch]$CloudBuild)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$installed = Join-Path $PSScriptRoot 'vendor\current'
if ($CloudBuild) {
    if ($FromSource -or $BuildOnly -or $Verify) { throw 'Use -CloudBuild alone or with -Check.' }
    # Only the dedicated workflow branch is Windows-only. Its checkout input
    # must be a full commit on our own main, never the workflow branch itself.
    $repo = 'knownothing20/cut-cut'
    $branch = 'build/windows-x64'
    $origin = git remote get-url origin
    if ($LASTEXITCODE -ne 0 -or $origin -notin @("https://github.com/$repo.git", "https://github.com/$repo", "git@github.com:$repo.git")) {
        throw 'Unexpected origin. No workflow was started.'
    }
    $head = git rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0 -or $head -notmatch '^[0-9a-f]{40}$') { throw 'Cannot identify the source commit.' }
    $inputs = @('src', 'assets', 'models', 'scripts', 'android-native')
    $changes = git status --porcelain --untracked-files=no -- @inputs
    if ($LASTEXITCODE -ne 0 -or $changes) { throw 'Commit tracked build inputs before building.' }
    $newInputs = git ls-files --others --exclude-standard -- @inputs
    if ($LASTEXITCODE -ne 0 -or $newInputs) { throw 'Review untracked build inputs first.' }
    $refs = gh api "repos/$repo/git/matching-refs/heads/" --jq '.[] | [.object.sha,.ref] | @tsv'
    if ($LASTEXITCODE -ne 0 -or $refs -notcontains "$head`trefs/heads/main") {
        throw 'HEAD must match origin/main. No push or build was attempted.'
    }
    $workflow = 'ca464e7ca82a11848caa2f5d786110dcbcd6cf85'
    if ($refs -notcontains "$workflow`trefs/heads/$branch") { throw 'Review the changed Windows workflow before dispatch.' }
    Write-Host "GitHub Actions: $repo, $branch, Windows x64, source $head"
    if ($Check) { exit 0 }
    gh workflow run build-app.yml --repo $repo --ref $branch -f "ref=$head"
    if ($LASTEXITCODE -ne 0) { throw 'Check Actions for an existing run before retrying.' }
    exit 0
}
if ($BuildOnly -and !$FromSource) { throw 'Use -CloudBuild for GitHub Actions or -FromSource -BuildOnly for a local build.' }
if (!$FromSource) {
    $exe = Join-Path $installed 'concat.exe'
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Install the verified Windows build under vendor\current first.' }
    Write-Host "Installed cut-cut: $exe"
} else {
    Write-Host 'Explicit local source build (Cargo quick profile)'
    if (!$Check) {
        $vc = Join-Path $PSScriptRoot 'vendor\dev\msvc\VC\Tools\MSVC\14.44.35207'
        if (!(Test-Path "$vc\bin\Hostx64\x64\link.exe") -or !(Test-Path "$vc\lib\x64\msvcprt.lib")) {
            $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
            if (!(Test-Path $vswhere)) { throw 'Install the MSVC v143 x64 build tools.' }
            $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
            if (!$vs) { throw 'Install the MSVC v143 x64 build tools.' }
            $tools = Get-ChildItem "$vs\VC\Tools\MSVC" -Directory |
                Where-Object { [version]$_.Name -ge [version]'14.44' } |
                Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
            if (!$tools) { throw 'Install MSVC 14.44 or newer to link the upstream Skia Windows binaries.' }
            $vc = $tools.FullName
        }
        $env:VCINSTALLDIR = (Resolve-Path "$vc\..\..\..").Path + '\'
        $env:VCToolsInstallDir = $vc + '\'
        $sdk = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10
        $version = (Get-ChildItem (Join-Path $sdk 'Lib') -Directory | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
        if (!$env:FFMPEG_DIR) {
            $env:FFMPEG_DIR = Join-Path $PSScriptRoot 'vendor\dev\ffmpeg-n8.1.3-9-g29e619e767-win64-lgpl-shared-8.1'
        }
        if (!$env:LIBCLANG_PATH) {
            $llvm = @("$env:ProgramFiles\LLVM\bin", 'D:\Program Files\LLVM\bin') |
                Where-Object { Test-Path "$_\libclang.dll" } | Select-Object -First 1
            if (!$llvm) { throw 'Set LIBCLANG_PATH to the LLVM bin directory.' }
            $env:LIBCLANG_PATH = $llvm
        }
        if (!$env:ORT_LIB_LOCATION) {
            $env:ORT_LIB_LOCATION = Join-Path $PSScriptRoot 'vendor\dev\runtimes\win-x64\native'
        }
        $env:ORT_PREFER_DYNAMIC_LINK = '1'
        $env:CMAKE_GENERATOR = 'Ninja'
        $env:CC = 'clang-cl'
        $env:CXX = 'clang-cl'
        $env:CXXFLAGS = "/EHsc $env:CXXFLAGS".Trim()
        $env:PATH = "$vc\bin\Hostx64\x64;$sdk\bin\$version\x64;$env:LIBCLANG_PATH;$env:FFMPEG_DIR\bin;$env:ORT_LIB_LOCATION;$env:PATH"
        $env:LIB = "$vc\lib\x64;$sdk\Lib\$version\ucrt\x64;$sdk\Lib\$version\um\x64;$env:LIB"
        $env:INCLUDE = "$vc\include;$sdk\Include\$version\ucrt;$sdk\Include\$version\shared;$sdk\Include\$version\um;$sdk\Include\$version\winrt;$env:INCLUDE"
        $env:CARGO_TARGET_DIR = Join-Path $PSScriptRoot 'src\target'
        $skia = Join-Path $PSScriptRoot 'vendor\dev\skia-binaries-30669978c3f39a73e8a7-x86_64-pc-windows-msvc-d3d-ganesh-gl-jpegd-jpege-pdf.tar.gz'
        if (!$env:SKIA_BINARIES_URL -and (Test-Path -LiteralPath $skia) -and
            ((Get-Content -Raw 'src\Cargo.lock') -match 'name = "skia-bindings"\s+version = "0\.157\.0"') -and
            ((Get-FileHash -LiteralPath $skia).Hash -eq '5428b8b4b9eadf5fa583d1d583d07e137e239500248531d5366857ee065576d5')) {
            $env:SKIA_BINARIES_URL = 'file://' + $skia.Replace('\','/')
        }
        # Respect a selected toolchain. Use the local stable MSVC toolchain
        # when the upstream pin would trigger a download on desktop launch.
        if (!$env:RUSTUP_TOOLCHAIN -and (Get-Command rustup -ErrorAction SilentlyContinue)) {
            $pin = (Select-String -Path 'src\rust-toolchain.toml' -Pattern '^channel = "([^"]+)"').Matches[0].Groups[1].Value
            $available = rustup toolchain list
            if (!($available -like "$pin-x86_64-pc-windows-msvc*") -and ($available -like 'stable-x86_64-pc-windows-msvc*')) {
                $env:RUSTUP_TOOLCHAIN = 'stable-x86_64-pc-windows-msvc'
            }
        }
        Push-Location src
        try {
            cargo build --locked --profile quick -p concat
            if ($LASTEXITCODE -ne 0) { throw 'Local build failed. The old editor was not started.' }
        } finally { Pop-Location }
        $exe = Join-Path $env:CARGO_TARGET_DIR 'quick\concat.exe'
    }
}
if ($Check) { exit 0 }
if ($Verify) {
    $p = Start-Process -FilePath $exe -ArgumentList '--version' -Wait -NoNewWindow -PassThru
    exit $p.ExitCode
}
if (!$BuildOnly) { Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) }
