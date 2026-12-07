<#PSScriptInfo

.AUTHOR Jonathan Fallis

.RELEASENOTES
v0.1.7 - Updates SCCM Details header and added an override for SCCM Check for testing
v0.1.6 - Updated the Software Update point menu and functions
v0.1.5 - Updated the ConfigurationManager Module fucntion. Updated the Add-CMDP Fuction.
v0.1.4 - Finalised the Windows feature install/removal/review function, for a Software Update Point
v0.1.3 - Added about script menu page and spinner animation, because why not?
v0.1.2 - Removed some functions, altered menus and appearance. Updated Windows Updates fucntion. Added Invoke-Pause.
         Added better logic for while loops on menus items
         Standardised on colour scheme (see notes)
v0.1.1 - Added logic to exit if the tool is run on a machine thats not a Configuration Manager (SCCM) server.
v0.1.0 - Tool Renamed - ConfigMgr Upgrade Tool - I'll keep adding funcitons to help with an upgrade.
         Introduced two new options on the main menu for reviewing the site components & roles.
         Moved Header to its own function for eaier menu navigation later.
v0.0.7 - Updated $Services variable to a list and which now dynamically retrieves services & quicker than an array.
         Updated Menu to be in chronological order and to fix missing data.
v0.0.6 - Updated Start and Stop-Services to stop outputting batch job in Get-Services.
v0.0.5 - Updated Start-Services function to wait and handle start-pending.
v0.0.4 - Updated Stop-Service function to handle StopPending.
v0.0.3 - Updated Services variable.
v0.0.2 - Created a batch job for stopping ans starting services.
v0.0.1 - Initial release or ConfigMgr Services Tool.

.NOTES
    Magenta  - Computer Details 
    Yellow   - Information
    Cyan     - Sub Menu
    Red      - Negative response
    Green    - Positive response
    DarkGrey - Press to continue

    [Enum]::GetValues([System.ConsoleColor])

#>

$Version = "0.1.7"
$OS = Get-CimInstance -ClassName Win32_OperatingSystem
$UBR = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion").UBR
$FullBuild = "$($OS.Version).$UBR"
$OSName = (Get-CimInstance -ClassName Win32_OperatingSystem).Caption

#Override the SCCM Check (1, yes, 0 no - default)
$GlobalOverride = "0"

#region Services Used

# Services
$Services = [System.Collections.Generic.List[string]]::new()

    # Configuration Manager (SMS) Services
    (Get-CimInstance -ClassName Win32_Service | Where-Object {$_.Name -like 'SMS_*' }).Name | ForEach-Object {if (-not $Services.Contains($_)) {$Services.Add($_)}}

    # SQL Services
    (Get-CimInstance -ClassName Win32_Service | Where-Object {$_.Name -like '*SQL*' }).Name | ForEach-Object {if (-not $Services.Contains($_)) {$Services.Add($_)}}

    # IIS Services
    (Get-CimInstance -ClassName Win32_Service | Where-Object {$_.name -in ('W3SVC', 'WAS') }).Name | ForEach-Object {if (-not $Services.Contains($_)) {$Services.Add($_)}}

#endregion

#region ConfigMgrServices using Module 

