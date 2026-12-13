
# Nao instala, nao executa e nao modifica o arquivo. Use um hash obtido de fonte independente.
param([Parameter(Mandatory=$true)][string]$Arquivo, [Parameter(Mandatory=$true)][string]$Sha256Confiavel)
$ErrorActionPreference = 'Stop'
function Test-WattchaInstallerReceipt($Observed, $Expected, $SignatureState) {
    $hash = [string]$Expected
    if ($hash -notmatch '^[a-fA-F0-9]{64}$') { throw 'Informe o SHA-256 por um canal confiavel independente.' }
    $matchesHash = [string]$Observed -ieq $hash
    [pscustomobject]@{
        HashMatches = $matchesHash
        Authenticode = [string]$SignatureState
        Summary = if (-not $matchesHash) { 'Hash divergente: nao execute.' } elseif ($SignatureState -eq 'Valid') {
            'Hash confere; Authenticode valido. Confirme tambem se o publicador e o esperado.'
        } else { 'Hash confere; sem Authenticode valido. Isto nao equivale a assinatura do instalador.' }
    }
}
$item = Get-Item -LiteralPath $Arquivo -Force -ErrorAction Stop
if ($item.PSIsContainer -or $item.PSProvider.Name -ne 'FileSystem' -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Informe um arquivo regular.' }
$result = Test-WattchaInstallerReceipt (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash $Sha256Confiavel (Get-AuthenticodeSignature -LiteralPath $item.FullName).Status
$result.Summary
if (-not $result.HashMatches) { exit 2 }
