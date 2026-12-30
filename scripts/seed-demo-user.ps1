<#
.SYNOPSIS
    Creates or resets the public demo Cognito user and seeds realistic DynamoDB data.

.DESCRIPTION
    1. Reads the live Cognito User Pool ID from Terraform outputs under infra/app/ (unless -UserPoolId is passed).
    2. Creates the demo Cognito user (if missing), verifies its email, and sets a permanent password (when provided).
    3. Deletes ONLY the demo user's existing projects, milestones, and tasks in DynamoDB.
    4. Seeds 2 realistic projects, 4 milestones with target due dates, and 8 tasks across statuses/priorities.

    No passwords are stored in this script. Pass -Password or set $env:DEMO_USER_PASSWORD when creating the user
    or rotating the password. When resetting data for an already-confirmed demo user, -Password may be omitted.

.EXAMPLE
    .\scripts\seed-demo-user.ps1 -Password "YourStrongDemoPassword1!"

.EXAMPLE
    # Reset only the demo user's DynamoDB data without changing the password
    .\scripts\seed-demo-user.ps1
#>

[CmdletBinding()]
param(
    [string]$Email = "demo@taskmanager.mohamedayoubeleuch.com",
    [string]$Password = $env:DEMO_USER_PASSWORD,
    [string]$Region = "us-east-1",
    [string]$UserPoolId = "",
    [string]$ProjectsTable = "aws-task-manager-projects",
    [string]$MilestonesTable = "aws-task-manager-milestones",
    [string]$TasksTable = "aws-task-manager-tasks"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Invoke-AwsJson {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $output = & aws @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "AWS CLI failed (exit $LASTEXITCODE): $($output -join "`n")"
    }
    $text = ($output | Out-String).Trim()
    if (-not $text) {
        return $null
    }
    return $text | ConvertFrom-Json
}

function Invoke-AwsWithJsonFile {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$PrefixArgs,
        [Parameter(Mandatory = $true)]
        [string]$FlagName,
        [Parameter(Mandatory = $true)]
        [object]$Payload,
        [string[]]$SuffixArgs = @()
    )

    $tempFile = [System.IO.Path]::GetTempFileName()
    try {
        $json = $Payload | ConvertTo-Json -Depth 10 -Compress
        [System.IO.File]::WriteAllText($tempFile, $json, $utf8NoBom)
        $allArgs = @()
        $allArgs += $PrefixArgs
        $allArgs += $FlagName
        $allArgs += "file://$tempFile"
        if ($SuffixArgs.Count -gt 0) {
            $allArgs += $SuffixArgs
        }
        return Invoke-AwsJson -Arguments $allArgs
    }
    finally {
        if (Test-Path $tempFile) {
            Remove-Item -LiteralPath $tempFile -Force
        }
    }
}

function Get-TerraformOutputRaw {
    param([string]$Name)
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $infraDir = Join-Path $repoRoot "infra\app"
    $val = & terraform "-chdir=$infraDir" output -raw $Name 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read Terraform output '$Name': $($val -join "`n")"
    }
    return ($val | Out-String).Trim()
}

Write-Host "Checking AWS CLI authentication..."
$caller = Invoke-AwsJson -Arguments @("sts", "get-caller-identity")
Write-Host "Authenticated as: $($caller.Arn)"

if (-not $UserPoolId) {
    Write-Host "Reading cognito_user_pool_id from Terraform outputs..."
    $UserPoolId = Get-TerraformOutputRaw -Name "cognito_user_pool_id"
}

$websiteUrl = "https://taskmanager.mohamedayoubeleuch.com"
try {
    $websiteUrl = Get-TerraformOutputRaw -Name "website_url"
}
catch {
    # Fallback to default URL if terraform output is unavailable
}

Write-Host "Using User Pool: $UserPoolId (region: $Region)"

# 1. Ensure Cognito user exists and is confirmed
$existingUser = $null
$prevErrPref = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$getUserOut = & aws cognito-idp admin-get-user --region $Region --user-pool-id $UserPoolId --username $Email 2>&1
$getUserExit = $LASTEXITCODE
$ErrorActionPreference = $prevErrPref

