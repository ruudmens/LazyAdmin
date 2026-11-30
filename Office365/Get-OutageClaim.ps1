# Incidents to include in the claim
$incidentIds  = @('EX1550543', 'MO1550821')
$outputFolder = 'C:\temp\SLA-claim'

# Estimated price per user per month for Exchange Online
$pricePerUser = 4

Connect-MgGraph -Scopes 'ServiceHealth.Read.All', 'User.Read.All' -NoWelcome
New-Item -Path $outputFolder -ItemType Directory -Force | Out-Null

$tenantId = (Get-MgContext).TenantId

function Get-CreditPercent ($uptime) {
    if ($uptime -lt 95) { return 100 }
    if ($uptime -lt 99) { return 50 }
    if ($uptime -lt 99.9) { return 25 }
    return 0
}

# Get the incident details and the post-incident report when it's published
$incidents = foreach ($id in $incidentIds) {
    try {
        $issue = Get-MgServiceAnnouncementIssue -ServiceHealthIssueId $id -ErrorAction Stop
    }
    catch {
        Write-Host "${id} isn't listed in this tenant, skipping it" -ForegroundColor Yellow
        continue
    }

    $issue = Get-MgServiceAnnouncementIssue -ServiceHealthIssueId $id

    if ($issue.Status -eq 'postIncidentReviewPublished') {
        $pirFile = "$outputFolder\$id-PIR"
        try {
            Invoke-MgGraphRequest -Method GET -Uri "v1.0/admin/serviceAnnouncement/issues/$id/incidentReport" -OutputFilePath $pirFile -ErrorAction Stop

            # Check the first bytes to see if it's a PDF or a Word document
            $header = [System.IO.File]::ReadAllBytes($pirFile)[0..3]
            $extension = if ([System.Text.Encoding]::ASCII.GetString($header) -eq '%PDF') { '.pdf' }
                         elseif ($header[0] -eq 0x50 -and $header[1] -eq 0x4B) { '.docx' }
                         else { '.bin' }
            Move-Item -Path $pirFile -Destination "$pirFile$extension" -Force
            Write-Host "Saved the post-incident report for ${id}" -ForegroundColor Green
        }
        catch {
            Write-Host "Couldn't download the post-incident report for ${id}: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    else {
        Write-Host "No post-incident report for ${id} yet, run the script again later" -ForegroundColor Yellow
    }

    [PSCustomObject]@{
        IssueId       = $issue.Id
        Title         = $issue.Title
        Service       = $issue.Service
        Type          = $issue.Classification
        Status        = $issue.Status
        Start         = $issue.StartDateTime
        End           = $issue.EndDateTime
        DurationHours = [math]::Round(($issue.EndDateTime - $issue.StartDateTime).TotalHours, 1)
    }
}

$incidents | Select-Object IssueId, Title, Service, Type, Status,
    @{n = 'StartUtc'; e = { $_.Start.ToString('yyyy-MM-dd HH:mm') } },
    @{n = 'EndUtc'; e = { $_.End.ToString('yyyy-MM-dd HH:mm') } }, DurationHours |
    Export-Csv -Path "$outputFolder\incidents.csv" -NoTypeInformation -Encoding UTF8

# Count the enabled users with an active Exchange Online plan, per country
$users = Get-MgUser -All -Filter 'accountEnabled eq true' -Property Id, UsageLocation, AssignedPlans

$exoUsers = $users | Where-Object {
    $_.AssignedPlans | Where-Object { $_.Service -eq 'exchange' -and $_.CapabilityStatus -eq 'Enabled' }
}

$locations = $exoUsers | Group-Object UsageLocation |
    Select-Object @{n = 'Country'; e = { if ($_.Name) { $_.Name } else { 'Not set' } } }, Count |
    Sort-Object Count -Descending

$locations | Export-Csv -Path "$outputFolder\affected-users-per-country.csv" -NoTypeInformation -Encoding UTF8

# Uptime per calendar month for the Exchange Online incident,
# assuming all users were affected for the full incident window
$exo = $incidents | Where-Object Service -eq 'Exchange Online' | Select-Object -First 1
if (-not $exo) {
    $exo = $incidents | Where-Object Service -eq 'Microsoft 365 suite' | Select-Object -First 1
}
if (-not $exo) {
    Write-Host "None of the incidents are listed in this tenant" -ForegroundColor Red
    return
}
$monthStart = Get-Date -Year $exo.Start.Year -Month $exo.Start.Month -Day 1 -Hour 0 -Minute 0 -Second 0 -Millisecond 0

$months = while ($monthStart -lt $exo.End) {
    $monthEnd     = $monthStart.AddMonths(1)
    $from         = if ($exo.Start -gt $monthStart) { $exo.Start } else { $monthStart }
    $to           = if ($exo.End -lt $monthEnd) { $exo.End } else { $monthEnd }
    $downMinutes  = ($to - $from).TotalMinutes
    $monthMinutes = ($monthEnd - $monthStart).TotalMinutes
    $uptime       = [math]::Round(($monthMinutes - $downMinutes) / $monthMinutes * 100, 2)
    $percent      = Get-CreditPercent $uptime

    [PSCustomObject]@{
        Month           = $monthStart.ToString('yyyy-MM')
        DowntimeHours   = [math]::Round($downMinutes / 60, 1)
        UptimePercent   = $uptime
        CreditPercent   = $percent
        EstimatedCredit = $exoUsers.Count * $pricePerUser * ($percent / 100)
    }
    $monthStart = $monthEnd
}

# Claim summary to paste into the support request
$incidentLines = $incidents | ForEach-Object {
    "- $($_.IssueId) ($($_.Service), $($_.Type)): $($_.Start.ToString('yyyy-MM-dd HH:mm')) to $($_.End.ToString('yyyy-MM-dd HH:mm')) UTC, $($_.DurationHours) hours"
}
$locationLines = $locations | ForEach-Object { "- $($_.Country): $($_.Count) users" }


@"
SLA service credit request for $($incidentIds -join ' / ')

Tenant ID: $tenantId

Incidents:
$($incidentLines -join "`n")

Affected users: $($exoUsers.Count) users with an Exchange Online license
$($locationLines -join "`n")

Impact:
Users were unable to access their mailboxes through Outlook on the web, Outlook desktop and mobile during the incident window.

Actions taken to resolve the issue:
[Describe what you did during the outage, and add any support ticket numbers]
"@ | Out-File -FilePath "$outputFolder\claim-summary.txt" -Encoding UTF8

$incidents | Format-Table IssueId, Type, Status, Start, End, DurationHours -AutoSize
$months | Format-Table -AutoSize

Write-Host "Tenant ID: $tenantId"
Write-Host "Users with Exchange Online: $($exoUsers.Count)"
Write-Host "Estimated credit: `$$(($months | Measure-Object EstimatedCredit -Sum).Sum) (at `$$pricePerUser per user)" -ForegroundColor Yellow
Write-Host "Files saved to $outputFolder, start with claim-summary.txt"