<#
.SYNOPSIS
  One-command AWS deployment of SAHAJ (ap-south-1).

.DESCRIPTION
  1. sam build + sam deploy of template.yaml. Creates or updates the stack:
     S3, DynamoDB, Lambdas, Step Functions, HTTP API, CloudFront and the budget.
  2. Seeds pricing reference rows and two demo B2B orders into DynamoDB.
  3. Builds the release APK with the AWS API URL baked in (flutter --dart-define).
  4. Uploads the storefront, config.js, the APK and a QR install page to S3, then
     invalidates CloudFront.

  Run from anywhere:  .\artisan-vbm\infra\deploy.ps1 -BudgetEmail you@example.com

.PARAMETER BudgetEmail       Email for the cost alarm (recommended).
.PARAMETER DemoArtisanPhone  Phone used at login in the app. Demo orders are stored under it.
.PARAMETER EnhancerImageUri  Optional ECR image from build_rembg_image.ps1 (rembg background removal).
.PARAMETER BedrockModelId    Optional Bedrock model / inference profile (default apac.amazon.nova-lite-v1:0).
.PARAMETER SkipApk           Skip the Flutter build (re-uses the existing APK, if any).
.PARAMETER SkipBuild         Skip sam build/deploy (only seed + upload).
#>
param(
    [string]$BudgetEmail = "",
    [string]$DemoArtisanPhone = "+919876543210",
    [string]$EnhancerImageUri = "",
    [string]$BedrockModelId = "",
    [string]$StackName = "artisan-vbm",
    [string]$Region = "ap-south-1",
    [string]$FlutterExe = "C:\src\flutter\bin\flutter.bat",
    [switch]$SkipApk,
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
# Pick up tools installed after this terminal was opened (winget installs of aws / sam)
$env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User") + ";" + $env:Path
# Prefer a per-user Python 3.13 (uv) over broken system shims, so `sam build` finds a working python3.13
$uvBin = Join-Path $env:USERPROFILE ".local\bin"
if (Test-Path (Join-Path $uvBin "python3.13.exe")) { $env:Path = "$uvBin;$env:Path" }
$Root = Split-Path -Parent $PSScriptRoot          # ...\artisan-vbm
$Work = Join-Path $env:TEMP "artisan-deploy"
New-Item -ItemType Directory -Force -Path $Work | Out-Null

function Write-Utf8NoBom([string]$Path, [string]$Content) {
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Assert-Tool([string]$Name, [string]$Hint) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "'$Name' was not found on PATH. $Hint"
    }
}

