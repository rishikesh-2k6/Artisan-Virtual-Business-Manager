<#
.SYNOPSIS
    Stage 1 AWS Foundation & Cost Guardrails setup for SAHAJ.
.DESCRIPTION
    Provisions serverless, $200-credit-safe resources in ap-south-1 (Mumbai):
      - Single S3 bucket (artisan-media-<suffix>) with CORS and raw/, studio/, audio/ prefixes
      - Single DynamoDB table (ArtisanCatalog) in PAY_PER_REQUEST (On-Demand) mode
      - Seeded Pricing Reference rows (CATEGORY#<craft> / TIER#<material>)
      - Two demo B2B orders (ARTISAN#<phone> / ORDER#<id>) for the app's Orders screen
      - Optional AWS Budgets monthly cost alert ($10 / $25 / $50 thresholds)
.EXAMPLE
    .\setup_stage1.ps1 -AlertEmail "you@example.com"
.EXAMPLE
    .\setup_stage1.ps1 -BucketSuffix "myteam01" -AlertEmail "you@example.com"
#>

[CmdletBinding()]
param(
    [string]$Region = "ap-south-1",
    [string]$BucketSuffix = "",
    [string]$TableName = "ArtisanCatalog",
    [string]$AlertEmail = "",
    # Must match the 'x-artisan-phone' header the app sends (api_service.dart) / API default
    [string]$DemoArtisanPhone = "+919876543210"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param(
        [string]$Path,
        [string]$Content
    )
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

Write-Host "[INFO] Checking AWS CLI installation and credentials..."
$awsCmd = Get-Command aws -ErrorAction SilentlyContinue
if (-not $awsCmd) {
    Write-Error "[!] AWS CLI v2 is not installed or not in PATH. Install it from https://awscli.amazonaws.com/AWSCLIV2.msi and run 'aws configure'."
}

$identityJson = aws sts get-caller-identity --output json 2>$null
if ($LASTEXITCODE -ne 0 -or (-not $identityJson)) {
    Write-Error "[!] AWS credentials are not configured or invalid. Run 'aws configure' with region '$Region' first."
}

$identity = $identityJson | ConvertFrom-Json
$AccountId = $identity.Account
$CallerArn = $identity.Arn
Write-Host "[OK] Authenticated as: $CallerArn (Account: $AccountId)"
Write-Host "[INFO] Target Region: $Region"

if (-not $BucketSuffix) {
    $BucketSuffix = $AccountId
}
$BucketName = ("artisan-media-" + $BucketSuffix).ToLowerInvariant()
Write-Host "[INFO] S3 Bucket Name: $BucketName"

# ---------------------------------------------------------------------------
# 1. Create Single S3 Bucket + Security + CORS + Prefixes
# ---------------------------------------------------------------------------
Write-Host "`n[INFO] Step 1/4: Configuring S3 bucket '$BucketName'..."
$headResult = aws s3api head-bucket --bucket $BucketName --region $Region 2>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "[OK] S3 bucket '$BucketName' already exists and is accessible."
} else {
    if ($Region -eq "us-east-1") {
        aws s3api create-bucket --bucket $BucketName --region $Region | Out-Null
    } else {
        aws s3api create-bucket `
            --bucket $BucketName `
            --region $Region `
            --create-bucket-configuration "LocationConstraint=$Region" | Out-Null
    }
    Write-Host "[OK] Created S3 bucket '$BucketName' in $Region."
}

# Block public access (artifacts are served via pre-signed URLs or CloudFront OAC)
aws s3api put-public-access-block `
    --bucket $BucketName `
    --region $Region `
    --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true" | Out-Null

# Enable SSE-S3 encryption
$encTemp = Join-Path $env:TEMP "artisan-s3-enc.json"
$encJson = @{
    Rules = @(
        @{
            ApplyServerSideEncryptionByDefault = @{
                SSEAlgorithm = "AES256"
            }
        }
    )
} | ConvertTo-Json -Depth 6
Write-Utf8NoBom -Path $encTemp -Content $encJson
aws s3api put-bucket-encryption --bucket $BucketName --region $Region --server-side-encryption-configuration "file://$encTemp" | Out-Null
Remove-Item $encTemp -ErrorAction SilentlyContinue

# Configure CORS for mobile pre-signed PUT uploads and storefront GETs
$corsTemp = Join-Path $env:TEMP "artisan-s3-cors.json"
$corsJson = @{
    CORSRules = @(
        @{
            AllowedHeaders = @("*")
            AllowedMethods = @("GET", "PUT", "POST", "HEAD")
            AllowedOrigins = @("*")
            ExposeHeaders  = @("ETag")
            MaxAgeSeconds  = 3600
        }
    )
} | ConvertTo-Json -Depth 6
Write-Utf8NoBom -Path $corsTemp -Content $corsJson
aws s3api put-bucket-cors --bucket $BucketName --region $Region --cors-configuration "file://$corsTemp" | Out-Null
Remove-Item $corsTemp -ErrorAction SilentlyContinue
Write-Host "[OK] Enabled public-access block, AES256 encryption, and mobile upload CORS on '$BucketName'."

# Create logical folder prefixes
foreach ($prefix in @("raw/", "studio/", "audio/")) {
    aws s3api put-object --bucket $BucketName --key $prefix --region $Region | Out-Null
}
Write-Host "[OK] Created S3 prefixes: raw/, studio/, audio/"

# ---------------------------------------------------------------------------
# 2. Create Single-Table DynamoDB (ArtisanCatalog) in On-Demand Mode
# ---------------------------------------------------------------------------
Write-Host "`n[INFO] Step 2/4: Configuring DynamoDB table '$TableName'..."
$existingTable = aws dynamodb describe-table --table-name $TableName --region $Region 2>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "[OK] DynamoDB table '$TableName' already exists."
} else {
    aws dynamodb create-table `
        --table-name $TableName `
        --region $Region `
        --attribute-definitions "AttributeName=PK,AttributeType=S" "AttributeName=SK,AttributeType=S" `
        --key-schema "AttributeName=PK,KeyType=HASH" "AttributeName=SK,KeyType=RANGE" `
        --billing-mode PAY_PER_REQUEST | Out-Null
    Write-Host "[...] Waiting for DynamoDB table '$TableName' to become ACTIVE..."
    aws dynamodb wait table-exists --table-name $TableName --region $Region
    Write-Host "[OK] Created DynamoDB table '$TableName' (PAY_PER_REQUEST / On-Demand)."
}

# ---------------------------------------------------------------------------
# 3. Seed Pricing Reference Rows for Dynamic Pricing Assistant
# ---------------------------------------------------------------------------
Write-Host "`n[INFO] Step 3/4: Seeding reference pricing items in '$TableName'..."
$seedItems = @(
    @{
        PK = @{ S = "CATEGORY#HANDLOOM_STOLE" }
        SK = @{ S = "TIER#BANARASI_SILK" }
        craftLabel = @{ S = "Banarasi Silk Stole / Dupatta" }
        baseMinPrice = @{ N = "1400" }
        baseMaxPrice = @{ N = "3200" }
        typicalMarginPct = @{ N = "35" }
    },
    @{
        PK = @{ S = "CATEGORY#HANDLOOM_STOLE" }
        SK = @{ S = "TIER#COTTON_IKAT" }
        craftLabel = @{ S = "Handwoven Cotton Ikat Stole" }
        baseMinPrice = @{ N = "650" }
        baseMaxPrice = @{ N = "1500" }
        typicalMarginPct = @{ N = "30" }
    },
    @{
        PK = @{ S = "CATEGORY#POTTERY" }
        SK = @{ S = "TIER#TERRACOTTA" }
        craftLabel = @{ S = "Handcrafted Terracotta Decor / Cookware" }
        baseMinPrice = @{ N = "300" }
        baseMaxPrice = @{ N = "950" }
        typicalMarginPct = @{ N = "40" }
    },
    @{
        PK = @{ S = "CATEGORY#WOODCRAFT" }
        SK = @{ S = "TIER#ROSEWOOD" }
        craftLabel = @{ S = "Carved Rosewood Handicraft" }
        baseMinPrice = @{ N = "900" }
        baseMaxPrice = @{ N = "2800" }
        typicalMarginPct = @{ N = "38" }
    }
)

$itemTemp = Join-Path $env:TEMP "artisan-ddb-item.json"
foreach ($item in $seedItems) {
    $itemJson = $item | ConvertTo-Json -Depth 6
    Write-Utf8NoBom -Path $itemTemp -Content $itemJson
    aws dynamodb put-item --table-name $TableName --region $Region --item "file://$itemTemp" | Out-Null
}
Write-Host "[OK] Seeded $($seedItems.Count) Pricing Reference items in '$TableName'."

# Demo B2B / ONDC orders for the app's Orders screen (GET /orders).
# Written only when missing, so re-running this script never resets a dispatched order.
$nowIso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
$artisanPk = "ARTISAN#$DemoArtisanPhone"
$demoOrders = @(
    @{
        PK = @{ S = $artisanPk }
        SK = @{ S = "ORDER#ORD-ONDC-1042" }
        orderId = @{ S = "ORD-ONDC-1042" }
        buyerName = @{ S = "FabIndia / ONDC B2B Cluster Buyer (Delhi)" }
        productTitle = @{ S = "Handwoven Maroon Banarasi Katan Silk Stole" }
        quantity = @{ N = "15" }
        totalAmountInr = @{ N = "32250" }
        status = @{ S = "READY_FOR_PICKUP" }
        destination = @{ S = "Connaught Place, New Delhi - 110001" }
        carrier = @{ S = "India Post (Dak Ghar Niryat Kendra)" }
        trackingNumber = @{ S = "" }
        updatedAt = @{ S = $nowIso }
    },
    @{
        PK = @{ S = $artisanPk }
        SK = @{ S = "ORDER#ORD-GEM-2089" }
        orderId = @{ S = "ORD-GEM-2089" }
        buyerName = @{ S = "State Emporium Bulk Procurement (Lucknow)" }
        productTitle = @{ S = "Hand-Thrown Terracotta Water Kulhad & Jug Set" }
        quantity = @{ N = "40" }
        totalAmountInr = @{ N = "24800" }
        status = @{ S = "READY_FOR_PICKUP" }
        destination = @{ S = "Hazratganj, Lucknow - 226001" }
        carrier = @{ S = "India Post (Speed Post Business Parcel)" }
        trackingNumber = @{ S = "" }
        updatedAt = @{ S = $nowIso }
    }
)

$keyTemp = Join-Path $env:TEMP "artisan-ddb-key.json"
$seededOrders = 0
foreach ($order in $demoOrders) {
    $keyJson = @{ PK = $order.PK; SK = $order.SK } | ConvertTo-Json -Depth 4
    Write-Utf8NoBom -Path $keyTemp -Content $keyJson
    $existing = aws dynamodb get-item --table-name $TableName --region $Region --key "file://$keyTemp" --output json
    if ($existing -and ($existing | Out-String).Contains('"Item"')) {
        Write-Host "[OK] Demo order $($order.orderId.S) already exists; left unchanged."
        continue
    }
    $itemJson = $order | ConvertTo-Json -Depth 6
    Write-Utf8NoBom -Path $itemTemp -Content $itemJson
    aws dynamodb put-item --table-name $TableName --region $Region --item "file://$itemTemp" | Out-Null
    $seededOrders++
}
Remove-Item $itemTemp -ErrorAction SilentlyContinue
Remove-Item $keyTemp -ErrorAction SilentlyContinue
Write-Host "[OK] Seeded $seededOrders demo order(s) for artisan $DemoArtisanPhone in '$TableName'."

# ---------------------------------------------------------------------------
# 4. AWS Budgets Cost Guardrail ($10 / $25 / $50 thresholds)
# ---------------------------------------------------------------------------
Write-Host "`n[INFO] Step 4/4: Configuring AWS Budgets cost guardrail..."
if ($AlertEmail) {
    $budgetName = "ArtisanVBM-Monthly-Guardrail"
    $budgetTemp = Join-Path $env:TEMP "artisan-budget.json"
    $notifTemp = Join-Path $env:TEMP "artisan-budget-notif.json"

    $budgetObj = @{
        BudgetName  = $budgetName
        BudgetLimit = @{
            Amount = "50"
            Unit   = "USD"
        }
        TimeUnit    = "MONTHLY"
        BudgetType  = "COST"
    } | ConvertTo-Json -Depth 6

    $notifObj = @(
        @{
            Notification = @{
                NotificationType = "ACTUAL"
                ComparisonOperator = "GREATER_THAN"
                Threshold = 20
                ThresholdType = "PERCENTAGE"
            }
            Subscribers = @(
                @{
                    SubscriptionType = "EMAIL"
                    Address = $AlertEmail
                }
            )
        },
        @{
            Notification = @{
                NotificationType = "ACTUAL"
                ComparisonOperator = "GREATER_THAN"
                Threshold = 50
                ThresholdType = "PERCENTAGE"
            }
            Subscribers = @(
                @{
                    SubscriptionType = "EMAIL"
                    Address = $AlertEmail
                }
            )
        },
        @{
            Notification = @{
                NotificationType = "ACTUAL"
                ComparisonOperator = "GREATER_THAN"
                Threshold = 100
                ThresholdType = "PERCENTAGE"
            }
            Subscribers = @(
                @{
                    SubscriptionType = "EMAIL"
                    Address = $AlertEmail
                }
            )
        }
    ) | ConvertTo-Json -Depth 8

    Write-Utf8NoBom -Path $budgetTemp -Content $budgetObj
    Write-Utf8NoBom -Path $notifTemp -Content $notifObj

    $existingBudget = aws budgets describe-budget --account-id $AccountId --budget-name $budgetName 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK] Budget '$budgetName' already exists in account $AccountId."
    } else {
        aws budgets create-budget `
            --account-id $AccountId `
            --budget "file://$budgetTemp" `
            --notifications-with-subscribers "file://$notifTemp" | Out-Null
        Write-Host "[OK] Created monthly budget '$budgetName' ($50 cap, alerts at $10 / $25 / $50 -> $AlertEmail)."
    }

    Remove-Item $budgetTemp -ErrorAction SilentlyContinue
    Remove-Item $notifTemp -ErrorAction SilentlyContinue
} else {
    Write-Host "[WARN] -AlertEmail not provided. Skipping automated AWS Budgets creation."
    Write-Host "       Re-run with: .\setup_stage1.ps1 -AlertEmail `"you@example.com`""
    Write-Host "       Or create a Zero-Spend / $10-$25-$50 monthly budget in AWS Console -> Billing -> Budgets."
}

# ---------------------------------------------------------------------------
# Summary & Manual Console Checks
# ---------------------------------------------------------------------------
Write-Host "`n==================== STAGE 1 COMPLETE ===================="
Write-Host "Region:         $Region"
Write-Host "S3 Bucket:      $BucketName"
Write-Host "DynamoDB Table: $TableName"
Write-Host ""
Write-Host "[i] Next Console Checks before running Stage 2 against AWS:"
Write-Host "    1. Amazon Bedrock ($Region): Open Bedrock -> Model access -> ensure 'Amazon Nova Lite' (amazon.nova-lite-v1:0) is enabled."
Write-Host "    2. Set environment variables for Stage 2 local/AWS testing:"
Write-Host "       `$env:AWS_REGION = `"$Region`""
Write-Host "       `$env:MEDIA_BUCKET = `"$BucketName`""
Write-Host "       `$env:TABLE_NAME = `"$TableName`""
Write-Host "=========================================================="
