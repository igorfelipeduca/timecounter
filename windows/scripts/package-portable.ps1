$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Portable = Join-Path $Root 'portable'
$Zip = Join-Path $Root 'release\TimeCounter-portable.zip'
if (!(Test-Path (Join-Path $Root 'target\release\TimeCounter.exe'))) { throw 'Build target\release\TimeCounter.exe first.' }
if (!(Test-Path (Join-Path $Root 'target\release\TimeCounterCLI.exe'))) { throw 'Build target\release\TimeCounterCLI.exe first.' }
if (Test-Path $Portable) { Remove-Item -LiteralPath $Portable -Recurse -Force }
New-Item -ItemType Directory -Path $Portable -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $Root 'target\release\TimeCounter.exe') -Destination (Join-Path $Portable 'TimeCounter.exe')
Copy-Item -LiteralPath (Join-Path $Root 'target\release\TimeCounterCLI.exe') -Destination (Join-Path $Portable 'TimeCounterCLI.exe')
New-Item -ItemType Directory -Path (Split-Path -Parent $Zip) -Force | Out-Null
if (Test-Path $Zip) { Remove-Item -LiteralPath $Zip -Force }
Compress-Archive -LiteralPath (Join-Path $Portable 'TimeCounter.exe'),(Join-Path $Portable 'TimeCounterCLI.exe') -DestinationPath $Zip -CompressionLevel Optimal
Get-FileHash -Algorithm SHA256 -LiteralPath $Zip