function Invoke-Checked([scriptblock]$Block, [string]$What) {
    & $Block
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

Write-Host "=== SAHAJ -> AWS ($Region, stack '$StackName') ===" -ForegroundColor Cyan

# ---------------------------------------------------------------- 0. pre-flight
Assert-Tool "aws" "Install AWS CLI v2: winget install Amazon.AWSCLI"
Assert-Tool "uv"  "Install uv: winget install astral-sh.uv"
if (-not $SkipBuild) { Assert-Tool "sam" "Install AWS SAM CLI: winget install Amazon.SAM-CLI" }

try { $identity = aws sts get-caller-identity --output json | ConvertFrom-Json } catch { $identity = $null }
if ($LASTEXITCODE -ne 0 -or -not $identity.Account) {
    throw "AWS credentials are not configured. Run 'aws configure' first (see AWS_SETUP.md, step 2)."
}
Write-Host "[OK] AWS account $($identity.Account) as $($identity.Arn)"

# ---------------------------------------------------------------- 1. build + deploy
if (-not $SkipBuild) {
    Push-Location $Root
    try {
        Write-Host "`n[1/5] sam build ..." -ForegroundColor Cyan
        Invoke-Checked { sam build --template-file template.yaml } "sam build"

        $deployArgs = @("deploy", "--stack-name", $StackName, "--region", $Region, "--no-confirm-changeset",
            "--no-fail-on-empty-changeset", "--capabilities", "CAPABILITY_IAM", "--resolve-s3")
        # SAM CLI wants a repository for the (optional, condition-gated) rembg image function even when it is off.
        # Nothing is pushed unless build_rembg_image.ps1 is used; it pushes to this same repository.
        $deployArgs += @("--image-repositories", "ImageEnhancerRembgFunction=$($identity.Account).dkr.ecr.$Region.amazonaws.com/artisan-image-enhancer")
        $overrides = @()
        if ($EnhancerImageUri) { $overrides += "EnhancerImageUri=$EnhancerImageUri" }
        if ($BudgetEmail) { $overrides += "BudgetEmail=$BudgetEmail" }
        if ($BedrockModelId) { $overrides += "BedrockModelId=$BedrockModelId" }
        # Sarvam key: from the environment or the git-ignored .env file. Stored in SSM, never printed.
        $sarvamKey = $env:SARVAM_API_KEY
        $envFile = Join-Path $Root ".env"
        if (-not $sarvamKey -and (Test-Path $envFile)) {
            $line = Get-Content $envFile | Where-Object { $_ -match '^\s*SARVAM_API_KEY\s*=' } | Select-Object -First 1
            if ($line) { $sarvamKey = ($line -split '=', 2)[1].Trim() }
        }
        if ($sarvamKey) {
            # Stored encrypted in SSM Parameter Store; the API Lambda reads it at runtime. Never printed.
            aws ssm put-parameter --region $Region --name "/sahaj/sarvam-api-key" --type SecureString `
                --value $sarvamKey --overwrite | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Could not store the Sarvam key in SSM Parameter Store." }
            Write-Host "[OK] Sarvam speech-to-text key stored in SSM Parameter Store (/sahaj/sarvam-api-key)"
        }
        else { Write-Warning "No SARVAM_API_KEY - /transcribe will report 'not configured' and the app uses on-phone speech recognition." }
        $sarvamKey = $null
        if ($overrides.Count -gt 0) { $deployArgs += "--parameter-overrides"; $deployArgs += $overrides }
        Write-Host "`n[1/5] sam deploy (first run takes ~5-8 min; CloudFront is the slow part) ..." -ForegroundColor Cyan
        Invoke-Checked { & sam @deployArgs } "sam deploy"
    }
    finally { Pop-Location }
}

$outputsJson = aws cloudformation describe-stacks --stack-name $StackName --region $Region `
    --query "Stacks[0].Outputs" --output json
if ($LASTEXITCODE -ne 0) { throw "Stack '$StackName' not found in $Region. Run without -SkipBuild first." }
$out = @{}
foreach ($o in ($outputsJson | ConvertFrom-Json)) { $out[$o.OutputKey] = $o.OutputValue }
$ApiUrl = $out["ApiUrl"]; $Table = $out["CatalogTableName"]; $WebBucket = $out["WebBucketName"]
Write-Host "[OK] API: $ApiUrl"

# ---------------------------------------------------------------- 2. seed DynamoDB
Write-Host "`n[2/5] Seeding DynamoDB '$Table' ..." -ForegroundColor Cyan
# Pricing reference rows. The PKs match the app's craftCategory values
# (e.g. "Pottery & Terracotta" -> POTTERY_TERRACOTTA).
$pricing = @(
    @("HANDLOOM_TEXTILES",  "SILK",       "Handwoven silk saree / stole",        1400, 6500, 35),
    @("HANDLOOM_TEXTILES",  "COTTON",     "Handloom cotton stole / fabric",       450, 1800, 30),
    @("POTTERY_TERRACOTTA", "TERRACOTTA", "Terracotta pot / decor / cookware",    250,  950, 40),
    @("WOODCRAFT",          "HARDWOOD",   "Carved wooden decor / utility",        600, 2800, 38),
    @("BAMBOO_CANE",        "BAMBOO",     "Bamboo & cane basket / furniture",     200, 1500, 40),
    @("JEWELRY_METALCRAFT", "BRASS",      "Brass / dhokra metal craft",           500, 3500, 35),
    @("PAINTINGS_FOLK_ART", "CANVAS",     "Madhubani / Warli / Pattachitra art",  800, 6000, 45)
)
$requests = @()
foreach ($p in $pricing) {
    $requests += @{ PutRequest = @{ Item = @{
        PK = @{ S = "CATEGORY#$($p[0])" }; SK = @{ S = "TIER#$($p[1])" }
        craftLabel = @{ S = $p[2] }; baseMinPrice = @{ N = "$($p[3])" }
        baseMaxPrice = @{ N = "$($p[4])" }; typicalMarginPct = @{ N = "$($p[5])" }
    } } }
}
$batchFile = Join-Path $Work "pricing-batch.json"
Write-Utf8NoBom $batchFile (@{ $Table = $requests } | ConvertTo-Json -Depth 8)
Invoke-Checked { aws dynamodb batch-write-item --region $Region --request-items "file://$batchFile" | Out-Null } "pricing seed"
Write-Host "[OK] $($pricing.Count) pricing reference rows"

$nowIso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
$orders = @(
    @("ORD-ONDC-1042", "FabIndia / ONDC B2B Cluster Buyer (Delhi)", "Handwoven Maroon Banarasi Katan Silk Stole", 15, 32250, "Connaught Place, New Delhi - 110001"),
    @("ORD-GEM-2089", "State Emporium Bulk Procurement (Lucknow)", "Hand-Thrown Terracotta Water Kulhad & Jug Set", 40, 24800, "Hazratganj, Lucknow - 226001")
)
$orderFile = Join-Path $Work "order.json"
foreach ($o in $orders) {
    $item = @{
        PK = @{ S = "ARTISAN#$DemoArtisanPhone" }; SK = @{ S = "ORDER#$($o[0])" }
        orderId = @{ S = $o[0] }; buyerName = @{ S = $o[1] }; productTitle = @{ S = $o[2] }
        quantity = @{ N = "$($o[3])" }; totalAmountInr = @{ N = "$($o[4])" }
        status = @{ S = "READY_FOR_PICKUP" }; destination = @{ S = $o[5] }
        carrier = @{ S = "India Post (Speed Post)" }; trackingNumber = @{ S = "" }; updatedAt = @{ S = $nowIso }
    }
    Write-Utf8NoBom $orderFile ($item | ConvertTo-Json -Depth 6)
    # attribute_not_exists: never reset an order that was already dispatched
    $ErrorActionPreference = "Continue"   # a failed condition writes to stderr; that is expected here
    aws dynamodb put-item --region $Region --table-name $Table --item "file://$orderFile" `
        --condition-expression "attribute_not_exists(PK)" 2>&1 | Out-Null
    $putExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    if ($putExit -eq 0) { Write-Host "[OK] demo order $($o[0])" } else { Write-Host "[OK] demo order $($o[0]) already exists" }
}

# ---------------------------------------------------------------- 3. APK pointing at AWS
$apk = Join-Path $Root "mobile\build\app\outputs\flutter-apk\app-release.apk"
# Grows with every build, so installed apps can tell an update is available (app/version.json).
$BuildNumber = [int](((Get-Date).ToUniversalTime() - [datetime]"2025-01-01").TotalMinutes)
if (-not $SkipApk) {
    if (-not (Test-Path (Join-Path $Root "mobile\android\key.properties"))) {
        Write-Warning "No release signing key: this APK is signed with the DEBUG key. Run infra\create_keystore.ps1 once before giving the app to real artisans (see AWS_SETUP.md)."
    }
    Write-Host "`n[3/5] Building release APK with API_BASE_URL=$ApiUrl ..." -ForegroundColor Cyan
    if (-not (Test-Path $FlutterExe)) { throw "Flutter not found at $FlutterExe (use -FlutterExe or -SkipApk)." }
    Push-Location (Join-Path $Root "mobile")
    try {
        Invoke-Checked { & $FlutterExe build apk --release --target-platform android-arm,android-arm64 "--build-number=$BuildNumber" "--dart-define=BUILD_NUMBER=$BuildNumber" "--dart-define=API_BASE_URL=$ApiUrl" "--dart-define=STOREFRONT_URL=$($out['StorefrontUrl'])" } "flutter build apk"
    }
    finally { Pop-Location }
}

# ---------------------------------------------------------------- 4. storefront + QR page
Write-Host "`n[4/5] Publishing storefront, APK and QR page to CloudFront ..." -ForegroundColor Cyan
$configFile = Join-Path $Work "config.js"
Write-Utf8NoBom $configFile "window.ARTISAN_API_BASE = `"$ApiUrl`";`n"
$installFile = Join-Path $Work "install.html"
Invoke-Checked {
    uv run --quiet --python 3.12 --with qrcode python (Join-Path $PSScriptRoot "make_install_page.py") `
        --apk-url $out["ApkUrl"] --api-url $ApiUrl --storefront-url $out["StorefrontUrl"] --out $installFile
} "QR page"

Invoke-Checked { aws s3 cp (Join-Path $Root "storefront\index.html") "s3://$WebBucket/index.html" --region $Region --content-type "text/html; charset=utf-8" --cache-control "max-age=60" | Out-Null } "upload index.html"
Invoke-Checked { aws s3 cp $configFile "s3://$WebBucket/config.js" --region $Region --content-type "application/javascript" --cache-control "max-age=60" | Out-Null } "upload config.js"
Invoke-Checked { aws s3 cp (Join-Path $Root "storefront\privacy.html") "s3://$WebBucket/privacy.html" --region $Region --content-type "text/html; charset=utf-8" --cache-control "max-age=300" | Out-Null } "upload privacy.html"
Invoke-Checked { aws s3 cp $installFile "s3://$WebBucket/install.html" --region $Region --content-type "text/html; charset=utf-8" --cache-control "max-age=60" | Out-Null } "upload install.html"
if (Test-Path $apk) {
    Invoke-Checked { aws s3 cp $apk "s3://$WebBucket/app/SAHAJ.apk" --region $Region --content-type "application/vnd.android.package-archive" --cache-control "max-age=300" | Out-Null } "upload APK"
    Write-Host "[OK] APK uploaded ($([math]::Round((Get-Item $apk).Length / 1MB)) MB)"
    if (-not $SkipApk) {
        # Tells installed apps that a newer build exists (they show an "Update" banner).
        $versionFile = Join-Path $Work "version.json"
        Write-Utf8NoBom $versionFile ("{`"buildNumber`": $BuildNumber, `"installUrl`": `"$($out['InstallPageUrl'])`"}")
        Invoke-Checked { aws s3 cp $versionFile "s3://$WebBucket/app/version.json" --region $Region --content-type "application/json" --cache-control "max-age=60" | Out-Null } "upload version.json"
        Write-Host "[OK] app/version.json -> build $BuildNumber"
    }
} else {
    Write-Warning "No APK at $apk - build it, then re-run with -SkipBuild."
}
aws cloudfront create-invalidation --distribution-id $out["WebDistributionId"] --paths "/*" | Out-Null

# ---------------------------------------------------------------- 5. admin portal -> AWS Amplify Hosting
Write-Host "`n[5/5] Deploying the admin portal to AWS Amplify Hosting ..." -ForegroundColor Cyan
$adminApp = $out["AdminPortalAppId"]
$stage = Join-Path $Work "admin-site"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Path $stage | Out-Null
Copy-Item (Join-Path $Root "admin\*") $stage
Write-Utf8NoBom (Join-Path $stage "config.js") ("window.SAHAJ_ADMIN = { apiBase: `"$ApiUrl`", region: `"$Region`", " +
    "userPoolClientId: `"$($out['AdminUserPoolClientId'])`" };`n")
$zip = Join-Path $Work "admin-site.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip
$deployment = aws amplify create-deployment --app-id $adminApp --branch-name main --region $Region --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw "amplify create-deployment failed." }
Invoke-Checked { curl.exe -s -f -X PUT -H "Content-Type: application/zip" --upload-file $zip $deployment.zipUploadUrl | Out-Null } "upload admin portal"
Invoke-Checked { aws amplify start-deployment --app-id $adminApp --branch-name main --job-id $deployment.jobId --region $Region | Out-Null } "amplify start-deployment"
$jobStatus = "PENDING"
for ($i = 0; $i -lt 60 -and $jobStatus -notin @("SUCCEED", "FAILED", "CANCELLED"); $i++) {
    Start-Sleep -Seconds 5
    $jobStatus = aws amplify get-job --app-id $adminApp --branch-name main --job-id $deployment.jobId --region $Region `
        --query "job.summary.status" --output text
}
if ($jobStatus -ne "SUCCEED") { throw "Admin portal deployment ended with status $jobStatus." }
Write-Host "[OK] Admin portal deployed (Amplify job $($deployment.jobId))"

Write-Host "`n=== DONE ===" -ForegroundColor Green
Write-Host "API (app server address) : $ApiUrl"
Write-Host "Health check             : $ApiUrl/health"
Write-Host "Buyer storefront         : $($out['StorefrontUrl'])"
Write-Host "QR install page          : $($out['InstallPageUrl'])   <- open on laptop, scan with phone"
Write-Host "Demo login phone         : $DemoArtisanPhone (demo orders are stored under this number)"
Write-Host "Admin portal (Amplify)   : $($out['AdminPortalUrl'])"
Write-Host "Invite an admin          : .\infra\create_admin.ps1 -Email <admin email>"
if ($BudgetEmail) { Write-Host "Budget alarm             : confirm the AWS email sent to $BudgetEmail" }
