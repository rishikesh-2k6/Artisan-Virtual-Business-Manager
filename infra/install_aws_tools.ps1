# Installs the tools deploy.ps1 needs: AWS CLI v2, AWS SAM CLI, Python 3.13.
# winget shows the licence / source agreements and Windows may show an admin (UAC) prompt.
$ErrorActionPreference = "Continue"
$tools = @(
    @{ Id = "Amazon.AWSCLI";      Name = "AWS CLI v2" },
    @{ Id = "Amazon.SAM-CLI";     Name = "AWS SAM CLI" },
    @{ Id = "Python.Python.3.13"; Name = "Python 3.13" }
)
foreach ($t in $tools) {
    Write-Host "`n=== Installing $($t.Name) ($($t.Id)) ===" -ForegroundColor Cyan
    winget install --id $t.Id --exact
}
# Make the new tools usable in this same window
$env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
Write-Host "`n=== Installed versions ===" -ForegroundColor Cyan
aws --version
sam --version
py -3.13 --version
Write-Host "`nNext: run 'aws configure' in this window (access key, secret, region ap-south-1, output json)." -ForegroundColor Green
