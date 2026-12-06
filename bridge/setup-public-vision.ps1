param(
    [Parameter(Mandatory)][string]$PublicIPv4,
    [Parameter(Mandatory)][string]$LocalIPv4
)

$ErrorActionPreference = 'Stop'
foreach ($value in @($PublicIPv4, $LocalIPv4)) {
    $address = $null
    if (-not [Net.IPAddress]::TryParse($value, [ref]$address) -or
        $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
        $address.ToString() -ne $value) { throw 'Enter a canonical IPv4 address.' }
}
if ($PublicIPv4 -eq $LocalIPv4) { throw 'The LAN and public addresses must differ.' }

$folder = Join-Path $env:LOCALAPPDATA 'LunaPods\public-vision'
[IO.Directory]::CreateDirectory($folder) | Out-Null
$owner = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& icacls.exe $folder /inheritance:r /grant:r "*${owner}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restrict the pairing folder.' }

$key = Join-Path $folder 'gateway-key.pem'
$cert = Join-Path $folder 'gateway.pem'
$openssl = (Get-Command openssl.exe -ErrorAction Stop).Source
if ((Test-Path -LiteralPath $key) -or (Test-Path -LiteralPath $cert)) {
    if (!(Test-Path -LiteralPath $key) -or !(Test-Path -LiteralPath $cert)) {
        throw 'The workstation certificate is incomplete. Inspect the pairing folder.'
    }
    & $openssl x509 -in $cert -noout -checkip $PublicIPv4 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Public address changed. Rotate the workstation certificate and pair again.' }
} else {
    & $openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 365 `
        -subj '/CN=LunaPods Workstation' -keyout $key -out $cert `
        -addext "subjectAltName=IP:$PublicIPv4,IP:$LocalIPv4" `
        -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=serverAuth' `
        -addext 'basicConstraints=critical,CA:FALSE'
    if ($LASTEXITCODE -ne 0) { throw 'Could not generate the workstation certificate.' }
}

& node.exe (Join-Path $PSScriptRoot 'public-vision.mjs') pair $PublicIPv4
if ($LASTEXITCODE -ne 0) { throw 'Could not generate pairing code.' }