Function Invoke-WSUSPostActions {

    Invoke-Header
    Write-Host "`nThis function will perform WSUS post-installation actions and database validation." -ForegroundColor Cyan

    # Disable progress bar globally
    $oldProgressPreference = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'

    # Define wsusutil path
    $WsusUtil = "C:\Program Files\Update Services\Tools\wsusutil.exe"
    if (-not (Test-Path $WsusUtil)) {
        Write-Host "ERROR: wsusutil.exe not found at expected path ($WsusUtil)." -ForegroundColor Red
        return
    }

    # Prompt for content drive
    Write-Host "`nSpecify where WSUS should store its update files. A subfolder called 'Updates' will be automatically created." -ForegroundColor Cyan

    $Drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -gt 0 -and $_.Root -match '^[A-Z]:\\$' } | Sort-Object Name
    if ($Drives.Count -eq 0) {
        Write-Host "No local drives detected. Cannot continue." -ForegroundColor Red
        $ProgressPreference = $oldProgressPreference
        return
    }

    Write-Host "`nAvailable drives:`n" -ForegroundColor Cyan
    foreach ($Drive in $Drives) {
        $FreeGB = [math]::Round(($Drive.Free / 1GB), 2)
        Write-Host " $($Drive.Name)  ($FreeGB GB free)" -ForegroundColor Yellow
    }

    do {
        $SelectedDrive = Read-Host "`nEnter the drive letter to use from the list above (e.g. F)"
        $SelectedDrive = $SelectedDrive.TrimEnd(':').ToUpper()
        $ValidDrives = $Drives.Name -replace ':\\'
        $IsValid = $ValidDrives -contains $SelectedDrive
        if (-not $IsValid) { Write-Host "Invalid selection." -ForegroundColor Yellow }
    } until ($IsValid)

    $ContentDir = "$SelectedDrive`:\Updates"

    # Prompt for database info
    Write-Host "`nThe WSUS database can be hosted locally or remotely." -ForegroundColor Cyan
    $IsLocal = Read-Host "Is the database local to $($env:COMPUTERNAME)? (Y/N)"

    if ($IsLocal -match '^[Yy]$') {
        $SQLInstance = "$env:COMPUTERNAME"
    } else {
        $RemoteServer = Read-Host "Enter the remote SQL Server hostname (e.g. CM-DB01)"
        $InstanceName = Read-Host "Enter the SQL instance name (e.g. MSSQLSERVER or WSUS)"
        $SQLInstance = "$RemoteServer\$InstanceName"
    }

    $DatabaseName = Read-Host "Enter the WSUS database name (default: SUSDB)"
    if ([string]::IsNullOrWhiteSpace($DatabaseName)) { $DatabaseName = "SUSDB" }

    Write-Host "`nChecking if database $DatabaseName exists on instance $SQLInstance..." -ForegroundColor Cyan
    $DbExists = $false
    try {
        $CheckQuery = "SELECT COUNT(*) FROM sys.databases WHERE name = '$DatabaseName';"
        $ConnString = "Server=$SQLInstance;Database=master;Integrated Security=SSPI;"
        $Conn = New-Object System.Data.SqlClient.SqlConnection $ConnString
        $Cmd = $Conn.CreateCommand()
        $Cmd.CommandText = $CheckQuery
        $Conn.Open()
        $Result = $Cmd.ExecuteScalar()
        $Conn.Close()
        if ($Result -gt 0) {
            $DbExists = $true
            Write-Host "Database $DatabaseName already exists on instance $SQLInstance." -ForegroundColor Yellow
            Write-Host "Skipping WSUSUTIL postinstall to avoid reconfiguration." -ForegroundColor Yellow
        } else {
            Write-Host "Database $DatabaseName does not exist. WSUSUTIL will be run to configure WSUS." -ForegroundColor Green
        }
    } catch {
        Write-Host "Unable to verify database existence: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    if (-not $DbExists) {
        Write-Host "`nRunning WSUS post-install configuration. Please wait..." -ForegroundColor Cyan
        try {
            if (-not (Test-Path $ContentDir)) {
                Write-Host "Creating content directory: $ContentDir" -ForegroundColor Yellow
                New-Item -ItemType Directory -Path $ContentDir -Force | Out-Null
            }

            $Arguments = "postinstall SQL_INSTANCE_NAME=$SQLInstance CONTENT_DIR=$ContentDir"
            $ProcessInfo = New-Object System.Diagnostics.ProcessStartInfo
            $ProcessInfo.FileName = $WsusUtil
            $ProcessInfo.Arguments = $Arguments
            $ProcessInfo.RedirectStandardOutput = $true
            $ProcessInfo.RedirectStandardError = $true
            $ProcessInfo.UseShellExecute = $false
            $ProcessInfo.CreateNoWindow = $true
            $Process = New-Object System.Diagnostics.Process
            $Process.StartInfo = $ProcessInfo
            $Process.Start() | Out-Null

            while (-not $Process.HasExited) {
                $line = $Process.StandardOutput.ReadLine()
                if ($line) { Write-Host $line -ForegroundColor Gray }
                Start-Sleep -Milliseconds 200
            }
            while (-not $Process.StandardOutput.EndOfStream) {
                $line = $Process.StandardOutput.ReadLine()
                if ($line) { Write-Host $line -ForegroundColor Gray }
            }

            $ErrorOutput = $Process.StandardError.ReadToEnd()
            if ($ErrorOutput) {
                Write-Host "`nWSUSUTIL reported errors:" -ForegroundColor Red
                Write-Host $ErrorOutput -ForegroundColor DarkRed
            }

            if ($Process.ExitCode -eq 0) {
                Write-Host "`nWSUS post-installation completed successfully." -ForegroundColor Green
                Write-Host "Database: $DatabaseName on instance $SQLInstance" -ForegroundColor Green
                Write-Host "Content directory: $ContentDir" -ForegroundColor Green
            } else {
                Write-Host "`nWSUSUTIL exited with code $($Process.ExitCode)." -ForegroundColor Red
                Write-Host "Check the above output for details." -ForegroundColor Yellow
            }

            Write-Host "`nChecking SUSDB access mode..." -ForegroundColor Cyan
            try {
                $query = "SELECT user_access_desc FROM sys.databases WHERE name = '$DatabaseName';"
                $connectionString = "Server=$SQLInstance;Database=master;Integrated Security=SSPI;"
                $connection = New-Object System.Data.SqlClient.SqlConnection $connectionString
                $command = $connection.CreateCommand()
                $command.CommandText = $query
                $connection.Open()
                $mode = $command.ExecuteScalar()
                $connection.Close()

                if ($mode -eq "SINGLE_USER") {
                    Write-Host "Database $DatabaseName is in SINGLE_USER mode, switching to MULTI_USER..." -ForegroundColor Yellow
                    $fixQuery = "ALTER DATABASE [$DatabaseName] SET MULTI_USER WITH ROLLBACK IMMEDIATE;"
                    $connection = New-Object System.Data.SqlClient.SqlConnection $connectionString
                    $command = $connection.CreateCommand()
                    $command.CommandText = $fixQuery
                    $connection.Open()
                    $command.ExecuteNonQuery()
                    $connection.Close()
                    Write-Host "Database $DatabaseName successfully changed to MULTI_USER mode." -ForegroundColor Green
                } else {
                    Write-Host "Database $DatabaseName is already in $mode mode." -ForegroundColor Green
                }
            } catch {
                Write-Host "Could not verify or adjust SUSDB mode: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        } catch {
            Write-Host "WSUS post-installation failed: $($_.Exception.Message)" -ForegroundColor Red
            $ProgressPreference = $oldProgressPreference
            Invoke-Pause
            return
        }
    } else {
        Write-Host "`nSkipping WSUSUTIL as $DatabaseName already exists. Proceeding to SUP setup..." -ForegroundColor Cyan
    }

    $ProgressPreference = $oldProgressPreference
    Invoke-Pause
    return
} # Invoke-WSUSPostActions

Function New-CMDP {

    [CmdletBinding()]
    param(
        [string]$SiteCode = (Get-PSDrive -PSProvider CMSite).Name
    )

    Invoke-Header
    Write-Host "`nThis function will add the Software Update Point (SUP) role to Configuration Manager." -ForegroundColor Cyan

    # Disable progress bar globally
    $oldProgressPreference = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'

    # Confirm ConfigMgr SUP installation
    if (-not $SiteCode) {
        $SiteCode = Read-Host "Enter your Configuration Manager site code (e.g. P01)"
    }

    Write-Host "`nThe SUP will be added to the current server: $env:COMPUTERNAME under site code: $SiteCode" -ForegroundColor Yellow
    if (-not (Invoke-Confirmation)) {
        Write-Host "Operation cancelled by user." -ForegroundColor Yellow
        $ProgressPreference = $oldProgressPreference
        return
    }

    Invoke-Header
    Write-Host "`nChecking if a Software Update Point (SUP) role already exists on this server..." -ForegroundColor Cyan

    try {
        Set-Location "$SiteCode`:"

        # Resolve the correct FQDN that ConfigMgr recognises
        $FqdnServer = (Get-CMSiteSystemServer | Where-Object { $_.NetworkOSPath -match $env:COMPUTERNAME }).NetworkOSPath -replace '^\\\\', ''
        if (-not $FqdnServer) {
            Write-Host "Could not resolve the FQDN of this server in ConfigMgr. Ensure the site system server exists." -ForegroundColor Red
            Invoke-Pause
            return
        }

        # Check if the SUP role already exists
        $ExistingSup = Get-CMSoftwareUpdatePoint | Where-Object { $_.NetworkOSPath -match $FqdnServer }
        if ($ExistingSup) {
            Write-Host "`nA Software Update Point role already exists on this server ($FqdnServer). Skipping installation." -ForegroundColor Yellow
            $ProgressPreference = $oldProgressPreference
            Invoke-Pause
            return
        }

        Write-Host "`nNo existing SUP role detected on this server. Proceeding with installation..." -ForegroundColor Green
        Write-Host "`nAdding Software Update Point role in Configuration Manager. Please wait..." -ForegroundColor Cyan

        # Add the SUP role using the exact FQDN
        Add-CMSoftwareUpdatePoint -SiteSystemServerName $FqdnServer -SiteCode $SiteCode -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null

        Write-Host "`nSoftware Update Point role added successfully in Configuration Manager." -ForegroundColor Green
        Write-Host "`nPlease ensure you double-check everything in the console." -ForegroundColor Green
    }
    catch {
        Write-Host "Failed to add the Software Update Point role: $($_.Exception.Message)" -ForegroundColor Red
        $ProgressPreference = $oldProgressPreference
        Invoke-Pause
        return
    }

    Write-Host "`nSUP configuration complete." -ForegroundColor Cyan
    Write-Host "You can monitor WSUSCtrl.log and SUPSetup.log for installation progress and verification." -ForegroundColor Yellow

    $ProgressPreference = $oldProgressPreference
    Invoke-Pause
    return
} # New-CMDP

