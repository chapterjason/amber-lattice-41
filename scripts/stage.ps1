param([int]$Stage)
$ErrorActionPreference = 'Stop'
$t0 = Get-Date
$Ue = 'D:\ue'; $Work = 'C:\w'; New-Item -ItemType Directory -Force $Work | Out-Null
function Log($m) { Add-Content "$Work\m.txt" "stage=$Stage t=$([int]((Get-Date)-$t0).TotalSeconds)s $m" }
function Fail($m) { Write-Host "x $m"; exit 1 }
function Up($tag) { gh release upload $tag "$Work\m.txt#m-$Stage.txt" --repo $env:R --clobber 2>$null | Out-Null }
$cut = 'C:\Android','C:\hostedtoolcache\windows\Java_Temurin-Hotspot_jdk','C:\hostedtoolcache\windows\go','C:\hostedtoolcache\windows\Ruby','C:\hostedtoolcache\windows\PyPy','C:\hostedtoolcache\windows\CodeQL','C:\Program Files (x86)\Android'
foreach ($d in $cut) { if (Test-Path $d) { cmd /c "rmdir /s /q `"$d`"" 2>$null } }
foreach ($t in 'git','gh','7z','python') { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Fail "missing $t" } }
if (-not $env:GH_TOKEN) { Fail "no token" }
$freeGB = [math]::Round((Get-PSDrive D).Free/1GB)
$freeC = [math]::Round((Get-PSDrive C).Free/1GB)
if ($freeGB -lt 100 -or $freeC -lt 35) { Fail "disk $freeGB $freeC" }
$pf = "pf-$env:GITHUB_RUN_ID-$Stage"
Set-Content "$Work\pf.txt" 'ok'
gh release create $pf "$Work\pf.txt" --repo $env:R --title $pf --notes '-' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "store write" }
gh release delete $pf --repo $env:R --yes --cleanup-tag 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "store delete" }
Log "preflight ok freeD=$freeGB freeC=$freeC"
$pinTag = "pin-$env:GITHUB_RUN_ID"
if ($Stage -eq 1) {
  $sha = (git ls-remote https://github.com/UnrealEngine/UnrealEngine "refs/heads/$env:REF").Split("`t")[0]
  Set-Content "$Work\sha.txt" $sha
  gh release create $pinTag "$Work\sha.txt" --repo $env:R --title $pinTag --notes "-" | Out-Null
} else {
  gh release download $pinTag --repo $env:R --pattern sha.txt --dir $Work --clobber
  $sha = (Get-Content "$Work\sha.txt").Trim()
}
Log "sha=$sha"

git init -q $Ue; git -C $Ue remote add origin https://github.com/UnrealEngine/UnrealEngine
git -C $Ue fetch -q --depth 1 origin $sha; git -C $Ue -c advice.detachedHead=false checkout -q FETCH_HEAD
Log "cloned"

$names = 'Android','IOS','TVOS','VisionOS','HoloLens','Maya_AnimationRiggingTools','UnrealEngineLauncher','Documentation'
python -I "$PSScriptRoot\c.py" $Ue @names | Add-Content "$Work\m.txt"
if ($LASTEXITCODE -ne 0) { Up $pinTag; Fail "excludes" }
$ex = $names | ForEach-Object { "--exclude=$_" }
& "$Ue\Engine\Binaries\DotNET\GitDependencies\win-x64\GitDependencies.exe" --force --no-cache --threads=8 @ex *> "$Work\deps.log"
if ($LASTEXITCODE -ne 0) { Get-Content "$Work\deps.log" -Tail 20 | Add-Content "$Work\m.txt"; Up $pinTag; Fail "deps" }
Log "deps tree=$([math]::Round(((Get-ChildItem $Ue -Recurse -File | Measure-Object Length -Sum).Sum)/1GB,1))GB"
$old = [datetime]'2020-01-01'
Get-ChildItem $Ue -Recurse -File -Force | Where-Object { $_.FullName -notlike "$Ue\.git\*" } | ForEach-Object { $_.LastWriteTime = $old }
Log "timestamps fixed"

$stateTag = "state-$env:GITHUB_RUN_ID"
if ($Stage -gt 1) {
  gh release download $stateTag --repo $env:R --dir "$Work\state" --clobber
  & 7z x "$Work\state\state.7z.001" "-o$Ue" -y | Out-Null
  if (Test-Path "$Work\state\out.7z.001") { & 7z x "$Work\state\out.7z.001" -spf -y | Out-Null }
  Remove-Item -Recurse "$Work\state"
  Log "state restored"
}

$bg = @('BuildGraph', '-script=Engine/Build/InstalledEngineBuild.xml', '-target=Make Installed Build Win64',
  '-set:HostPlatformOnly=true', '-set:WithWin64=true', '-set:WithMac=false', '-set:WithLinux=false',
  '-set:WithLinuxArm64=false', '-set:WithAndroid=false', '-set:WithIOS=false', '-set:WithTVOS=false',
  '-set:WithClient=false', '-set:WithServer=false', '-set:WithDDC=false', '-set:WithFullDebugInfo=false',
  '-set:GameConfigurations=Development;Shipping', '-set:BuiltDirectory=C:/b', '-NoUBA')
$job = Start-Job -ArgumentList $Ue, $bg { param($u, $a) Set-Location $u; & .\Engine\Build\BatchFiles\RunUAT.bat @a *> C:\w\build.log; $LASTEXITCODE }
$budget = $t0.AddMinutes(240)
while ($job.State -eq 'Running' -and (Get-Date) -lt $budget) {
  Start-Sleep 120
  $last = (Select-String -Path "$Work\build.log" -Pattern '^\[\d+/\d+\]' -ErrorAction SilentlyContinue | Select-Object -Last 1).Line
  Log "building freeD=$([math]::Round((Get-PSDrive D).Free/1GB,1))GB last=$last"
}
$finished = $job.State -ne 'Running'
if (-not $finished) { Stop-Job $job; Get-Process dotnet, cl, link, UnrealBuildTool -ErrorAction SilentlyContinue | Stop-Process -Force }
$rc = if ($finished) { Receive-Job $job } else { 'timeout' }
Get-Content "$Work\build.log" -Tail 40 | Add-Content "$Work\m.txt"
Log "build finished=$finished rc=$rc"

if ($finished -and "$rc" -eq '0') {
  $out = "C:\b\Windows"
  $ver = (Get-Content "$Ue\Engine\Build\Build.version" | ConvertFrom-Json)
  $v = "$($ver.MajorVersion).$($ver.MinorVersion).$($ver.PatchVersion)"
  $tag = "engine-$v-win64"; $base = "UE_$($ver.MajorVersion).$($ver.MinorVersion)-Win64"
  $bytes = (Get-ChildItem $out -Recurse -File | Measure-Object Length -Sum).Sum
  Log "installed_build bytes=$bytes"
  Remove-Item -Recurse -Force $Ue -ErrorAction SilentlyContinue
  $Work = 'D:\a'; New-Item -ItemType Directory -Force $Work | Out-Null; Copy-Item C:\w\m.txt $Work
  Push-Location $out
  & 7z a -v1900m -mx=5 "$Work\$base.7z" "Engine" | Out-Null
  Get-ChildItem $out -Directory | Where-Object Name -ne 'Engine' | ForEach-Object { Log "not archived: $($_.Name)" }
  Pop-Location
  $parts = Get-ChildItem "$Work\$base.7z.*" | Sort-Object Name
  $m = [ordered]@{ schema = 'engine-archive/1'; tag = $tag; engineVersion = $v; platform = 'Win64'; root = 'Engine/';
    createdAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); unpackedBytes = $bytes;
    parts = @($parts | ForEach-Object { [ordered]@{ name = $_.Name; size = $_.Length; sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower() } }) }
  $m | ConvertTo-Json -Depth 4 | Set-Content "$Work\$base.json" -Encoding utf8NoBOM
  gh release delete $tag --repo $env:R --yes --cleanup-tag 2>$null | Out-Null
  gh release create $tag $parts.FullName --repo $env:R --title $tag --notes "-" | Out-Null
  gh release upload $tag "$Work\$base.json" --repo $env:R | Out-Null
  Log "uploaded parts=$($parts.Count)"
  Up $pinTag
  "done=true" >> $env:GITHUB_OUTPUT
} elseif (-not $finished) {
  Push-Location $Ue
  $dirs = Get-ChildItem Engine -Recurse -Directory -Force | Where-Object { $_.Name -in 'Intermediate','Binaries' -and $_.FullName -notmatch '\\(Intermediate|Binaries)\\.*\\(Intermediate|Binaries)$' } | ForEach-Object { Resolve-Path -Relative $_.FullName }
  if (Test-Path Engine\Saved) { $dirs += '.\Engine\Saved' }
  if (Test-Path LocalBuilds) { $dirs += '.\LocalBuilds' }
  Set-Content "$Work\state-list.txt" $dirs
  & 7z a -v1900m -mx=1 "$Work\state.7z" "@$Work\state-list.txt" | Out-Null
  Pop-Location
  Log "state dirs=$($dirs.Count)"
  gh release delete $stateTag --repo $env:R --yes 2>$null
  if (Test-Path C:\b) { & 7z a -v1900m -mx=1 -spf "$Work\out.7z" C:\b | Out-Null }
  gh release create $stateTag (Get-ChildItem "$Work\state.7z.*","$Work\out.7z.*" -ErrorAction SilentlyContinue).FullName --repo $env:R --title $stateTag --notes "-" | Out-Null
  Log "state saved parts=$((Get-ChildItem "$Work\state.7z.*").Count)"
  Up $pinTag
  "done=false" >> $env:GITHUB_OUTPUT
} else { Up $pinTag; throw "rc=$rc" }
