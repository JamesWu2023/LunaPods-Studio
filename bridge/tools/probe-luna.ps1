[CmdletBinding()]
param(
    [string]$CameraHost = '192.168.42.1',
    [int[]]$Ports = @(80, 554, 5555, 6666, 8080, 23456),
    [int]$TimeoutMilliseconds = 600,
    [switch]$ForceNetworkProbe,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

function Test-TcpPort {
    param(
        [string]$HostName,
        [int]$Port,
        [int]$Timeout
    )

    $client = [System.Net.Sockets.TcpClient]::new()
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $task = $client.ConnectAsync($HostName, $Port)
        $completed = $task.Wait($Timeout)
        if ($completed -and $client.Connected) {
            $state = 'open'
        }
        elseif ($completed) {
            $state = 'closed'
        }
        else {
            $state = 'timeout'
        }
    }
    catch {
        $state = 'unreachable'
    }
    finally {
        $watch.Stop()
        $client.Dispose()
    }

    [pscustomobject]@{
        Host      = $HostName
        Port      = $Port
        State     = $state
        ElapsedMs = $watch.ElapsedMilliseconds
    }
}

function Get-SafeUsbIdentity {
    param([Microsoft.Management.Infrastructure.CimInstance]$Device)

    $instance = [string]$Device.InstanceId
    $vendorId = if ($instance -match 'VID_([0-9A-F]{4})') { $Matches[1] } else { $null }
    $productId = if ($instance -match 'PID_([0-9A-F]{4})') { $Matches[1] } else { $null }
    $description = (Get-PnpDeviceProperty -InstanceId $instance -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction SilentlyContinue).Data
    $service = (Get-PnpDeviceProperty -InstanceId $instance -KeyName 'DEVPKEY_Device_Service' -ErrorAction SilentlyContinue).Data
    $compatibleIds = (Get-PnpDeviceProperty -InstanceId $instance -KeyName 'DEVPKEY_Device_CompatibleIds' -ErrorAction SilentlyContinue).Data

    [pscustomobject]@{
        Name          = if ($description) { [string]$description } else { [string]$Device.FriendlyName }
        Status        = [string]$Device.Status
        VID           = $vendorId
        ProductID     = $productId
        Service       = [string]$service
        IsMassStorage = [bool](($compatibleIds -join ',') -match 'Class_08')
        IsComposite   = [bool]($instance -match '&MI_[0-9A-F]{2}')
    }
}

$presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue)
$lunaDevices = @(
    $presentDevices |
        Where-Object {
            $_.InstanceId -match 'VID_2E1A' -or
            $_.FriendlyName -match 'Luna Ultra|Insta360'
        } |
        ForEach-Object { Get-SafeUsbIdentity -Device $_ }
)

$usbDisks = @(
    Get-Disk -ErrorAction SilentlyContinue |
        Where-Object { $_.BusType -eq 'USB' } |
        ForEach-Object {
            [pscustomobject]@{
                Number            = $_.Number
                Name              = $_.FriendlyName
                OperationalStatus = [string]$_.OperationalStatus
                PartitionStyle    = [string]$_.PartitionStyle
                SizeGiB           = [math]::Round($_.Size / 1GB, 2)
                HasMedia          = [bool]($_.Size -gt 0)
            }
        }
)

$cameraVolumes = @(
    Get-Volume -ErrorAction SilentlyContinue |
        Where-Object { $_.DriveLetter } |
        ForEach-Object {
            $root = "{0}:\" -f $_.DriveLetter
            $cameraFolder = Join-Path $root 'DCIM\Camera01'
            if (Test-Path -LiteralPath $cameraFolder -ErrorAction SilentlyContinue) {
                [pscustomobject]@{
                    DriveLetter = [string]$_.DriveLetter
                    FileSystem  = [string]$_.FileSystem
                    SizeGiB     = [math]::Round($_.Size / 1GB, 2)
                    FreeGiB     = [math]::Round($_.SizeRemaining / 1GB, 2)
                    CameraPath  = $cameraFolder
                }
            }
        }
)

$cameraNetworkAddresses = @(
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -like '192.168.42.*' } |
        ForEach-Object {
            [pscustomobject]@{
                Interface = $_.InterfaceAlias
                IPAddress = $_.IPAddress
                PrefixLength = $_.PrefixLength
            }
        }
)

