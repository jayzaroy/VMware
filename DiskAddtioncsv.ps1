<#
.SYNOPSIS
    Bulk‑adds virtual disks to VMs based on data in a CSV file.

.DESCRIPTION
    Prompts for:
      • CSV path (must contain VMName, DiskSizeGB, DiskType, Datastore columns)
      • vCenter server (FQDN/IP)

    Connects to the specified vCenter, validates each CSV row, and
    adds the requested disks. All actions are written to a log file
    named Add‑HardDisks.log in the same directory as the CSV.

.NOTES
    Run in a PowerCLI session (Install‑Module ‑Name VMware.PowerCLI).
#>

# Prompt for CSV path and vCenter server
$CsvPath  = Read-Host "Enter the full path to the CSV file"
$VcServer = Read-Host "Enter the vCenter Server FQDN or IP"

if (-not (Test-Path -Path $CsvPath)) {
    Write-Error "CSV file '$CsvPath' not found. Exiting."
    return
}

# Prepare logging
$LogFile = Join-Path -Path (Split-Path $CsvPath) -ChildPath "Add-HardDisks.log"
$LogDir  = Split-Path $LogFile
if (-not (Test-Path $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir | Out-Null
}

function Write-Log {
    param (
        [string]$Message,
        [ValidateSet("INFO", "WARNING", "ERROR")][string]$Level = "INFO"
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "$timestamp [$Level] $Message"
    Add-Content -Path $LogFile -Value $entry
    switch ($Level) {
        "INFO"    { Write-Host    $Message }
        "WARNING" { Write-Warning $Message }
        "ERROR"   { Write-Error   $Message }
    }
}

$StartTime = Get-Date
Write-Log "Script started. CSV: '$CsvPath'  vCenter: '$VcServer'"

# Connect to vCenter
try {
    $Cred = Get-Credential -Message "Enter credentials for vCenter $VcServer"
    Connect-VIServer -Server $VcServer -Credential $Cred -ErrorAction Stop | Out-Null
    Write-Log "Connected to vCenter '$VcServer'."
} catch {
    Write-Log "Failed to connect to vCenter '$VcServer': $($_.Exception.Message)" -Level ERROR
    return
}

# Import CSV rows
try {
    $VmConfigs = Import-Csv -Path $CsvPath
} catch {
    Write-Log "Failed to import CSV: $($_.Exception.Message)" -Level ERROR
    return
}

# Process each row
foreach ($config in $VmConfigs) {
    $VmName     = $config.VMName
    $DiskSizeGB = [int]($config.DiskSizeGB -replace '[^\d]')
    $DiskType   = $config.DiskType
    $Datastore  = $config.Datastore

    # Basic field validation
    if ([string]::IsNullOrWhiteSpace($VmName)) {
        Write-Log "CSV row missing VMName. Skipping." -Level WARNING
        continue
    }
    if ([string]::IsNullOrWhiteSpace($Datastore)) {
        Write-Log "No datastore specified for VM '$VmName'. Skipping." -Level WARNING
        continue
    }
    if (-not $DiskSizeGB -or $DiskSizeGB -le 0) {
        Write-Log "Invalid disk size for VM '$VmName'. Skipping." -Level WARNING
        continue
    }

    # Retrieve VM
    $Vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $Vm) {
        Write-Log "VM '$VmName' not found." -Level WARNING
        continue
    }

    # Skip if VM is not connected (orphaned, inaccessible, etc.)
    if ($Vm.ExtensionData.Runtime.ConnectionState -ne "connected") {
        $state = $Vm.ExtensionData.Runtime.ConnectionState
        Write-Log "VM '$VmName' is in state '$state'. Skipping." -Level WARNING
        continue
    }

    # Retrieve datastore
    $Ds = Get-Datastore -Name $Datastore -ErrorAction SilentlyContinue
    if (-not $Ds) {
        Write-Log "Datastore '$Datastore' not found for VM '$VmName'. Skipping." -Level WARNING
        continue
    }

    # Translate disk type to storage format
    $StorageFormat = switch ($DiskType.ToLower()) {
        "thin"             { "Thin" }
        "thick"            { "Thick" }
        "thickeagerzeroed" { "EagerZeroedThick" }
        default            { $null }
    }
    if (-not $StorageFormat) {
        Write-Log "Unknown DiskType '$DiskType' for VM '$VmName'. Skipping." -Level WARNING
        continue
    }

    # Attempt to add the disk
    try {
        New-HardDisk -VM $Vm -CapacityGB $DiskSizeGB -Datastore $Ds -StorageFormat $StorageFormat -Confirm:$false | Out-Null
        Write-Log "Added $DiskSizeGB GB $DiskType disk to VM '$VmName' on datastore '$Datastore'."
    } catch {
        Write-Log "Failed to add disk to VM '$VmName': $($_.Exception.Message)" -Level ERROR
    }
}

# Summary
$EndTime  = Get-Date
$Duration = New-TimeSpan -Start $StartTime -End $EndTime
Write-Log ("Script completed in {0}h {1}m {2}s" -f $Duration.Hours, $Duration.Minutes, $Duration.Seconds)
Write-Log "Log written to: $LogFile"
