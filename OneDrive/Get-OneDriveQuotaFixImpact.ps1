<#
.SYNOPSIS
  Find users affected by the OneDrive quota bug fix (MC1567261) and compare their
  current usage with the quota they will get after the fix.

.DESCRIPTION
  Users with a limited OneDrive storage plan (Kiosk, Basic, Basic P2, OneDrive Clipchamp)
  combined with certain non-storage plans (Copilot SharePoint, Clipchamp, Syntex, Viva, ...)
  currently get a 1 TB OneDrive. From January 2027 Microsoft corrects this, and the quota
  drops to the storage plan's real limit. Users above that limit go read-only.

  The script:
   1. Finds the SKUs in your tenant that contain a limited storage plan
   2. Gets the users with those SKUs (server-side filter)
   3. Checks each user's enabled service plans for an affected combination
   4. Compares their OneDrive usage (Graph usage report) with the new quota

.NOTES
  Author : LazyAdmin.nl
  Version: 1.0 (MC1567261)
  Requires: Microsoft.Graph.Authentication, Microsoft.Graph.Users,
            Microsoft.Graph.Identity.DirectoryManagement, Microsoft.Graph.Reports
  Roles   : Reports Reader (or Global Reader / SharePoint Admin) for the usage report

.EXAMPLE
  .\Get-OneDriveQuotaFixImpact.ps1 -CsvPath c:\temp\onedrive-quota-fix.csv
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$CsvPath = ".\OneDriveQuotaFixImpact.csv"
)

# --- Service plans --------------------------------------------------------------

# Limited OneDrive storage plans and the quota (GB) users get after the fix
$storagePlans = @{
    # SharePoint Kiosk (Deskless) - 2 GB
    '902b47e5-dcb2-4fdc-858b-c63a90a2bdb9' = @{ Name = 'SharePoint Kiosk';                QuotaGB = 2 }
    '7c156078-6e6c-46c7-adb0-83d1a671b591' = @{ Name = 'SharePoint Kiosk';                QuotaGB = 2 }
    '4f88d6a3-c0be-4854-89e0-302bacd5b1c7' = @{ Name = 'SharePoint Kiosk';                QuotaGB = 2 }
    'b1aeb897-3a19-46e2-8c27-a609413cf193' = @{ Name = 'SharePoint KioskG';               QuotaGB = 2 }
    # OneDrive for Business Basic / Basic P3 - 5 GB
    'da792a53-cbc0-4184-a10d-e544dd34b3c1' = @{ Name = 'OneDrive for Business (Basic)';   QuotaGB = 5 }
    '98709c2e-96b5-4244-95f5-a0ebe139fb8a' = @{ Name = 'OneDrive for Business (Basic)';   QuotaGB = 5 }
    '39be5b40-baea-4768-ac2f-c814be691b98' = @{ Name = 'OneDrive for Business Basic';     QuotaGB = 5 }
    'd2310dc8-4e1a-4c32-ba74-d18a378b0581' = @{ Name = 'OneDrive for Business Basic';     QuotaGB = 5 }
    'e51b74f5-07d8-46c2-9fad-dfc75a782427' = @{ Name = 'OneDrive for Business Basic';     QuotaGB = 5 }
    '93839697-a963-4cf8-9cac-fb71c4c07d7b' = @{ Name = 'OneDrive for Business Basic';     QuotaGB = 5 }
    'bf56428d-a479-4f5b-82cc-f788d6b5d449' = @{ Name = 'OneDrive for Business (Basic 3)'; QuotaGB = 5 }
    # OneDrive for Business Basic P2 / Plan 2A - 10 GB
    '4495894f-534f-41ca-9d3b-0ebf1220a423' = @{ Name = 'OneDrive for Business (Basic 2)'; QuotaGB = 10 }
    # OneDrive Clipchamp - 100 GB (not mapped in the PnP sample)
    'f7e5b77d-f293-410a-bae8-f941f19fe680' = @{ Name = 'OneDrive for Business (Clipchamp)'; QuotaGB = 100 }
}