if ($getUserExit -eq 0) {
    $existingUser = ($getUserOut | Out-String) | ConvertFrom-Json
    Write-Host "Found existing Cognito user '$Email' (status: $($existingUser.UserStatus))."
    & aws cognito-idp admin-update-user-attributes `
        --region $Region `
        --user-pool-id $UserPoolId `
        --username $Email `
        --user-attributes "Name=email,Value=$Email" "Name=email_verified,Value=true" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to update email_verified attribute for '$Email'."
    }
}
else {
    if (-not $Password) {
        throw "User '$Email' does not exist yet. Provide -Password or set DEMO_USER_PASSWORD to create it."
    }
    Write-Host "Creating Cognito user '$Email'..."
    & aws cognito-idp admin-create-user `
        --region $Region `
        --user-pool-id $UserPoolId `
        --username $Email `
        --user-attributes "Name=email,Value=$Email" "Name=email_verified,Value=true" `
        --message-action SUPPRESS | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create Cognito user '$Email'."
    }
}

if ($Password) {
    Write-Host "Setting permanent password for '$Email'..."
    & aws cognito-idp admin-set-user-password `
        --region $Region `
        --user-pool-id $UserPoolId `
        --username $Email `
        --password $Password `
        --permanent | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to set permanent password for '$Email'."
    }
}

$userInfo = Invoke-AwsJson -Arguments @(
    "cognito-idp", "admin-get-user",
    "--region", $Region,
    "--user-pool-id", $UserPoolId,
    "--username", $Email
)

if ($userInfo.UserStatus -ne "CONFIRMED") {
    throw "Cognito user '$Email' is in status '$($userInfo.UserStatus)', expected CONFIRMED. Re-run with -Password to set a permanent password."
}

$subAttr = $userInfo.UserAttributes | Where-Object { $_.Name -eq "sub" } | Select-Object -First 1
if (-not $subAttr -or -not $subAttr.Value) {
    throw "Could not resolve Cognito 'sub' attribute for '$Email'."
}
$demoUserId = $subAttr.Value
Write-Host "Demo user confirmed. sub = $demoUserId"

# 2. Clean existing DynamoDB records belonging ONLY to this demo user
Write-Host "Cleaning existing DynamoDB data for demo user ($demoUserId)..."

$deletedProjects = 0
$deletedMilestones = 0
$deletedTasks = 0

$projQuery = Invoke-AwsWithJsonFile `
    -PrefixArgs @("dynamodb", "query", "--region", $Region, "--table-name", $ProjectsTable, "--key-condition-expression", "userId = :u") `
    -FlagName "--expression-attribute-values" `
    -Payload @{ ":u" = @{ S = $demoUserId } }

$existingProjects = @()
if ($projQuery -and $projQuery.Items) {
    $existingProjects = @($projQuery.Items)
}

foreach ($proj in $existingProjects) {
    $existingProjectId = $proj.projectId.S

    $msQuery = Invoke-AwsWithJsonFile `
        -PrefixArgs @("dynamodb", "query", "--region", $Region, "--table-name", $MilestonesTable, "--key-condition-expression", "projectId = :p") `
        -FlagName "--expression-attribute-values" `
        -Payload @{ ":p" = @{ S = $existingProjectId } }

    $existingMilestones = @()
    if ($msQuery -and $msQuery.Items) {
        $existingMilestones = @($msQuery.Items)
    }

    foreach ($ms in $existingMilestones) {
        $existingMilestoneId = $ms.milestoneId.S
        $mkey = "$existingProjectId#$existingMilestoneId"

        $taskQuery = Invoke-AwsWithJsonFile `
            -PrefixArgs @("dynamodb", "query", "--region", $Region, "--table-name", $TasksTable, "--key-condition-expression", "milestoneKey = :mk") `
            -FlagName "--expression-attribute-values" `
            -Payload @{ ":mk" = @{ S = $mkey } }

        $existingTasks = @()
        if ($taskQuery -and $taskQuery.Items) {
            $existingTasks = @($taskQuery.Items)
        }

        foreach ($t in $existingTasks) {
            $existingTaskId = $t.taskId.S
            Invoke-AwsWithJsonFile `
                -PrefixArgs @("dynamodb", "delete-item", "--region", $Region, "--table-name", $TasksTable) `
                -FlagName "--key" `
                -Payload @{
                    milestoneKey = @{ S = $mkey }
                    taskId       = @{ S = $existingTaskId }
                } | Out-Null
            $deletedTasks++
        }

        Invoke-AwsWithJsonFile `
            -PrefixArgs @("dynamodb", "delete-item", "--region", $Region, "--table-name", $MilestonesTable) `
            -FlagName "--key" `
            -Payload @{
                projectId   = @{ S = $existingProjectId }
                milestoneId = @{ S = $existingMilestoneId }
            } | Out-Null
        $deletedMilestones++
    }

    Invoke-AwsWithJsonFile `
        -PrefixArgs @("dynamodb", "delete-item", "--region", $Region, "--table-name", $ProjectsTable) `
        -FlagName "--key" `
        -Payload @{
            userId    = @{ S = $demoUserId }
            projectId = @{ S = $existingProjectId }
        } | Out-Null
    $deletedProjects++
}