Function Remove-CMDP {

    [CmdletBinding()]
    param(
        [string]$SiteCode = (Get-PSDrive -PSProvider CMSite).Name
    )

    Invoke-Header
    Write-Host "`nThis function will remove the Software Update Point (SUP) role from the local server." -ForegroundColor Cyan

    # Disable progress bar globally
    $oldProgressPreference = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'

    # Confirm Configuration Manager context
    if (-not $SiteCode) {
        $SiteCode = Read-Host "Enter your Configuration Manager site code (e.g. P01)"
    }

    Write-Host "`nThis will remove the SUP role from $env:COMPUTERNAME under site code: $SiteCode." -ForegroundColor Yellow
    if (-not (Invoke-Confirmation)) {
        Write-Host "Operation cancelled by user." -ForegroundColor Yellow
        $ProgressPreference = $oldProgressPreference
        return
    }

    Invoke-Header
    Write-Host "`nChecking for an existing Software Update Point (SUP) role on this server..." -ForegroundColor Cyan

    try {
        Set-Location "$SiteCode`:"

        # Resolve FQDN as known to ConfigMgr
        $FqdnServer = (Get-CMSiteSystemServer | Where-Object { $_.NetworkOSPath -match $env:COMPUTERNAME }).NetworkOSPath -replace '^\\\\', ''
        if (-not $FqdnServer) {
            Write-Host "Could not resolve the FQDN of this server in ConfigMgr. Ensure the site system server exists." -ForegroundColor Red
            Invoke-Pause
            return
        }

        # Find an existing SUP role on this server
        $ExistingSup = Get-CMSoftwareUpdatePoint | Where-Object { $_.NetworkOSPath -match $FqdnServer }

        if (-not $ExistingSup) {
            Write-Host "`nNo Software Update Point role found on this server ($FqdnServer). Nothing to remove." -ForegroundColor Yellow
            $ProgressPreference = $oldProgressPreference
            Invoke-Pause
            return
        }

        Write-Host "`nSoftware Update Point role detected on $FqdnServer." -ForegroundColor Green
        Write-Host "`nProceeding to remove the SUP role. Please wait..." -ForegroundColor Cyan

        # Remove the SUP role
        Remove-CMSoftwareUpdatePoint -SiteSystemServerName $FqdnServer -SiteCode $SiteCode -Force -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null
        Write-Host "`nSoftware Update Point role removed successfully from Configuration Manager." -ForegroundColor Green
        Write-Host "`nIf no other roles are hosted on this server, you may remove it as a site system in the console." -ForegroundColor Yellow
    }
    catch {
        Write-Host "`nFailed to remove the Software Update Point role: $($_.Exception.Message)" -ForegroundColor Red
        $ProgressPreference = $oldProgressPreference
        Invoke-Pause
        return
    }

    Write-Host "`nOperation completed successfully." -ForegroundColor Cyan
    $ProgressPreference = $oldProgressPreference

    Invoke-Pause
    return
} # Remove-CMDP

Function Get-CMSiteStatus {

    [CmdletBinding()]
    param(
        [string]$SiteCode = (Get-PSDrive -PSProvider CMSite).Name,
        [switch]$AlertsOnly
    )

    $namespace = "root\sms\site_$SiteCode"

    try {
        $siteStatus = Get-WmiObject -Namespace $namespace -Class SMS_SiteSystemSummarizer -ErrorAction Stop
    }
    catch {
        Write-Warning "Failed to query WMI for $namespace. Ensure the PSDrive is connected and you have admin rights."
        return
    }

    $statusMap = @{
        0 = 'OK'
        1 = 'Warning'
        2 = 'Critical'
        3 = 'Unknown'
    }

    $results = foreach ($item in $siteStatus) {
        $server = if ($item.SiteSystem -match 'Display=\\\\([^\\]+)') { $matches[1] } else { $item.SiteSystem }
        $code = if ($null -ne $item.Status) { [int]$item.Status } elseif ($null -ne $item.AvailabilityState) { [int]$item.AvailabilityState } else { 3 }
        $statusText = $statusMap[$code]

        [PSCustomObject]@{
            SiteCode  = $item.SiteCode
            Server    = $server
            Role      = ($item.Role -replace '^SMS ', '')
            Status    = $statusText
        }
    }

    if ($AlertsOnly) {
        $results = $results | Where-Object { $_.Status -in @('Warning','Critical') }
    }

    $results = $results | Sort-Object Server, Role

    # Dynamically calculate column widths
    $widths = @{
        SiteCode = ([Math]::Max(8,  ($results.SiteCode | Measure-Object -Property Length -Maximum).Maximum))
        Server   = ([Math]::Max(20, ($results.Server   | Measure-Object -Property Length -Maximum).Maximum))
        Role     = ([Math]::Max(25, ($results.Role     | Measure-Object -Property Length -Maximum).Maximum))
        Status   = 10
    }

    $format = "{0,-$($widths.SiteCode)}  {1,-$($widths.Server)}  {2,-$($widths.Role)}  {3,-$($widths.Status)}"

    Write-Host ""
    Write-Host "`n The following Site Server roles require review:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host ($format -f "Site", "Server", "Role", "Status") -ForegroundColor White
    Write-Host ($format -f ("-" * $widths.SiteCode),
                                    ("-" * $widths.Server),
                                    ("-" * $widths.Role),
                                    ("-" * $widths.Status)) -ForegroundColor White

    foreach ($r in $results) {
        $color = switch ($r.Status) {
            'OK'       { 'Green' }
            'Warning'  { 'Yellow' }
            'Critical' { 'Red' }
            'Unknown'  { 'Gray' }
            default    { 'White' }
        }
        Write-Host ($format -f $r.SiteCode, $r.Server, $r.Role, $r.Status) -ForegroundColor $color
    }

    Write-Host ""
} # Get-CMSiteStatus