# Plans WITHOUT OneDrive storage that trigger the wrong 1 TB quota
$triggerPlans = @{
    '0aedf20c-091d-420b-aadf-30c042609612' = 'Microsoft 365 Copilot for SharePoint'
    'a1ace008-72f3-4ea0-8dac-33b3a23a2472' = 'Microsoft Clipchamp'
    '430b908f-78e1-4812-b045-cf83320e7d5d' = 'Microsoft Clipchamp Premium'
    # Copilot Stream, Syntex Seat, Viva Amplify and Viva Connections Premium aren't in
    # Microsoft's public service plan list. Users with those are caught by the 1 TB check below
}

# Full storage plans (1 TB+). Users with one of these are not affected
$fullStoragePlans = @(
    'c7699d2e-19aa-44de-8edf-1736da088ca1', # SharePoint (Plan 1)
    'a1f3d0a8-84c0-4ae0-bae4-685917b8ab48', # SharePoint (P1)
    '0a4983bb-d3e5-4a09-95d8-b2d0127b3df5', # SharePoint (Plan 1) for Education
    '5dba4eee-6994-480c-88d5-44c9c1de647e', # SharePoint (Plan 1) for Education
    'f9c43823-deb4-46a8-aa65-8b551f0c4f8a', # SharePoint Plan 1G
    '13696edf-5a08-49f6-8134-03083ed8ba30', # OneDrive for Business (Plan 1)
    'f0488f6e-4b1b-450c-86ec-bcef5fa9e372', # OneDrive for Business (Plan 1)
    '5dbe027f-2339-4123-9542-606e4d348a72', # SharePoint (Plan 2)
    '63038b2c-28d0-45f6-bc36-33062963b498', # SharePoint (Plan 2) for Education
    '6b5b6a67-fc72-4a1f-a2b5-beecf05de761', # SharePoint (Plan 1) 5 TB variant
    'afcafa6a-d966-4462-918c-ec0b4e0fe642', # OneDrive for Business (Plan 2)
    'e8474baf-0959-45d7-b041-91407b2c358d', # OneDrive for Business (Plan 2G)
    '153f85dd-d912-4762-af6c-d6e0fb4f6692', # SharePoint Plan 2G
    '6fc31d91-cb7f-45ad-885a-bb357a2c98b5', # SharePoint Online (Plan 2) LRG
    '3f804828-b016-40cd-be71-fb1368e8dcbb', # SharePoint Online (Plan 2) LRG for Education
    'a361d6e2-509e-4e25-a8ad-950060064ef4', # SharePoint for Developer
    '6c1e1afb-e231-4bff-abf2-5c93e271f694'  # SharePoint for Developer
)

$oneTB = 1TB

# --- Connect ---------------------------------------------------------------------

Write-Host "Connecting to Microsoft Graph..." -ForegroundColor Cyan
Connect-MgGraph -Scopes 'User.Read.All', 'Organization.Read.All', 'Reports.Read.All' -NoWelcome

# --- Get the OneDrive usage report ----------------------------------------------

Write-Host "Downloading OneDrive usage report..." -ForegroundColor Cyan
$reportFile = Join-Path ([System.IO.Path]::GetTempPath()) "OneDriveUsage-$(Get-Date -Format yyyyMMddHHmmss).csv"
Get-MgReportOneDriveUsageAccountDetail -Period D7 -OutFile $reportFile
$usageReport = Import-Csv $reportFile
Remove-Item $reportFile -Force

# The report hides user names when "Display concealed user, group and site names"
# is enabled in the M365 admin center (Settings > Org settings > Reports)
if ($usageReport.Count -gt 0 -and -not ($usageReport | Where-Object { $_.'Owner Principal Name' -like '*@*' })) {
    Write-Warning "The usage report contains concealed user names. Turn off 'Display concealed user, group and site names in all reports' in the Microsoft 365 admin center (Settings > Org settings > Reports) and run the script again."
    return
}

# Lookup table: UPN -> usage record
$usage = @{}
foreach ($row in $usageReport | Where-Object { $_.'Is Deleted' -ne 'True' }) {
    $usage[$row.'Owner Principal Name'.ToLower()] = $row
}

# --- Find SKUs with a limited storage plan --------------------------------------

Write-Host "Finding licenses with a limited OneDrive storage plan..." -ForegroundColor Cyan
$skus = Get-MgSubscribedSku -All | Where-Object {
    $_.ServicePlans.ServicePlanId | Where-Object { $storagePlans.ContainsKey($_) }
}