Write-Host "Removed $deletedProjects project(s), $deletedMilestones milestone(s), and $deletedTasks task(s) for demo user."

# 3. Seed realistic demo projects, milestones, and tasks
$seedData = @(
    @{
        Name       = "Cloud Migration & Observability"
        Milestones = @(
            @{
                Name      = "Phase 1: Core Auth & API Gateway (Due Jan 10)"
                Completed = $true
                Tasks     = @(
                    @{ Name = "[High | Done] Configure Cognito JWT authorizer on HTTP API"; Completed = $true },
                    @{ Name = "[Medium | Done] Set up CloudWatch log retention & alarms"; Completed = $true }
                )
            },
            @{
                Name      = "Phase 2: Multi-Region Resilience (Due Feb 05)"
                Completed = $false
                Tasks     = @(
                    @{ Name = "[High | Done] Enable DynamoDB point-in-time recovery"; Completed = $true },
                    @{ Name = "[High | In Progress] Automate failover smoke tests in CI"; Completed = $false },
                    @{ Name = "[Low | Backlog] Document runbook for CloudFront invalidation"; Completed = $false }
                )
            }
        )
    },
    @{
        Name       = "Customer Portal v2 Launch"
        Milestones = @(
            @{
                Name      = "Beta Release & Design Polish (Due Jan 22)"
                Completed = $false
                Tasks     = @(
                    @{ Name = "[High | Done] Ship responsive project & milestone cards"; Completed = $true },
                    @{ Name = "[Medium | In Progress] Add keyboard shortcuts for quick task creation"; Completed = $false }
                )
            },
            @{
                Name      = "Public Launch Readiness (Due Feb 18)"
                Completed = $false
                Tasks     = @(
                    @{ Name = "[High | Todo] Run accessibility audit & Lighthouse check"; Completed = $false }
                )
            }
        )
    }
)

$createdProjects = 0
$createdMilestones = 0
$createdTasks = 0

Write-Host "Seeding fresh demo data..."

foreach ($projSpec in $seedData) {
    $projectId = [guid]::NewGuid().ToString()

    Invoke-AwsWithJsonFile `
        -PrefixArgs @("dynamodb", "put-item", "--region", $Region, "--table-name", $ProjectsTable) `
        -FlagName "--item" `
        -Payload @{
            userId    = @{ S = $demoUserId }
            projectId = @{ S = $projectId }
            name      = @{ S = $projSpec.Name }
        } | Out-Null
    $createdProjects++

    foreach ($msSpec in $projSpec.Milestones) {
        $milestoneId = [guid]::NewGuid().ToString()
        $milestoneKey = "$projectId#$milestoneId"

        Invoke-AwsWithJsonFile `
            -PrefixArgs @("dynamodb", "put-item", "--region", $Region, "--table-name", $MilestonesTable) `
            -FlagName "--item" `
            -Payload @{
                projectId   = @{ S = $projectId }
                milestoneId = @{ S = $milestoneId }
                name        = @{ S = $msSpec.Name }
                completed   = @{ BOOL = [bool]$msSpec.Completed }
            } | Out-Null
        $createdMilestones++

        foreach ($taskSpec in $msSpec.Tasks) {
            $taskId = [guid]::NewGuid().ToString()

            Invoke-AwsWithJsonFile `
                -PrefixArgs @("dynamodb", "put-item", "--region", $Region, "--table-name", $TasksTable) `
                -FlagName "--item" `
                -Payload @{
                    milestoneKey = @{ S = $milestoneKey }
                    taskId       = @{ S = $taskId }
                    projectId    = @{ S = $projectId }
                    milestoneId  = @{ S = $milestoneId }
                    name         = @{ S = $taskSpec.Name }
                    completed    = @{ BOOL = [bool]$taskSpec.Completed }
                } | Out-Null
            $createdTasks++
        }
    }
}

Write-Host ""
Write-Host "Demo account seeded successfully!"
Write-Host "  Projects  : $createdProjects"
Write-Host "  Milestones: $createdMilestones"
Write-Host "  Tasks     : $createdTasks"
Write-Host "  Email     : $Email"
Write-Host "  Login URL : $websiteUrl"