Function Get-CMComponentStatus {

    [CmdletBinding()]
    param(
        [string]$SiteCode = (Get-PSDrive -PSProvider CMSite).Name,
        [switch]$AlertsOnly
    )

    $namespace = "root\sms\site_$SiteCode"

    try {
        $components = Get-WmiObject -Namespace $namespace -Class SMS_ComponentSummarizer -ErrorAction Stop
    }
    catch {
        Write-Warning "Failed to query WMI for $namespace. Ensure the PSDrive is connected and you have admin rights."
        return
    }

    if (-not $components) {
        Write-Warning "No component summarizer data found for site $SiteCode."
        return
    }

    $statusMap = @{
        0 = 'OK'
        1 = 'Warning'
        2 = 'Critical'
        3 = 'Unknown'
    }

    # Aggregate: one record per component name, select worst Status value
    $grouped = $components | Group-Object ComponentName | ForEach-Object {
        $maxStatus = ($_.Group | Measure-Object -Property Status -Maximum).Maximum
        $sample    = $_.Group | Select-Object -First 1
        [PSCustomObject]@{
            SiteCode      = $sample.SiteCode
            ComponentName = $_.Name
            StatusCode    = [int]$maxStatus
            Status        = $statusMap[[int]$maxStatus]
            Server        = $sample.MachineName
        }
    }

    if ($AlertsOnly) {
        $grouped = $grouped | Where-Object { $_.Status -in @('Warning','Critical') }
    }

    $results = $grouped | Sort-Object ComponentName

    # dynamic column widths
    $widths = @{
        SiteCode      = ([Math]::Max(8,  ($results.SiteCode      | Measure-Object -Property Length -Maximum).Maximum))
        ComponentName = ([Math]::Max(25, ($results.ComponentName | Measure-Object -Property Length -Maximum).Maximum))
        Status        = 10
        Server        = ([Math]::Max(15, ($results.Server        | Measure-Object -Property Length -Maximum).Maximum))
    }

    $fmt = "{0,-$($widths.SiteCode)}  {1,-$($widths.ComponentName)}  {2,-$($widths.Status)}  {3,-$($widths.Server)} "

    Write-Host "`n  The following Site Status components require review:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host ($fmt -f "Site", "Component", "Status", "Server") -ForegroundColor White
    Write-Host ($fmt -f ("-" * $widths.SiteCode),
                                 ("-" * $widths.ComponentName),
                                 ("-" * $widths.Status),
                                 ("-" * $widths.Server)) -ForegroundColor White

    foreach ($r in $results) {
        $color = switch ($r.Status) {
            'OK'       { 'Green' }
            'Warning'  { 'Yellow' }
            'Critical' { 'Red' }
            'Unknown'  { 'Gray' }
            default    { 'DarkGray' }
        }
        Write-Host ($fmt -f $r.SiteCode, $r.ComponentName, $r.Status, $r.Server) -ForegroundColor $color
    }

    Write-Host ""
} # Get-CMComponentStatus

Function Import-ConfigMgrModule {

    param(
        [int]$Override
    )
        
    Write-Host -ForegroundColor Cyan "GlobalOverride = $GlobalOverride"
    Write-Host -ForegroundColor Cyan "Override = $Override"

    # If override flag is set, skip all checks and go straight to main menu
    if ($Override -eq 0) {
        Invoke-MainMenu
        return
    }

    try {
        # If the console is not installed, SMS_ADMIN_UI_PATH will be empty
        if (-not $env:SMS_ADMIN_UI_PATH) {
            # Not a ConfigMgr console machine, exit quietly
            return
        }

        # Try to import ConfigurationManager module if not already loaded
        if (-not (Get-Module -Name ConfigurationManager -ErrorAction SilentlyContinue)) {
            Import-Module "$($env:SMS_ADMIN_UI_PATH)\..\ConfigurationManager.psd1" -ErrorAction Stop
        }

        # If the CMSite provider does not exist, exit quietly
        if (-not (Get-PSProvider -Name CMSite -ErrorAction SilentlyContinue)) {
            return
        }

        # From here on we know we are on a proper ConfigMgr console machine
        Clear-Host
        Write-Host "`nImporting Configuration Manager module and creating PSDrive..." -ForegroundColor Yellow -NoNewLine

        # Check if a ConfigMgr PSDrive already exists
        $existingDrive = Get-PSDrive -PSProvider CMSite -ErrorAction SilentlyContinue

        if ($existingDrive) {
            Write-Host " ALREADY PRESENT!" -ForegroundColor Green
        }
        else {
            # Create a new ConfigMgr PSDrive based on detected site code
            $siteCode = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\SMS\Identification' -ErrorAction SilentlyContinue).'Site Code'
            if (-not $siteCode) {
                # Site code cannot be determined, exit quietly
                return
            }

            $providerRoot = "\\$env:COMPUTERNAME\ROOT\SMS\site_$siteCode"
            New-PSDrive -Name $siteCode -PSProvider CMSite -Root $providerRoot -ErrorAction Stop | Out-Null
            Write-Host " COMPLETE!" -ForegroundColor Green
        }

        Start-Sleep 1

        # Only call main menu when everything above has succeeded
        Invoke-MainMenu
    }
    catch {
        # Any failure in this logic should result in a clean, silent exit
        return
    }
} # Import-ConfigMgrModule

Function Test-IsSoftwareUpdatePoint {

    param(
        [string]$SiteCode = (Get-PSDrive -PSProvider CMSITE).Name
    )

    try {
        # Get the local server name
        $LocalServer = $env:COMPUTERNAME

        # Get all SUP roles from the site
        $supRoles = Get-CMSoftwareUpdatePointComponent -SiteCode $SiteCode -ErrorAction Stop

        if ($supRoles -eq $null -or $supRoles.Count -eq 0) {
            Write-Verbose "No Software Update Point roles found in site $SiteCode."
            return $false
        }

        # Compare to local server name (case-insensitive, and handle FQDNs)
        foreach ($sup in $supRoles) {
            if ($sup.NetworkOSPath -match [regex]::Escape($LocalServer)) {
                Write-Output "This server ($LocalServer) is a Software Update Point."
                return $true
            }
        }

        Write-Output "This server ($LocalServer) is not a Software Update Point."
        return $false
    }
    catch {
        Write-Warning "Failed to determine SUP role: $($_.Exception.Message)"
        return $false
    }
} # Test-IsSoftwareUpdatePoint

