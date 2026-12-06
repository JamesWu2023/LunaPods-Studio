[CmdletBinding(DefaultParameterSetName = 'Save')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Save')][switch]$SaveOnComputer,
    [Parameter(Mandatory, ParameterSetName = 'Install')][string]$PhoneUrl,
    [Parameter(Mandatory, ParameterSetName = 'Install')][string]$Fingerprint,
    [Parameter(Mandatory, ParameterSetName = 'Personalize')][string]$UnsignedIPA
)
$ErrorActionPreference = 'Stop'
$directory = Join-Path $env:LOCALAPPDATA 'LunaPods'
$file = Join-Path $directory 'deepseek.dpapi'
if ($SaveOnComputer) {
    $secret = Read-Host 'Official DeepSeek key' -AsSecureString
    if ($secret.Length -lt 12 -or $secret.Length -gt 256) { throw 'Check the key length.' }
    try {
        [IO.Directory]::CreateDirectory($directory) | Out-Null
        $temporary = Join-Path $directory ([Guid]::NewGuid().ToString() + '.tmp')
        try {
            [IO.File]::WriteAllText($temporary, (ConvertFrom-SecureString $secret))
            if ([IO.File]::Exists($file)) { [IO.File]::Replace($temporary, $file, $null) }
            else { [IO.File]::Move($temporary, $file) }
        } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
        Write-Output 'Saved for the current Windows user.'
    } finally { $secret.Dispose() }
    return
}
if (-not [IO.File]::Exists($file)) { throw 'Save the key on this computer first, or enter it directly in LunaPods.' }
$secret = ConvertTo-SecureString ([IO.File]::ReadAllText($file))
$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
try {
    $env:LUNA_STATION_DEEPSEEK_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    if ($PSCmdlet.ParameterSetName -eq 'Personalize') {
        & python (Join-Path $PSScriptRoot 'personalize-ipa.py') $UnsignedIPA
    } else {
        & node (Join-Path $PSScriptRoot 'codex-studio.mjs') --install-deepseek --url $PhoneUrl --fingerprint $Fingerprint
    }
    if ($LASTEXITCODE -ne 0) { throw 'Setup did not complete.' }
} finally {
    Remove-Item Env:LUNA_STATION_DEEPSEEK_KEY -ErrorAction SilentlyContinue
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    $secret.Dispose()
}
