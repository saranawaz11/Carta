$ErrorActionPreference = "Stop"

$publicIp = $env:CARTA_PUBLIC_IP
$statusParameter = $env:CARTA_STATUS_PARAMETER
$region = $env:CARTA_AWS_REGION
$statusCommand = "aws ssm get-parameter --name $statusParameter --region $region --query Parameter.Value --output text --cli-connect-timeout 5 --cli-read-timeout 5"

if ([string]::IsNullOrWhiteSpace($publicIp) -or
    [string]::IsNullOrWhiteSpace($statusParameter) -or
    [string]::IsNullOrWhiteSpace($region)) {
    throw "Readiness check is missing its non-secret deployment inputs."
}

$curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
if (-not $curl) {
    throw "curl.exe is required to check the HTTP and HTTPS health endpoints."
}

function Test-HealthEndpoint {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][bool]$SkipCertificateCheck
    )

    $arguments = @("--silent", "--show-error", "--fail", "--max-time", "3", "--output", "NUL")
    if ($SkipCertificateCheck) {
        $arguments += "--insecure"
    }
    $arguments += $Url
    $null = & $curl.Source @arguments 2>$null
    return $LASTEXITCODE -eq 0
}

function Get-DeploymentStatus {
    if (-not (Get-Command "aws" -ErrorAction SilentlyContinue)) {
        return $null
    }

    $json = & aws ssm get-parameter `
        --name $statusParameter `
        --region $region `
        --query "Parameter.Value" `
        --output text `
        --cli-connect-timeout 5 `
        --cli-read-timeout 5 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($json -join ""))) {
        return $null
    }

    try {
        return ($json -join "" | ConvertFrom-Json)
    }
    catch {
        return $null
    }
}

$httpUrl = "http://${publicIp}/health"
$httpsUrl = "https://${publicIp}/health"
$deadline = [DateTime]::UtcNow.AddMinutes(15)
$healthy = $false

while ([DateTime]::UtcNow.AddSeconds(8) -lt $deadline) {
    $httpHealthy = Test-HealthEndpoint -Url $httpUrl -SkipCertificateCheck $false
    $httpsHealthy = Test-HealthEndpoint -Url $httpsUrl -SkipCertificateCheck $true

    if ($httpHealthy -and $httpsHealthy) {
        $status = Get-DeploymentStatus
        if ($null -eq $status) {
            throw "Health checks passed, but the non-secret SSM status could not be read. Check AWS CLI credentials and run: $statusCommand"
        }
        if ($status.state -eq "ready" -and
            $status.commit -match "^[0-9a-fA-F]{40,64}$") {
            $healthy = $true
            break
        }
    }

    $remainingSeconds = [Math]::Floor(($deadline - [DateTime]::UtcNow).TotalSeconds)
    if ($remainingSeconds -gt 8) {
        Start-Sleep -Seconds ([Math]::Min(10, $remainingSeconds - 8))
    }
}

if ($healthy) {
    Write-Output "public_ip: $publicIp"
    Write-Output "app_url: https://$publicIp"
    Write-Output "authentication: unverified"
    Write-Output "resolved_commit: $($status.commit)"
    exit 0
}

$status = Get-DeploymentStatus
if ($null -ne $status) {
    $stage = if ([string]::IsNullOrWhiteSpace($status.stage)) { "unknown" } else { $status.stage }
    $state = if ([string]::IsNullOrWhiteSpace($status.state)) { "unknown" } else { $status.state }
    Write-Error "Carta readiness timed out after 15 minutes. Last bootstrap state: $state; failing stage: $stage. Verify the existing network and database prerequisites, then re-apply or run terraform destroy after reviewing the plan."
}
else {
    Write-Error "Carta readiness timed out after 15 minutes. The bootstrap status could not be read. Look up the non-secret status parameter '$statusParameter' with: $statusCommand. Verify prerequisites, then re-apply or run terraform destroy after reviewing the plan."
}
exit 1