Function Invoke-SoftwareUpdatePointPreReqs {

    [CmdletBinding()]
    param(
        [ValidateSet("Install", "Remove", "Review")]
        [string]$ActionType = "Install"
    )

    Invoke-Header

    # Disable progress bar globally during this function
    $oldProgressPreference = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'

    $Features = @(
        "UpdateServices-Services", 
        "UpdateServices-DB", 
        "UpdateServices-RSAT", 
        "UpdateServices-API", 
        "UpdateServices-UI",
        "UpdateServices"
    )

    if ($ActionType -eq "Install") {Write-Host "`nNow installing the Software Update Point pre-requisite roles onto the local server" -ForegroundColor Cyan}
    if ($ActionType -eq "Remove") {Write-Host "`nNow removing the Software Update Point pre-requisite roles from the local server" -ForegroundColor Cyan}
    if ($ActionType -eq "Review") {Write-Host "`nReviewing the Software Update Point pre-requisite roles on the local server" -ForegroundColor Cyan}

    switch ($ActionType) {

        'Install' {
            # Get confirmation for Install
            if (-not (Invoke-Confirmation)) {
                Write-Host "Operation cancelled by user." -ForegroundColor Yellow
                $ProgressPreference = $oldProgressPreference
                return
            }

            Clear-Host
            Invoke-Header
            foreach ($Feature in $Features) {
                try {
                    $FeatureInfo = Get-WindowsFeature -Name $Feature -ErrorAction Stop
                    $Status = $FeatureInfo.InstallState

                    if ($Status -eq 'Available') {
                        Write-Host "Installing $Feature. Please wait..." -ForegroundColor Cyan
                        Install-WindowsFeature -Name $Feature -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null
                        Write-Host "$Feature installed successfully." -ForegroundColor Green
                    }
                    else {
                        Write-Host "$Feature already has a status of $Status. Skipping..." -ForegroundColor Yellow
                    }
                }
                catch {
                    Write-Host "Installation of $Feature failed: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }

        'Remove' {
            # Get confirmation for Remove
            if (-not (Invoke-Confirmation)) {
                Write-Host "Operation cancelled by user." -ForegroundColor Yellow
                $ProgressPreference = $oldProgressPreference
                return
            }

            Clear-Host
            Invoke-Header
            foreach ($Feature in $Features) {
                try {
                    $FeatureInfo = Get-WindowsFeature -Name $Feature -ErrorAction Stop
                    $Status = $FeatureInfo.InstallState

                    if ($Status -eq 'Installed') {
                        Write-Host "Removing $Feature. Please wait..." -ForegroundColor Cyan
                        Remove-WindowsFeature -Name $Feature -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null
                        Write-Host "$Feature removed successfully." -ForegroundColor Green
                    }
                    else {
                        Write-Host "$Feature already has a status of $Status. Skipping..." -ForegroundColor Yellow
                    }
                }
                catch {
                    Write-Host "Removal of $Feature failed: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }

        'Review' {
            $Results = foreach ($Feature in $Features) {
                $FeatureInfo = Get-WindowsFeature -Name $Feature -ErrorAction SilentlyContinue
                [PSCustomObject]@{
                    FeatureName  = $Feature
                    InstallState = if ($FeatureInfo) { $FeatureInfo.InstallState } else { "Unknown" }
                }
            }

            Write-Host "`nSoftware Update Point Feature Status:" -ForegroundColor Cyan
            $Results | Format-Table FeatureName, InstallState -AutoSize
        }
    }

    if ($ActionType -ne 'Review') {
        Write-Host "Operation $ActionType completed." -ForegroundColor Cyan
    }

    # Restore progress preference
    $ProgressPreference = $oldProgressPreference

    Invoke-Pause
    return
} # Invoke-SoftwareUpdatePointPreReqs

#endregion

#region Amend Services

Function Get-Services {

    Clear-Host
    Invoke-Header
    try {

        # Get services and their state
        Write-Host "`n Here are the services and their current state for review (SMS_*, SQL* and W3SVC/WAS)" -ForegroundColor Cyan
        Get-CimInstance -ClassName Win32_Service |
        Where-Object { $Services -contains $_.Name } |
        Select-Object Name, State, StartMode |
        Format-Table -AutoSize
    }
    catch {
	    Write-Host "Failed to get Service $svc $($_.Exception.Message)" -ForegroundColor Yellow
    }

    Invoke-Pause

} # Get-Services

Function Stop-Services {

    Clear-Host
    Invoke-Header
    Write-Host "Would you like to run stop all services? (SMS_*, SQL* and W3SVC/WAS)" -ForegroundColor Yellow

    if (Invoke-Confirmation) {
        Invoke-Header
        $jobList = [System.Collections.Generic.List[object]]::new()

        foreach ($svc in $Services) {
            Write-Host "Processing service: $svc..." -ForegroundColor Cyan

            $serviceObj = Get-Service -Name $svc -ErrorAction SilentlyContinue
            if (-not $serviceObj) {
                Write-Host "Service '$svc' not found, skipping..." -ForegroundColor DarkYellow
                continue
            }

            try {
                Set-Service -Name $svc -StartupType Disabled
                Write-Host "$svc set to Disabled startup." -ForegroundColor Yellow
            }
            catch {
                Write-Host "Failed to configure $svc $($_.Exception.Message)" -ForegroundColor Red
                continue
            }

            try {
                $job = Start-Job -ScriptBlock {
                    param($ServiceName)
                    Stop-Service -Name $ServiceName -Force
                } -ArgumentList $svc
                $null = $jobList.Add($job)
            }
            catch {
                Write-Host "Failed to queue background job for $svc $($_.Exception.Message)" -ForegroundColor Red
            }
        }

        Write-Host "`n Waiting for all stop jobs to finish..." -ForegroundColor White
        Wait-Job -Job $jobList | Out-Null

        # Suppress job output completely
        Receive-Job -Job $jobList | Out-Null
        Remove-Job -Job $jobList | Out-Null

        Invoke-Pause
        }
    else {
        # --- User cancelled confirmation ---
        Invoke-Header
        Write-Host "`nCancelled by user." -ForegroundColor Yellow
        Invoke-Pause
        return
    }

} # Stop-Services v4

Function Start-Services {

    Clear-Host
    Invoke-Header
    Write-Host "Would you like to run Start all services? (SMS_*, SQL* and W3SVC/WAS)" -ForegroundColor Yellow

    if (Invoke-Confirmation) {
        Invoke-Header
        $jobList = [System.Collections.Generic.List[object]]::new()

        foreach ($svc in $Services) {
            Write-Host "Processing service: $svc..." -ForegroundColor Cyan

            $serviceObj = Get-Service -Name $svc -ErrorAction SilentlyContinue
            if (-not $serviceObj) {
                Write-Host "Service '$svc' not found, skipping..." -ForegroundColor DarkYellow
                continue
            }

            try {
                Set-Service -Name $svc -StartupType Automatic
                Write-Host "$svc set to Automatic startup." -ForegroundColor Green
            }
            catch {
                Write-Host "Failed to configure $svc $($_.Exception.Message)" -ForegroundColor Yellow
                continue
            }

            try {
                $job = Start-Job -ScriptBlock {
                    param($ServiceName)
                    Start-Service -Name $ServiceName
                } -ArgumentList $svc
                $null = $jobList.Add($job)
            }
            catch {
                Write-Host "Failed to queue background job for $svc $($_.Exception.Message)" -ForegroundColor Red
            }
        }

        Write-Host "`n Waiting for all background jobs to finish..." -ForegroundColor White
        Wait-Job -Job $jobList | Out-Null

        # Suppress job output completely
        Receive-Job -Job $jobList | Out-Null
        Remove-Job -Job $jobList | Out-Null 

        Invoke-Pause
    }
    else {
        # --- User cancelled confirmation ---
        Invoke-Header
        Write-Host "`nCancelled by user." -ForegroundColor Yellow
        Invoke-Pause
        return
    }

} # Start-Services v4

#endregion

#region Windows Updates

Function Invoke-WindowsUpdate {

    Clear-Host
    Invoke-Header
    Write-Host "Would you like to run Windows Updates?" -ForegroundColor Yellow

    if (Invoke-Confirmation) {

        Invoke-Header
        Write-Host "`n Proceeding with Windows Updates, please be patient..." -ForegroundColor Green
        $startTime = Get-Date
        $logPath = "C:\Windows\Logs\Invoke-WindowsUpdate.log"
        $logEntries = @()

        # --- Begin Windows Update Session ---
        try {
            $session = New-Object -ComObject Microsoft.Update.Session
            $searcher = $session.CreateUpdateSearcher()
        }
        catch {
            Write-Error "Failed to create Windows Update session. Ensure the Windows Update service is running."
            Invoke-Pause
            return
        }

        # --- Search for available updates ---
        try {
            Write-Host "`nChecking for available updates..." -ForegroundColor Yellow
            $searchResult = $searcher.Search("IsInstalled=0 and Type='Software'")
            $updates = $searchResult.Updates
            Write-Host "Found $($updates.Count) update(s) available.`n"
        }
        catch {
            Write-Error "Failed to search for updates: $($_.Exception.Message)"
            Invoke-Pause
            return
        }

        # --- No updates found ---
        if ($updates.Count -eq 0) {
            Write-Host "No new updates available. System is up to date." -ForegroundColor Green
            Invoke-Pause
            return
        }

        # --- Updates found: begin download ---
        Write-Host "Downloading updates..." -ForegroundColor Cyan
        $downloader = $session.CreateUpdateDownloader()
        $updatesToDownload = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($update in $updates) {
            $null = $updatesToDownload.Add($update)
            Write-Host ("Queueing: " + $update.Title) -ForegroundColor DarkGray
        }
        $downloader.Updates = $updatesToDownload

        try {
            $downloadResult = $downloader.Download()
            Write-Host "Download complete.`n" -ForegroundColor Green
        }
        catch {
            Write-Error "Failed to download updates: $($_.Exception.Message)"
            Invoke-Pause
            return
        }

        # --- Prepare installation list ---
        $updatesToInstall = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($update in $updates) {
            if ($update.IsDownloaded) { $null = $updatesToInstall.Add($update) }
        }

        # --- No updates successfully downloaded ---
        if ($updatesToInstall.Count -eq 0) {
            Write-Warning "No updates downloaded successfully. Exiting."
            Invoke-Pause
            return
        }

        # --- Installing updates ---
        Write-Host "Installing $($updatesToInstall.Count) update(s)... This may take a while." -ForegroundColor Cyan
        $installer = $session.CreateUpdateInstaller()
        $installer.Updates = $updatesToInstall

        # Background progress ticker
        $progressJob = Start-Job -ScriptBlock {
            while ($true) {
                Write-Host ("  [" + (Get-Date -Format "HH:mm:ss") + "] Installation still in progress...") -ForegroundColor DarkYellow
                Start-Sleep -Seconds 15
            }
        }

        try {
            $result = $installer.Install()
        }
        finally {
            Stop-Job $progressJob -ErrorAction SilentlyContinue | Out-Null
            Remove-Job $progressJob -ErrorAction SilentlyContinue | Out-Null
        }

        Write-Host "Installation complete.`n" -ForegroundColor Green
        Write-Host "Results:" -ForegroundColor White

        # --- Display result summary ---
        for ($i = 0; $i -lt $updatesToInstall.Count; $i++) {
            $update = $updatesToInstall.Item($i)
            $res = $result.GetUpdateResult($i)
            $status = switch ($res.ResultCode) {
                0 { "NotStarted" }
                1 { "InProgress" }
                2 { "Succeeded" }
                3 { "SucceededWithErrors" }
                4 { "Failed" }
                5 { "Aborted" }
                default { "Unknown" }
            }
            $msg = "{0} - {1} ({2})" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $update.Title, $status
            Write-Host $msg
            $logEntries += $msg
        }

        $logEntries += "Completed in $([Math]::Round((New-TimeSpan -Start $startTime -End (Get-Date)).TotalMinutes,2)) minute(s)"
        $logEntries | Out-File -FilePath $logPath -Append -Encoding UTF8

        # --- Handle reboot requirement ---
        if ($result.RebootRequired) {
            Write-Host "A reboot is required to complete installation." -ForegroundColor Yellow
            Write-Host "Please restart this server manually before continuing." -ForegroundColor Yellow
        } else {
            Write-Host "All updates installed successfully. No reboot required." -ForegroundColor Green
        }

        Write-Host "=== Windows Update process complete ===`n" -ForegroundColor Cyan
        Invoke-Pause
        return

    } 
    else {
        # --- User cancelled confirmation ---
        Invoke-Header
        Write-Host "`nCancelled by user." -ForegroundColor Yellow
        Invoke-Pause
        return
    }
} # Invoke-WindowsUpdate

#endregion

#region Menus

Function Invoke-SUPMenu {

    while ($true) {
        Clear-Variable -Name choice* -ErrorAction SilentlyContinue
        Invoke-Header
        Write-Host "`n Select which action:"
        Write-Host "`n  (1) Review Windows Features for Software Update Point Role"
        Write-Host "`n  (2) " -NoNewline ; Write-Host "Install " -NoNewline -ForegroundColor Green ; Write-Host "Windows Features for Software Update Point Role"
        Write-Host "`n  (3) " -NoNewline ; Write-Host "Remove " -NoNewline -ForegroundColor Red ; Write-Host "Windows Features for Software Update Point Role"
        Write-Host "`n  (4) Run PostActions for WSUS by calling wsusutil.exe"
        Write-Host "`n  (5) " -NoNewline ; Write-Host "Install " -NoNewline -ForegroundColor Green ; Write-Host "a new Software Update Point"
        Write-Host "`n  (6) " -NoNewline ; Write-Host "Remove " -NoNewline -ForegroundColor Red ; Write-Host "the Software Update Point"
        Write-Host "`n  (7) <<< Return to Main Menu `n"
        $choice = Read-Host "`n Select an option"

        switch ($choice) {
            '1' { Invoke-SoftwareUpdatePointPreReqs -ActionType Review }
            '2' { Invoke-SoftwareUpdatePointPreReqs -ActionType Install }
            '3' { Invoke-SoftwareUpdatePointPreReqs -ActionType Remove }
            '4' { Invoke-WSUSPostActions}
            '5' { New-CMDP }
            '6' { Remove-CMDP }
            '7' { return }

        }
    }
}

Function Invoke-SiteComponentsMenu {

    while ($true) {
    Clear-Variable -Name choice* -ErrorAction SilentlyContinue
    Invoke-Header
    Write-Host "`n Select which action:"
    Write-Host "`n  (1) Review Site Components (Alerts Only)"
    Write-Host "`n  (2) Review Site Components (Full Info)"
    Write-Host "`n  (3) <<< Return to Main Menu `n"
    $choice = Read-Host "`n Select an option"

    switch ($choice) {
        '1' { Get-CMSiteStatus -AlertsOnly; Get-CMComponentStatus -AlertsOnly ; Invoke-Pause }
        '2' { Get-CMSiteStatus; Get-CMComponentStatus ; Invoke-Pause }
        '3' { return }

    }
   
  } # Switch

} # Invoke-SiteComponentsMenu

Function Invoke-ServicesMenu {

    while ($true) {
    Clear-Variable -Name choice* -ErrorAction SilentlyContinue
    Invoke-Header
        Write-Host "`n  (1) Review Services"
        Write-Host "`n  (2) Stop Services" -NoNewline ; Write-Host " BEFORE" -NoNewline -ForegroundColor Red ; Write-Host " an Operating System Upgrade and set them to Disabled"
        Write-Host "`n  (3) Start Services" -NoNewline ; Write-Host " AFTER" -NoNewline -ForegroundColor Green ; Write-Host " an Operating System Upgrade and set them to Automatic"
        Write-Host "`n  (4) <<< Return to Main Menu `n"
        $choice = Read-Host "`n Select an option"

    switch ($choice) {
        '1' { Get-Services }
        '2' { Stop-Services  }
        '3' { Start-Services }
        '4' { return }

     }
  }
} # Invoke-Services-Menu

Function Invoke-Header {

    param(
        [int]$Override = $GlobalOverride
    )

    Clear-Host

    # If override flag is set, skip setting properties on menu
    if ($Override -eq 0) {

            $SiteCode = (Get-PSDrive -PSProvider CMSite).Name
            $SiteServer = (Get-PSDrive -PSProvider CMSite).Root

            # Get SCCM version and friendly name
            Set-Location "$SiteCode`:"
            $CMSiteInfo         = Get-CMSite
            $CMVersion          = $CMSiteInfo.Version
            $CMSiteName         = $CMSiteInfo.SiteName

            $CMFriendlyVersion = switch -regex ($CMVersion) {
                '^5\.00\.9135' { '2503' }
                '^5\.00\.9132' { '2409' }
                '^5\.00\.9128' { '2403' }
                '^5\.00\.9117' { '2309' }
                '^5\.00\.9106' { '2303' }
                '^5\.00\.9096' { '2211' }
                '^5\.00\.9088' { '2207' }
                '^5\.00\.9078' { '2203' }
                '^5\.00\.9068' { '2111' }
                '^5\.00\.9058' { '2107' }
                '^5\.00\.9049' { '2103' }
                '^5\.00\.9040' { '2010' }
                '^5\.00\.9012' { '2006' }
                '^5\.00\.8968' { '2002' }
                default {
                    'Unknown'
                }
            }

            $SCCMColour = "Magenta"
        }
        else {
        
            $SiteCode           = "NOT SCCM BOX"
            $SiteServer         = "NOT SCCM BOX"
            $CMSiteInfo         = "NOT SCCM BOX"
            $CMVersion          = "NOT SCCM BOX"
            $CMSiteName         = "NOT SCCM BOX"
            $CMFriendlyVersion  = "NOT SCCM BOX"
            
            $SCCMColour         = "Red"
        }

        # ASCII Header                                    
        Write-Host "     _____             __ _       __  __              _    _                           _        _______          _ "
        Write-Host "    / ____|           / _(_)     |  \/  |            | |  | |                         | |      |__   __|        | |"
        Write-Host "   | |     ___  _ __ | |_ _  __ _| \  / | __ _ _ __  | |  | |_ __   __ _ _ __ __ _  __| | ___     | | ___   ___ | |"
        Write-Host "   | |    / _ \|  _ \|  _| |/ _  | |\/| |/ _  |  __| | |  | |  _ \ / _  |  __/ _  |/ _  |/ _ \    | |/ _ \ / _ \| |"
        Write-Host "   | |___| (_) | | | | | | | (_| | |  | | (_| | |    | |__| | |_) | (_| | | | (_| | (_| |  __/    | | (_) | (_) | |"
        Write-Host "    \_____\___/|_| |_|_| |_|\__, |_|  |_|\__, |_|     \____/| .__/ \__, |_|  \__,_|\__,_|\___|    |_|\___/ \___/|_|"
        Write-Host "                             __/ |        __/ |             | |     __/ |                                          "
        Write-Host "Author: " -NoNewline ;  Write-Host "Jonathan Fallis" -ForegroundColor Green -NoNewline ; Write-Host "     |___/        |___/              |_|    |___/                       " -NoNewline ; Write-Host "Script Version" -NoNewline ; Write-Host " $Version" -ForegroundColor Yellow

        # Information
        Write-Host "--------------------------------------------------------------------------------------------------------------------"
        
        #SCCM Info
        Write-Host "`nSite Code: " -NoNewline
        Write-Host "$($SiteCode)" -ForegroundColor $SCCMColour -NoNewline
        Write-Host " | Site Server: " -NoNewline
        Write-Host "$($SiteServer)" -ForegroundColor $SCCMColour -NoNewline
        Write-Host " | Configuration Manager Version: " -NoNewline
        Write-host "$CMFriendlyVersion" -ForegroundColor $SCCMColour -NoNewLine
        Write-Host " | Site Name: " -NoNewline
        Write-host "$CMSiteName" -ForegroundColor $SCCMColour

        # Server Details
        Write-Host "`nOperating System: " -NoNewline
        Write-Host "$OSName" -NoNewLine -ForegroundColor Magenta
        Write-Host " | Version: " -NoNewLine
        Write-Host "$FullBuild" -ForegroundColor Magenta
        Write-Host "--------------------------------------------------------------------------------------------------------------------"

} # Invoke-Header

Function Invoke-MainMenu {

    while ($true) {
        Invoke-Header
        Write-Host "`n Select which action:" -ForegroundColor White
        Write-Host "`n  (1) Run Windows Updates" -NoNewline ; Write-Host " BEFORE" -NoNewline -ForegroundColor Yellow ; Write-Host " an OS Upgrade"
        Write-Host "`n  (2) Review Configuration Manager Site Components" -NoNewLine ; Write-Host " (Sub Menu)" -ForegroundColor Cyan
        Write-Host "`n  (3) Review locally running services" -NoNewline ; Write-Host " (Sub Menu) " -ForegroundColor Cyan
        Write-Host "`n  (4) Review Software Update Point" -NoNewline ; Write-Host " (Sub Menu) " -ForegroundColor Cyan
        Write-Host "`n  (E) Exit"
        Write-Host "`n  (A) About the script"
        $choice = Read-Host "`n Select an option"

        switch ($choice.ToUpper()) {
            '1' { Invoke-WindowsUpdate }
            '2' { Invoke-SiteComponentsMenu }
            '3' { Invoke-ServicesMenu }
            '4' { Invoke-SUPMenu }
            'E' { Write-Host "Exiting script..." ; Start-Sleep 1 ; return }
            'A' { Invoke-AboutScript }
            default { Write-Warning "Invalid selection. Please try again..." ; Start-Sleep 1}
        }
    }
} # Invoke-MainMenu

Function Invoke-Confirmation {

    <#
        Use this as follows:
            if (Invoke-Confirmation) {
                Write-Host "Proceeding with action..." -ForegroundColor Green
            } else {
                Write-Host "Cancelled by user." -ForegroundColor Yellow
                return
            }
    #>

    while ($true) {
        Write-Host "`n  (Y) Yes, proceed." -ForegroundColor Green
        Write-Host "`n  (N) No, go back." -ForegroundColor Red

        $choice = Read-Host "`n Select an option"

        switch ($choice.ToUpper()) {
            'Y' { Clear-Host ; return $true }
            'N' { Clear-Host ; return $false }
            default { Write-Warning "Invalid selection, please enter Y or N"; Start-Sleep 1 }
        }
    }
} # Invoke-Confirmation (Y/N)

Function Invoke-Pause {

    try {
        if ($Host.Name -notmatch 'ISE' -and $Host.Name -notmatch 'Visual Studio Code') {
            # True console host: instant key capture (no Enter required)
            Write-Host "`nPress any key to continue..." -ForegroundColor DarkGray
            $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        }
        else {
            # ISE or VS Code: fallback that requires Enter
            Write-Host "`nPress Enter to continue..." -ForegroundColor DarkGray
            Read-Host | Out-Null
        }
    }
    catch {
        # Ultra-safe fallback (e.g. remote sessions)
        Write-Host "`nPress Enter to continue..." -ForegroundColor DarkGray
        Read-Host | Out-Null
    }
} # Invoke-Pause (Press any key to continue)

Function Invoke-AboutScript {

    # Return emoji only if supported, else return an empty string
    function Get-Emoji {
        param([int]$Code)

        try {
            $emoji = [char]::ConvertFromUtf32($Code)
            if ($Host.Name -match 'ISE' -or $env:WT_SESSION) {
                return $emoji
            } else {
                return ''
            }
        }
        catch {
            return ''
        }
    }

    # Define emoji (or blank if not supported)
    $Robot   = Get-Emoji 0x1F916
    $Gear    = Get-Emoji 0x2699
    $Wrench  = Get-Emoji 0x1F527
    $Tools   = Get-Emoji 0x1F6E0
    $Laptop  = Get-Emoji 0x1F4BB
    $Rocket  = Get-Emoji 0x1F680
    $Smiley  = Get-Emoji 0x1F642
    $WaveMan = Get-Emoji 0x1F64B

    Clear-Host
    Invoke-Header

    Write-Host "`n About this Script" -ForegroundColor Cyan
    Write-Host " ------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host " This script automates key maintenance tasks for a Configuration Manager (SCCM) server, including:"
    Write-Host "   • $Tools  Checking and installing Windows Updates prior to an upgrade"
    Write-Host "   • $Gear  Reviewing and managing site component status quickly"
    Write-Host "   • $Wrench  Managing Windows Configuration Manager services before/after OS upgrades"
    Write-Host "`n Developed and maintained by:"
    Write-Host "   • $Laptop  Jonathan Fallis  www.deploymentshare.com"
    Write-Host "`n Special thanks to:"
    Write-Host "   • $WaveMan Chris Sellar  - https://endpointmgt.com"
    Write-Host "   • $WaveMan Nick Benton   - www.oddsandendpoints.co.uk"
    Write-Host "   • $Robot ChatGPT       - for code refinements + I don't want to anger the robots"
    Write-Host " ------------------------------------------------------------" -ForegroundColor DarkGray

    Write-Host "`nInitialising awesomeness... " -ForegroundColor Cyan -NoNewline

    $spinner = @('|', '/', '-', '\')
    $i = 0
    $endTime = (Get-Date).AddSeconds(4)

    # Spinner for console hosts
    if ($Host.Name -notmatch 'ISE' -and $Host.Name -notmatch 'Visual Studio Code') {
        $cursorLeft = [Console]::CursorLeft
        while ((Get-Date) -lt $endTime) {
            [Console]::SetCursorPosition($cursorLeft, [Console]::CursorTop)
            Write-Host $spinner[$i] -NoNewline -ForegroundColor Green
            Start-Sleep -Milliseconds 120
            $i = ($i + 1) % $spinner.Length
        }
        [Console]::SetCursorPosition($cursorLeft, [Console]::CursorTop)
        Write-Host "✓ Completed $Smiley" -ForegroundColor Green
    }
    else {
        # For ISE / VSCode: print a linear spinner
        while ((Get-Date) -lt $endTime) {
            Write-Host $spinner[$i] -NoNewline -ForegroundColor DarkGray
            Start-Sleep -Milliseconds 120
            $i = ($i + 1) % $spinner.Length
        }
        Write-Host "  ✓ Completed $Smiley" -ForegroundColor Green
    }

    Invoke-Pause
} # Invoke-AboutScript

#endregion

#################
# START SCRIPT  #
#################

Import-ConfigMgrModule -Override $GlobalOverride
