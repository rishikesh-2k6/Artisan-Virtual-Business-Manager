<#
.SYNOPSIS
  Invite an administrator to the SAHAJ admin portal (Amazon Cognito).

.DESCRIPTION
  Creates the user in the stack's admin user pool and adds it to the "admins" group.
  Cognito emails a temporary password to that address; the admin sets their own password
  at first sign-in on the portal. No password passes through this script.

  .\infra\create_admin.ps1 -Email admin@example.com
#>
param(
    [Parameter(Mandatory = $true)][string]$Email,
    [string]$StackName = "artisan-vbm",
    [string]$Region = "ap-south-1"
)
$ErrorActionPreference = "Stop"
$env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User") + ";" + $env:Path

$pool = aws cloudformation describe-stacks --stack-name $StackName --region $Region `
    --query "Stacks[0].Outputs[?OutputKey=='AdminUserPoolId'].OutputValue" --output text
$portal = aws cloudformation describe-stacks --stack-name $StackName --region $Region `
    --query "Stacks[0].Outputs[?OutputKey=='AdminPortalUrl'].OutputValue" --output text
if (-not $pool -or $pool -eq "None") { throw "Admin user pool not found. Run infra\deploy.ps1 first." }

aws cognito-idp admin-create-user --region $Region --user-pool-id $pool --username $Email `
    --user-attributes Name=email,Value=$Email Name=email_verified,Value=true --desired-delivery-mediums EMAIL | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Could not create the admin user (it may already exist)." }
aws cognito-idp admin-add-user-to-group --region $Region --user-pool-id $pool --username $Email --group-name admins
if ($LASTEXITCODE -ne 0) { throw "Could not add the user to the admins group." }

Write-Host "[OK] Invited $Email. Cognito has emailed a temporary password." -ForegroundColor Green
Write-Host "     Sign in at $portal and choose a new password."
