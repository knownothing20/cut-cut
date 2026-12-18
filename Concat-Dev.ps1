param([switch]$Check, [switch]$BuildOnly, [switch]$Verify, [switch]$FromSource)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$release = '89a88f7bdb19fda43c32f4790b79d505e9cad68c'
$installed = Join-Path $PSScriptRoot 'vendor\current'
$head = git rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the local checkout.' }
$inputs = @('src', 'assets', 'models', 'scripts', 'android-native')
git diff --quiet $release -- @inputs
$diff = $LASTEXITCODE
if ($diff -gt 1) { throw 'Cannot compare the checkout to the packaged release.' }
$changes = git ls-files --others --exclude-standard -- @inputs
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect local changes.' }
$useRelease = !$FromSource -and $diff -eq 0 -and !$changes -and
    (Test-Path -LiteralPath "$installed\concat.exe") -and
    (Test-Path -LiteralPath "$installed\source.txt") -and
    ((Get-Content -LiteralPath "$installed\source.txt" -Raw).Trim() -eq $release)
if ($useRelease) {
    $exe = Join-Path $installed 'concat.exe'
    Write-Host "cut-cut (matches $release): $exe"
} else {
    Write-Host "Local source build (Cargo quick profile): $head"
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
