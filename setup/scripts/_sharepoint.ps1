<#
SharePoint helpers for the teardown scripts (07_provision_lab_users.ps1 -Destroy, 99_teardown.ps1).
Dot-source it. It signs in as the Phase 4 PnP app (app-only). When it removes a site, it reads back where
SharePoint actually left it.

Don't trust the cmdlets' silence. Remove-PnPTenantSite returns without error and leaves a group-connected
site Active. It also refuses a OneDrive whose owner is already purged. With -ErrorAction SilentlyContinue,
neither failure is visible, and the old code printed "removed" or "purged" either way
(reference/runbook-errata.md, Phase 9).
#>

# The Phase 4 PnP app, app-only, connected to the tenant admin site. Arguments win. Otherwise the variables
# the RUNBOOK exports (ENTRAID_APP_ID, HALCOURT_PNP_CERT_PFX, HALCOURT_PNP_CERT_PW) are used, then
# setup/pnp-app.local.{json,pfx}, as 10_build_estates.ps1 does. Returns $false, and connects nothing, when
# there is no app or certificate or the sign-in fails.
function Connect-LabPnpAdmin([string]$DomainSuffix, [string]$ClientId, [string]$CertPfx, [string]$CertPw) {
  $setup = Split-Path -Parent $PSScriptRoot
  $cfgPath = Join-Path $setup 'pnp-app.local.json'
  $cfg = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw | ConvertFrom-Json } else { $null }
  if (-not $ClientId) { $ClientId = if ($env:ENTRAID_APP_ID) { $env:ENTRAID_APP_ID } elseif ($cfg) { $cfg.appId } }
  if (-not $CertPfx)  { $CertPfx  = if ($env:HALCOURT_PNP_CERT_PFX) { $env:HALCOURT_PNP_CERT_PFX } elseif ($cfg) { Join-Path $setup 'pnp-app.local.pfx' } }
  if (-not $CertPw)   { $CertPw   = if ($env:HALCOURT_PNP_CERT_PW) { $env:HALCOURT_PNP_CERT_PW } elseif ($cfg) { $cfg.pfxPassword } }
  if (-not ($ClientId -and $CertPfx -and (Test-Path $CertPfx))) { return $false }

  $ca = @{ ClientId = $ClientId; Tenant = $DomainSuffix; CertificatePath = $CertPfx; WarningAction = 'SilentlyContinue' }
  if ($CertPw) { $ca.CertificatePassword = ConvertTo-SecureString $CertPw -AsPlainText -Force }
  try { Connect-PnPOnline -Url "https://$($DomainSuffix.Split('.')[0])-admin.sharepoint.com" @ca -ErrorAction Stop; $true }
  catch { Write-Warning "PnP sign-in failed: $("$($_.Exception.Message)".Split([char]10)[0])"; $false }
}

# Where a site is now: 'recycled' (in the tenant recycle bin, which still reserves the URL), 'active' or 'gone'.
# Ask the recycle bin FIRST: for a while after a delete, Get-PnPTenantSite can still return a site that is
# already in the bin, and checking it first reports a finished delete as 'active'.
function Get-LabSiteState([string]$Url) {
  if (Get-PnPTenantDeletedSite -Identity $Url -IncludePersonalSite -ErrorAction SilentlyContinue) { return 'recycled' }
  if (Get-PnPTenantSite -Identity $Url -ErrorAction SilentlyContinue) { return 'active' }
  'gone'
}

function Wait-LabSiteLeaves([string]$Url, [string]$State, [int]$Seconds) {
  $until = (Get-Date).AddSeconds($Seconds)
  while (($now = Get-LabSiteState $Url) -eq $State -and (Get-Date) -lt $until) { Start-Sleep -Seconds 5 }
  $now
}

# Delete a site or OneDrive, purge it from the recycle bin, then read back its state. If the delete is refused,
# it retries for -RetryMinutes. An accepted delete gets -SettleSeconds to take effect: a OneDrive can need
# minutes. Returns [pscustomobject]@{ State = 'gone'|'active'|'recycled'; Reason }, where Reason is always set
# when State isn't 'gone'.
function Remove-LabSite([string]$Url, [int]$RetryMinutes = 0, [int]$SettleSeconds = 60) {
  $reason = $null
  $deadline = (Get-Date).AddMinutes($RetryMinutes)
  while ((Get-LabSiteState $Url) -eq 'active') {
    try {
      Remove-PnPTenantSite -Url $Url -Force -ErrorAction Stop
      if ((Wait-LabSiteLeaves $Url 'active' $SettleSeconds) -ne 'active') { $reason = $null; break }
      $reason = "Remove-PnPTenantSite returned without error, but the site is still active after $SettleSeconds seconds"
    }
    catch { $reason = "$($_.Exception.Message)".Split([char]10)[0] }
    if ((Get-Date) -ge $deadline) { break }
    Start-Sleep -Seconds 20
  }
  if ((Get-LabSiteState $Url) -eq 'recycled') {
    try {
      Remove-PnPTenantDeletedSite -Identity $Url -Force -ErrorAction Stop
      $reason = 'Remove-PnPTenantDeletedSite returned without error, but the site is still in the recycle bin'
    }
    catch { $reason = "$($_.Exception.Message)".Split([char]10)[0] }
    $null = Wait-LabSiteLeaves $Url 'recycled' 120
  }
  $state = Get-LabSiteState $Url
  [pscustomobject]@{ State = $state; Reason = $(if ($state -ne 'gone') { if ($reason) { $reason } else { 'SharePoint gave no reason' } }) }
}

# A OneDrive, removed while its owner still exists. It gets 10 minutes to leave 'active'. If State isn't 'gone',
# the caller must KEEP the owner's account: SharePoint refuses to delete an active OneDrive whose owner is
# purged, and purging one from the recycle bin has then silently done nothing (errata, Phase 9 teardown).
function Remove-LabOneDrive([string]$Url) { Remove-LabSite $Url -SettleSeconds 600 }

# A OneDrive's URL: https://<tenant>-my.sharepoint.com/personal/<upn, with '.' and '@' as '_'>.
function Get-LabOneDriveUrl([string]$Upn) {
  $tenant = $Upn.Split('@')[1].Split('.')[0]
  "https://$tenant-my.sharepoint.com/personal/$($Upn -replace '[.@]', '_')"
}