if (-not $skus) {
    Write-Host "No licenses with a limited OneDrive storage plan found. Your tenant is not affected." -ForegroundColor Green
    return
}

# --- Get users with those SKUs (server-side filter) -----------------------------

$users = @{}
foreach ($sku in $skus) {
    Write-Host "  Getting users with $($sku.SkuPartNumber)..."
    Get-MgUser -All -Filter "assignedLicenses/any(x:x/skuId eq $($sku.SkuId))" `
        -Property Id, DisplayName, UserPrincipalName, AssignedPlans |
        ForEach-Object { $users[$_.Id] = $_ }
}

# --- Check each user -------------------------------------------------------------

$results = foreach ($user in $users.Values) {

    # Only service plans that are enabled for the user
    $enabledPlans = $user.AssignedPlans |
        Where-Object { $_.CapabilityStatus -eq 'Enabled' } |
        Select-Object -ExpandProperty ServicePlanId -Unique

    # Users with a full storage plan are not affected
    if ($enabledPlans | Where-Object { $_ -in $fullStoragePlans }) { continue }

    $userStoragePlans = $enabledPlans | Where-Object { $storagePlans.ContainsKey($_) }
    if (-not $userStoragePlans) { continue }

    $userTriggerPlans = $enabledPlans | Where-Object { $triggerPlans.ContainsKey($_) }

    # Usage data from the report
    $record    = $usage[$user.UserPrincipalName.ToLower()]
    $usedBytes = if ($record) { [int64]$record.'Storage Used (Byte)' } else { 0 }
    $allocated = if ($record) { [int64]$record.'Storage Allocated (Byte)' } else { 0 }

    # Affected = storage plan + trigger plan, or a limited storage plan that currently
    # has a 1 TB quota (catches trigger plans that aren't in the list above)
    if (-not $userTriggerPlans -and $allocated -lt $oneTB) { continue }

    # If a user has multiple limited plans, the highest quota applies
    $bestPlan   = $userStoragePlans | Sort-Object { $storagePlans[$_].QuotaGB } -Descending | Select-Object -First 1
    $newQuotaGB = $storagePlans[$bestPlan].QuotaGB
    $usedGB     = [math]::Round($usedBytes / 1GB, 2)
    $overByGB   = [math]::Round([math]::Max(0, $usedGB - $newQuotaGB), 2)

    $triggerNames = if ($userTriggerPlans) {
        ($userTriggerPlans | ForEach-Object { $triggerPlans[$_] }) -join ', '
    } else {
        'Unknown (current quota is 1 TB)'
    }

    $status = if (-not $record) { 'No OneDrive' }
              elseif ($usedGB -gt $newQuotaGB) { 'Over new quota' }
              else { 'Within new quota' }

    $action = switch ($status) {
        'Over new quota'   { 'Reduce usage, assign a license with full OneDrive storage, or add storage' }
        'Within new quota' { 'No action needed' }
        'No OneDrive'      { 'No action needed' }
    }

    [PSCustomObject]@{
        DisplayName       = $user.DisplayName
        UserPrincipalName = $user.UserPrincipalName
        StoragePlan       = $storagePlans[$bestPlan].Name
        TriggerPlan       = $triggerNames
        CurrentQuotaGB    = [math]::Round($allocated / 1GB, 0)
        UsedGB            = $usedGB
        NewQuotaGB        = $newQuotaGB
        OverByGB          = $overByGB
        Status            = $status
        SuggestedAction   = $action
    }
}

# --- Output ----------------------------------------------------------------------

if (-not $results) {
    Write-Host "No users with an affected license combination found." -ForegroundColor Green
    return
}

$results = $results | Sort-Object @{ Expression = 'OverByGB'; Descending = $true }, DisplayName
$results | Format-Table DisplayName, StoragePlan, TriggerPlan, UsedGB, NewQuotaGB, Status -AutoSize
$results | Export-Csv -Path $CsvPath -NoTypeInformation -Encoding UTF8

$over = @($results | Where-Object { $_.Status -eq 'Over new quota' }).Count
Write-Host "$($results.Count) affected users found, $over of them will go read-only." -ForegroundColor Yellow
Write-Host "Results exported to $CsvPath"