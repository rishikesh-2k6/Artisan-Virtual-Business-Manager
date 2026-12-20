<#
.SYNOPSIS
  Creates the SAHAJ release signing key (run ONCE, by you).

.DESCRIPTION
  Android only installs an update if it is signed with the same key as the installed app.
  This creates mobile\android\sahaj-release.jks and mobile\android\key.properties (both
  git-ignored). After this, deploy.ps1 builds APKs signed with your own key.

  BACK UP BOTH FILES (e.g. to a USB drive or a password manager). If they are lost, no
  phone that has SAHAJ installed can ever be updated: every artisan would have to
  uninstall (losing nothing on the server, but it is a bad experience).

  Phones that have an APK signed with the old debug key must uninstall SAHAJ once
  before installing the first APK signed with this key.

  You type the password yourself; it is written only to key.properties on this PC.
#>
$ErrorActionPreference = "Stop"
$android = Join-Path $PSScriptRoot "..\mobile\android" | Resolve-Path
$jks = Join-Path $android "sahaj-release.jks"
$props = Join-Path $android "key.properties"
if (Test-Path $jks) { throw "A key already exists at $jks. Do not replace it: updates to installed apps would stop working." }

$keytool = @(
  "$env:JAVA_HOME\bin\keytool.exe",
  "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe",
  "C:\Program Files\Android\Android Studio\jre\bin\keytool.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $keytool) { $keytool = (Get-Command keytool -ErrorAction SilentlyContinue).Source }
if (-not $keytool) { throw "keytool not found. Install Android Studio, or set JAVA_HOME." }

$secure = Read-Host "Choose a keystore password (at least 8 characters)" -AsSecureString
$confirm = Read-Host "Type it again" -AsSecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
$plain2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($confirm))
if ($plain -ne $plain2) { throw "The passwords do not match." }
if ($plain.Length -lt 8) { throw "Use at least 8 characters." }

& $keytool -genkeypair -v -keystore $jks -storetype JKS -keyalg RSA -keysize 2048 -validity 10000 `
  -alias sahaj -storepass $plain -keypass $plain -dname "CN=SAHAJ, O=SAHAJ, C=IN"
if ($LASTEXITCODE -ne 0) { throw "keytool failed." }

@"
storeFile=sahaj-release.jks
storePassword=$plain
keyAlias=sahaj
keyPassword=$plain
"@ | Set-Content -Path $props -Encoding ascii
$plain = $null; $plain2 = $null

Write-Host ""
Write-Host "[OK] Release key created: $jks" -ForegroundColor Green
Write-Host "[OK] key.properties written (git-ignored)." -ForegroundColor Green
Write-Host "NOW back up BOTH files somewhere safe, then run infra\deploy.ps1." -ForegroundColor Yellow
