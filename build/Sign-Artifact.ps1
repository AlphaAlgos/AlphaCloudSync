# ==============================================================================
# AlphaCloudSync shared Authenticode signing helper.
# Used by build-release.ps1 (portable EXE) and build-installer.ps1 (Setup EXE).
#
# Why this exists:
#   Windows Smart App Control (enforcement mode) blocks any binary that has no
#   Microsoft app-intelligence reputation AND no signature from a CA inside the
#   Microsoft Trusted Root Program. Signing is therefore the only real fix for
#   distributed builds. See docs/CODE_SIGNING.md.
#
# Signing order:
#   1) signtool.exe  -> best option (hardware token / cloud HSM / RFC 3161)
#   2) Set-AuthenticodeSignature -> built-in fallback, no Windows SDK required
# ==============================================================================

function Resolve-AlphaSigningCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Thumbprint
    )

    $clean = ($Thumbprint -replace '\s', '').ToUpperInvariant()
    $cert = Get-ChildItem -Path "Cert:\CurrentUser\My", "Cert:\LocalMachine\My" -ErrorAction SilentlyContinue |
        Where-Object { $_.Thumbprint -eq $clean } |
        Select-Object -First 1

    if (-not $cert) {
        throw "Code-signing certificate '$clean' was not found in Cert:\CurrentUser\My or Cert:\LocalMachine\My. Install the certificate (token / PFX) before building a signed release."
    }
    if ($cert.NotAfter -lt (Get-Date)) {
        throw "Code-signing certificate '$clean' expired on $($cert.NotAfter.ToString('yyyy-MM-dd'))."
    }
    return $cert
}

function Find-AlphaSignTool {
    [CmdletBinding()]
    param()

    $candidates = @()
    $onPath = Get-Command signtool.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    if ($onPath) { $candidates += $onPath }

    foreach ($base in @("${env:ProgramFiles(x86)}\Windows Kits\10\bin", "$env:ProgramFiles\Windows Kits\10\bin")) {
        if (-not $base -or -not (Test-Path -LiteralPath $base)) { continue }
        $found = Get-ChildItem -Path $base -Filter "signtool.exe" -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1 -ExpandProperty FullName
        if ($found) { $candidates += $found }
    }

    return ($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
}

function Invoke-AlphaAuthenticodeSign {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$Thumbprint,
        [string]$TimestampServer = "http://timestamp.digicert.com"
    )

    if (-not (Test-Path -LiteralPath $FilePath)) {
        throw "Cannot sign missing artifact: $FilePath"
    }

    $cert = Resolve-AlphaSigningCertificate -Thumbprint $Thumbprint
    $signTool = Find-AlphaSignTool
    $failure = $null

    if ($signTool) {
        Write-Host "  -> Signing with signtool.exe: $(Split-Path -Leaf $FilePath)" -ForegroundColor DarkCyan
        & $signTool sign /fd SHA256 /sha1 $cert.Thumbprint /tr $TimestampServer /td SHA256 "$FilePath" | Out-Null
        if ($LASTEXITCODE -ne 0) { $failure = "signtool.exe exited with code $LASTEXITCODE" }
    } else {
        Write-Host "  -> signtool.exe not installed; using built-in Set-AuthenticodeSignature" -ForegroundColor DarkCyan
    }

    if ($failure -or -not $signTool) {
        if ($failure) { Write-Warning "$failure -- falling back to Set-AuthenticodeSignature." }
        $result = Set-AuthenticodeSignature -FilePath $FilePath -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $TimestampServer
        if ($result.Status -ne "Valid") {
            throw "Authenticode signing failed for '$FilePath': $($result.Status) - $($result.StatusMessage)"
        }
        $failure = $null
    }

    $verify = Get-AuthenticodeSignature -FilePath $FilePath
    if ($verify.Status -ne "Valid") {
        throw "Signature verification failed for '$FilePath': $($verify.Status) - $($verify.StatusMessage)"
    }

    return [pscustomobject]@{
        FilePath  = $FilePath
        Subject   = $cert.Subject
        Thumbprint = $cert.Thumbprint
        Status    = $verify.Status
    }
}