$cameraRoute = @(
    Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.DestinationPrefix -eq '192.168.42.0/24' -or
            $_.NextHop -eq $CameraHost
        }
)
$networkReady = $cameraNetworkAddresses.Count -gt 0 -or $cameraRoute.Count -gt 0

$portResults = @()
if ($networkReady -or $ForceNetworkProbe) {
    $portResults = @($Ports | ForEach-Object {
        Test-TcpPort -HostName $CameraHost -Port $_ -Timeout $TimeoutMilliseconds
    })
}

$controlPort = $portResults | Where-Object { $_.Port -eq 6666 } | Select-Object -First 1
$massStorageLuna = @($lunaDevices | Where-Object { $_.IsMassStorage })
$usbDisksWithMedia = @($usbDisks | Where-Object { $_.HasMedia })
$verdict = if ($controlPort -and $controlPort.State -eq 'open') {
    'wifi_control_ready'
}
elseif ($cameraVolumes.Count -gt 0) {
    'file_transfer_ready_control_unavailable'
}
elseif ($massStorageLuna.Count -gt 0 -and $usbDisksWithMedia.Count -eq 0) {
    'usb_mass_storage_waiting_for_media'
}
elseif ($massStorageLuna.Count -gt 0) {
    'usb_mass_storage_only_control_unavailable'
}
else {
    'luna_not_detected'
}

$result = [pscustomobject]@{
    Timestamp        = (Get-Date).ToString('o')
    Verdict          = $verdict
    UsbDevices       = $lunaDevices
    UsbDisks         = $usbDisks
    CameraVolumes    = $cameraVolumes
    CameraNetwork    = $cameraNetworkAddresses
    PortResults      = $portResults
    ExpectedControl  = [pscustomobject]@{
        Transport = 'Wi-Fi TCP'
        Host      = $CameraHost
        Port      = 6666
    }
}

if ($Json) {
    $result | ConvertTo-Json -Depth 8
    exit 0
}

Write-Host 'LunaPods device probe'
Write-Host ('Verdict: {0}' -f $result.Verdict)
Write-Host ''

if ($result.UsbDevices.Count -gt 0) {
    Write-Host 'USB device:'
    $result.UsbDevices | Format-Table Name, Status, VID, ProductID, Service, IsMassStorage, IsComposite -AutoSize
}
else {
    Write-Host 'USB device: Luna Ultra not detected'
}

if ($result.UsbDisks.Count -gt 0) {
    Write-Host 'USB storage:'
    $result.UsbDisks | Format-Table Number, Name, OperationalStatus, SizeGiB, HasMedia -AutoSize
}

if ($result.CameraVolumes.Count -gt 0) {
    Write-Host 'Camera media:'
    $result.CameraVolumes | Format-Table DriveLetter, FileSystem, SizeGiB, FreeGiB, CameraPath -AutoSize
}

if ($result.CameraNetwork.Count -gt 0) {
    Write-Host 'Camera network:'
    $result.CameraNetwork | Format-Table Interface, IPAddress, PrefixLength -AutoSize
}

if ($result.PortResults.Count -gt 0) {
    Write-Host 'Targeted TCP probe:'
    $result.PortResults | Format-Table Host, Port, State, ElapsedMs -AutoSize
}
else {
    Write-Host 'Targeted TCP probe: skipped (no 192.168.42.0/24 interface or route)'
}

Write-Host ''
switch ($result.Verdict) {
    'wifi_control_ready' {
        Write-Host 'Ready: Luna Wi-Fi control port 6666 is reachable.'
    }
    'file_transfer_ready_control_unavailable' {
        Write-Host 'File transfer is ready. USB does not expose the Luna gimbal control channel.'
    }
    'usb_mass_storage_waiting_for_media' {
        Write-Host 'Luna is in USB mass-storage mode, but its LUNs report No Media.'
        Write-Host 'Select File Transfer on the Luna screen to mount DCIM, or exit USB mode and connect to Luna Wi-Fi for control testing.'
    }
    'usb_mass_storage_only_control_unavailable' {
        Write-Host 'USB mass storage is present, but no USB control interface was found. Use Luna Wi-Fi for control testing.'
    }
    default {
        Write-Host 'Reconnect Luna with a data-capable cable and power it on.'
    }
}
