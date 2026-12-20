<#
.SYNOPSIS
  OPTIONAL upgrade: build the rembg (AI background removal) image enhancer as a container
  image, push it to Amazon ECR, and redeploy the stack to use it.

.DESCRIPTION
  Needs Docker Desktop running. Without this, the stack uses the Pillow zip enhancer
  (lighting fix + white studio canvas, but no background cut-out).

  .\artisan-vbm\infra\build_rembg_image.ps1 -BudgetEmail you@example.com
#>
param(
    [string]$Region = "ap-south-1",
    [string]$RepoName = "artisan-image-enhancer",
    [string]$BudgetEmail = "",
    [string]$StackName = "artisan-vbm"
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw "Docker Desktop is required for this optional step." }
$account = (aws sts get-caller-identity --query Account --output text).Trim()
$registry = "$account.dkr.ecr.$Region.amazonaws.com"
$tag = (Get-Date).ToString("yyyyMMddHHmm")
$imageUri = "$registry/${RepoName}:$tag"

$ErrorActionPreference = "Continue"
aws ecr describe-repositories --repository-names $RepoName --region $Region 2>&1 | Out-Null
$exists = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = "Stop"
if (-not $exists) {
    aws ecr create-repository --repository-name $RepoName --region $Region --image-scanning-configuration scanOnPush=true | Out-Null
    Write-Host "[OK] Created ECR repository $RepoName"
}

aws ecr get-login-password --region $Region | docker login --username AWS --password-stdin $registry
if ($LASTEXITCODE -ne 0) { throw "docker login to ECR failed" }

# Lambda needs a single-arch linux/amd64 image manifest (no OCI index / attestations)
docker build --platform linux/amd64 --provenance=false -t $imageUri (Join-Path $Root "backend\image_enhancer")
if ($LASTEXITCODE -ne 0) { throw "docker build failed" }
docker push $imageUri
if ($LASTEXITCODE -ne 0) { throw "docker push failed" }
Write-Host "[OK] Pushed $imageUri"

& (Join-Path $PSScriptRoot "deploy.ps1") -EnhancerImageUri $imageUri -BudgetEmail $BudgetEmail -StackName $StackName -Region $Region -SkipApk
