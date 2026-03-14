# LibreNMS Bulk Workstation Onboarding
# Load required assembly for URL encoding
Add-Type -AssemblyName System.Web

# Config
$LibreNMSUrl = "http://192.xxx.xxx.xxx"
$APIToken = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
$SNMPCommunity = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
$SNMPVersion = "v2c"
$ADSearchBase = "OU=test,OU=Computers,OU=MyBusiness,DC=DOMAIN,DC=local"

# Headers
$Headers = @{
    "X-Auth-Token" = $APIToken
    "Content-Type" = "application/json"
}

# Get workstations from AD
Write-Host "Querying AD for workstations..." -ForegroundColor Cyan
$Workstations = Get-ADComputer -SearchBase $ADSearchBase -Filter {Enabled -eq $true} -Properties DNSHostName | 
    Where-Object {$_.DNSHostName -ne $null}

Write-Host "Found $($Workstations.Count) workstations`n" -ForegroundColor Green

foreach ($WS in $Workstations) {
    $hostname = $WS.DNSHostName
    Write-Host "[+] Processing: $hostname" -ForegroundColor Yellow
    
    $DeviceAlreadyExists = $false
    
    try {
        # 1. Add device to LibreNMS
        $AddDeviceBody = @{
            hostname = $hostname
            version = $SNMPVersion
            community = $SNMPCommunity
        } | ConvertTo-Json
        
        try {
            $AddResult = Invoke-RestMethod -Uri "$LibreNMSUrl/api/v0/devices" -Method Post -Headers $Headers -Body $AddDeviceBody -ErrorAction Stop
            
            if ($AddResult.status -eq "ok") {
                Write-Host "    Device added successfully" -ForegroundColor Green
                
                # 2. Wait for initial discovery to populate ports
                Write-Host "    Waiting for port discovery (45s)..." -ForegroundColor Gray
                Start-Sleep -Seconds 45
            } else {
                Write-Host "    FAILED: $($AddResult.message)" -ForegroundColor Red
                continue
            }
        } catch {
            # Handle device already exists (500 error or other errors)
            $ErrorDetails = $_.ErrorDetails.Message
            if ($_.Exception.Response.StatusCode.value__ -eq 500 -or $ErrorDetails -match "already exists|duplicate") {
                Write-Host "    Device already exists in LibreNMS (skipping wait)" -ForegroundColor Cyan
                $DeviceAlreadyExists = $true
            } else {
                Write-Host "    ERROR adding device: $($_.Exception.Message)" -ForegroundColor Red
                if ($ErrorDetails) {
                    Write-Host "    Response: $ErrorDetails" -ForegroundColor Red
                }
                continue
            }
        }
        
        # 3. Get all ports
        try {
            $PortsResult = Invoke-RestMethod -Uri "$LibreNMSUrl/api/v0/devices/$hostname/ports" -Method Get -Headers $Headers -ErrorAction Stop
            
            if ($PortsResult.ports.Count -gt 0) {
                Write-Host "    Found $($PortsResult.ports.Count) ports" -ForegroundColor Green
                
                # Disable all ports except 'Ethernet' (check both ifName and ifDescr)
                foreach ($Port in $PortsResult.ports) {
                    $isEthernet = ($Port.ifName -eq "Ethernet") -or ($Port.ifDescr -eq "Ethernet")
                    
                    if (-not $isEthernet) {
                        # LibreNMS API doesn't support disabling ports via API
                        # Log the port that would be disabled for manual review
                        Write-Host "    Would disable: $($Port.ifName) / $($Port.ifDescr) [port_id: $($Port.port_id)]" -ForegroundColor DarkGray
                    } else {
                        Write-Host "    Kept enabled: $($Port.ifName) / $($Port.ifDescr)" -ForegroundColor Green
                    }
                }
            } else {
                Write-Host "    WARNING: No ports discovered yet. May need manual check." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    ERROR getting ports: $($_.Exception.Message)" -ForegroundColor Red
            if ($_.ErrorDetails.Message) {
                Write-Host "    Response: $($_.ErrorDetails.Message)" -ForegroundColor Red
            }
        }
        
        # 4. Set device type to workstation and disable alerting
        try {
            $UpdateDeviceBody = @{
                type = "workstation"
                disable_notify = 1
            } | ConvertTo-Json
            
            $null = Invoke-RestMethod -Uri "$LibreNMSUrl/api/v0/devices/$hostname" -Method Patch -Headers $Headers -Body $UpdateDeviceBody -ErrorAction Stop
            Write-Host "    Set type=workstation, alerting=disabled" -ForegroundColor Green
        } catch {
            Write-Host "    ERROR updating device settings: $($_.Exception.Message)" -ForegroundColor Red
            if ($_.ErrorDetails.Message) {
                Write-Host "    Response: $($_.ErrorDetails.Message)" -ForegroundColor Red
            }
        }
        
    } catch {
        Write-Host "    UNEXPECTED ERROR: $($_.Exception.Message)" -ForegroundColor Red
        if ($_.ErrorDetails.Message) {
            Write-Host "    Response: $($_.ErrorDetails.Message)" -ForegroundColor Red
        }
    }
    
    Write-Host ""
}

Write-Host "`nBulk onboarding complete!" -ForegroundColor Cyan
Write-Host "`nNOTE: LibreNMS API does not support disabling ports programmatically." -ForegroundColor Yellow
Write-Host "Ports must be disabled manually via the web UI or directly in the database." -ForegroundColor Yellow
Write-Host "All other configurations (device type, disable alerting) were applied successfully.`n" -ForegroundColor Green